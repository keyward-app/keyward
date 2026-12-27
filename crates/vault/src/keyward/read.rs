//! Reading a keyward-server vault: the sync answer opened with the account's
//! private key. Item payloads are JSON with snake_case names; names this code
//! does not know are ignored when they are objects or lists, and shown as
//! hidden fields when they are plain values (as iOS does).
//!
//! An item that does not open is skipped on its own: it must not hide the
//! rest.

use std::collections::{BTreeMap, HashMap};

use keyward_core::detail::{
    card_expiry, mask_card_number, year_short, CustomField, DetailAction, DetailField, ItemDetail, Passkey,
    PasswordHistoryEntry, SecretField,
};
use keyward_core::edits::{CardEdit, IdentityEdit};
use keyward_core::items::{Catalog, CollectionView, ItemKind, Org, OrgAbilities, OrgRole, VaultItem};
use keyward_core::source::VaultEntry;
use keyward_kw::crypto::{item_aad, open, open_sealed_bytes};
use keyward_kw::model::ItemDto;
use serde_json::Value;
use zeroize::Zeroizing;

use super::KwSession;

type Key = Zeroizing<[u8; 32]>;

/// Payload names with a place of their own; anything else is a field.
pub(super) const KNOWN: [&str; 11] = [
    "name", "notes", "url", "urls", "fields", "passkeys", "password_history", "reprompt", "schema_version", "tags",
    "folder_id",
];
const CARD: [&str; 6] = ["cardholder_name", "number", "exp_month", "exp_year", "code", "brand"];
const IDENTITY: [&str; 18] = [
    "title", "first_name", "middle_name", "last_name", "email", "phone", "username", "company", "address1",
    "address2", "address3", "city", "state", "postal_code", "country", "ssn", "passport_number", "license_number",
];

pub(super) fn own_names(kind: ItemKind) -> &'static [&'static str] {
    match kind {
        ItemKind::Login => &["username", "password", "totp"],
        ItemKind::Card => &CARD,
        ItemKind::Identity => &IDENTITY,
        ItemKind::SshKey => &["public_key", "key_fingerprint", "private_key"],
        ItemKind::SecureNote => &[],
    }
}

pub(super) fn kind_of(item_type: &str) -> ItemKind {
    match item_type {
        "login" => ItemKind::Login,
        "card" => ItemKind::Card,
        "identity" => ItemKind::Identity,
        "ssh_key" => ItemKind::SshKey,
        _ => ItemKind::SecureNote,
    }
}

pub(super) fn plain(v: &Value) -> Option<String> {
    match v {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(n.to_string()),
        Value::Bool(b) => Some(b.to_string()),
        _ => None,
    }
}

pub(super) fn text(p: &Value, name: &str) -> Option<String> {
    p.get(name).and_then(plain).filter(|s| !s.is_empty())
}

pub(super) struct Place {
    pub(super) org_id: String,
    pub(super) key: Key,
    /// While a key change is unfinished: what the items behind `key_version` are still sealed with.
    previous: Option<Key>,
    pub(super) key_version: i32,
    pub(super) personal: bool,
    pub(super) read_only: bool,
    name: Option<String>,
}

impl Place {
    fn key_of(&self, version: i32) -> &Key {
        self.previous.as_ref().filter(|_| version < self.key_version).unwrap_or(&self.key)
    }
}

pub(crate) struct Contents<'a> {
    pub(super) sync: &'a keyward_kw::model::SyncResp,
    pub(super) places: HashMap<String, Place>,
    org_names: HashMap<String, String>,
}

fn unwrap_key(blob: &str, secret: &[u8; 32]) -> Option<Key> {
    let bytes = Zeroizing::new(open_sealed_bytes(blob, secret).ok()?);
    Some(Zeroizing::new(<[u8; 32]>::try_from(bytes.as_slice()).ok()?))
}

fn name_of(blob: &str, key: &[u8; 32]) -> Option<String> {
    String::from_utf8(open(blob, key, &[]).ok()?).ok()
}

impl<'a> Contents<'a> {
    /// None while nothing has been synced.
    pub(crate) fn open(session: &'a KwSession, secret: &[u8; 32]) -> Option<Self> {
        let sync = session.sync.as_ref()?;
        let mut org_keys = HashMap::new();
        let mut org_names = HashMap::new();
        for org in &sync.orgs {
            let Some(key) = unwrap_key(&org.wrapped_org_key, secret) else {
                tracing::warn!(org = %org.id, "the organisation's key did not open");
                continue;
            };
            if let Some(name) = name_of(&org.name_enc, &key) {
                org_names.insert(org.id.clone(), name);
            }
            org_keys.insert(org.id.clone(), key);
        }
        let mut places = HashMap::new();
        for vault in &sync.vaults {
            let Some(key) = unwrap_key(&vault.wrapped_vault_key, secret) else {
                tracing::warn!(vault = %vault.id, "the vault's key did not open");
                continue;
            };
            let previous = vault.previous_key_enc.as_deref().and_then(|blob| {
                let bytes = Zeroizing::new(open(blob, &key, &[]).ok()?);
                Some(Zeroizing::new(<[u8; 32]>::try_from(bytes.as_slice()).ok()?))
            });
            places.insert(
                vault.id.clone(),
                Place {
                    org_id: vault.org_id.clone(),
                    personal: vault.is_default && session.personal_orgs.contains(&vault.org_id),
                    read_only: vault.role != "write",
                    name: name_of(&vault.name_enc, &key),
                    key,
                    previous,
                    key_version: vault.key_version,
                },
            );
        }
        Some(Self { sync, places, org_names })
    }

    pub(super) fn payload(&self, item: &ItemDto) -> Option<(Value, &Place)> {
        let place = self.places.get(&item.vault_id)?;
        let aad = item_aad(&item.vault_id, &item.id, &item.item_type);
        let bytes = Zeroizing::new(open(&item.data_enc, place.key_of(item.key_version), &aad).ok()?);
        let payload: Value = serde_json::from_slice(&bytes).ok()?;
        payload.is_object().then_some((payload, place))
    }

    fn folder_names(&self) -> Vec<(String, String)> {
        self.sync
            .folders
            .iter()
            .filter_map(|f| {
                let place = self.places.get(&f.vault_id)?;
                // Folders carry no version: during a key change either key may fit.
                let name = name_of(&f.name_enc, &place.key)
                    .or_else(|| name_of(&f.name_enc, place.previous.as_ref()?))?;
                Some((f.id.clone(), name))
            })
            .collect()
    }
}

/// The custom fields: loose plain values first (hidden), then `fields`.
/// Kind as Bitwarden numbers it: 0 text, 1 hidden, 2 checkbox.
fn custom_fields(p: &Value, kind: ItemKind) -> Vec<(String, String, u8)> {
    let own = own_names(kind);
    let mut out = Vec::new();
    if let Some(all) = p.as_object() {
        for (name, value) in all {
            if own.contains(&name.as_str()) || KNOWN.contains(&name.as_str()) {
                continue;
            }
            if let Some(v) = plain(value) {
                out.push((name.clone(), v, 1));
            }
        }
    }
    for f in p.get("fields").and_then(Value::as_array).into_iter().flatten() {
        let kind = match f.get("type").and_then(Value::as_str) {
            Some("boolean") => 2,
            Some("hidden") => 1,
            _ => 0,
        };
        out.push((
            f.get("name").and_then(plain).unwrap_or_default(),
            f.get("value").and_then(plain).unwrap_or_default(),
            kind,
        ));
    }
    out
}

fn uris(p: &Value) -> Vec<String> {
    let mut out: Vec<String> = text(p, "url").into_iter().collect();
    out.extend(p.get("urls").and_then(Value::as_array).into_iter().flatten().filter_map(plain));
    out
}

fn reprompt(p: &Value) -> bool {
    matches!(p.get("reprompt"), Some(Value::Bool(true))) || p.get("reprompt").and_then(Value::as_i64) == Some(1)
}

fn role_of(role: &str) -> OrgRole {
    match role {
        "owner" => OrgRole::Owner,
        "admin" => OrgRole::Admin,
        _ => OrgRole::User,
    }
}

pub(crate) fn catalog(session: &KwSession, secret: &[u8; 32]) -> Catalog {
    let Some(c) = Contents::open(session, secret) else { return Catalog::default() };
    let folders = c.folder_names();
    let mut items = Vec::new();
    let mut unreadable = 0usize;
    for item in &c.sync.items {
        let Some((p, place)) = c.payload(item) else {
            unreadable += 1;
            continue;
        };
        let kind = kind_of(&item.item_type);
        let tags: BTreeMap<String, String> = custom_fields(&p, kind)
            .into_iter()
            .filter(|(n, _, _)| n.trim().to_ascii_lowercase().starts_with(keyward_core::source::FIELD_PREFIX))
            .map(|(n, v, _)| (n.trim().to_ascii_lowercase(), v))
            .collect();
        let brand = text(&p, "brand");
        let last4 = text(&p, "number").map(|n| {
            let digits: Vec<char> = n.chars().filter(char::is_ascii_digit).collect();
            digits.iter().rev().take(4).rev().collect::<String>()
        });
        let subtitle = match kind {
            ItemKind::Login => text(&p, "username"),
            ItemKind::Card => match (brand.clone(), last4) {
                (Some(b), Some(l)) => Some(format!("{b} ····{l}")),
                (b, l) => b.or(l),
            },
            ItemKind::Identity => text(&p, "email").or_else(|| text(&p, "username")),
            ItemKind::SshKey => text(&p, "key_fingerprint"),
            ItemKind::SecureNote => None,
        };
        let card_brand = (kind == ItemKind::Card)
            .then(|| {
                brand
                    .filter(|b| !b.trim().is_empty() && !b.eq_ignore_ascii_case("other"))
                    .or_else(|| text(&p, "number").and_then(|n| crate::read::card_network(&n).map(str::to_string)))
            })
            .flatten();
        let expires = (|| {
            let month: u32 = text(&p, "exp_month")?.trim().parse().ok()?;
            let year: u32 = text(&p, "exp_year")?.trim().parse().ok()?;
            let year = if year < 100 { 2000 + year } else { year };
            (1..=12).contains(&month).then(|| format!("{year:04}-{month:02}"))
        })();
        let fill_fields = custom_fields(&p, kind)
            .into_iter()
            .filter(|(_, _, k)| *k <= 1)
            .map(|(n, _, _)| n)
            .filter(|n| keyward_core::items::fillable_custom(n))
            .collect();
        items.push(VaultItem {
            id: item.id.clone(),
            name: text(&p, "name").or_else(|| text(&p, "username")).unwrap_or_default(),
            kind,
            subtitle,
            card_brand,
            folder_id: item.folder_id.clone(),
            folder_name: item
                .folder_id
                .as_deref()
                .and_then(|id| folders.iter().find(|(f, _)| f == id))
                .map(|(_, n)| n.clone()),
            org_id: (!place.personal).then(|| place.org_id.clone()),
            uris: uris(&p),
            tags,
            has_totp: kind == ItemKind::Login && text(&p, "totp").is_some(),
            fill_fields,
            passkeys: p.get("passkeys").and_then(Value::as_array).map_or(0, |a| a.len() as u32),
            favorite: item.favorite,
            deleted: item.deleted_at.is_some(),
            org_name: (!place.personal).then(|| c.org_names.get(&place.org_id).cloned()).flatten(),
            collection_ids: if place.personal { Vec::new() } else { vec![item.vault_id.clone()] },
            reprompt: reprompt(&p),
            revised: Some(item.revision_date.clone()),
            password_revised: None,
            expires,
            reused: 0,
            reuse_group: None,
        });
    }
    if unreadable > 0 {
        tracing::warn!(unreadable, "some keyward-server items did not open");
    }
    items.sort_by_key(|i| i.name.to_lowercase());
    let shared: Vec<&Place> = c.places.values().filter(|p| !p.personal).collect();
    let mut collections: Vec<CollectionView> = c
        .places
        .iter()
        .filter(|(_, p)| !p.personal)
        .filter_map(|(id, p)| {
            Some(CollectionView {
                id: id.clone(),
                name: p.name.clone()?,
                org_id: Some(p.org_id.clone()),
                read_only: p.read_only,
                count: 0,
            })
        })
        .collect();
    collections.sort_by(|a, b| a.name.cmp(&b.name));
    let mut orgs: Vec<Org> = c
        .sync
        .orgs
        .iter()
        .filter(|o| shared.iter().any(|p| p.org_id == o.id))
        .filter_map(|o| {
            Some(Org {
                id: o.id.clone(),
                name: c.org_names.get(&o.id)?.clone(),
                role: role_of(&o.role),
                can: OrgAbilities::default(),
                count: 0,
            })
        })
        .collect();
    orgs.sort_by(|a, b| a.name.cmp(&b.name));
    Catalog::build(items, &folders, &orgs, &collections)
}

pub(crate) fn plugin_entries(session: &KwSession, secret: &[u8; 32]) -> Vec<VaultEntry> {
    let Some(c) = Contents::open(session, secret) else { return Vec::new() };
    let mut out = Vec::new();
    for item in c.sync.items.iter().filter(|i| i.deleted_at.is_none()) {
        let Some((p, _)) = c.payload(item) else { continue };
        let kind = kind_of(&item.item_type);
        let fields: BTreeMap<String, String> = custom_fields(&p, kind)
            .into_iter()
            .map(|(n, v, _)| (n.trim().to_ascii_lowercase(), v))
            .filter(|(n, _)| n.starts_with(keyward_core::source::FIELD_PREFIX))
            .collect();
        if kind != ItemKind::SshKey && fields.is_empty() {
            continue;
        }
        out.push(VaultEntry {
            id: item.id.clone(),
            name: text(&p, "name").unwrap_or_default(),
            fields,
            public_key: text(&p, "public_key").filter(|_| kind == ItemKind::SshKey),
            private_key: text(&p, "private_key").filter(|_| kind == ItemKind::SshKey),
        });
    }
    out
}

fn passkeys(p: &Value) -> Vec<Passkey> {
    p.get("passkeys")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|r| {
            let t = |n: &str| text(r, n);
            Some(Passkey {
                credential_id: t("credentialId")?,
                rp_id: t("rpId")?,
                rp_name: t("rpName"),
                user_name: t("userName"),
                user_display_name: t("userDisplayName"),
                key_algorithm: t("keyAlgorithm"),
                key_curve: t("keyCurve"),
                discoverable: t("discoverable").as_deref() == Some("true"),
                counter: t("counter").and_then(|c| c.parse().ok()),
                created: t("creationDate"),
                last_used: None,
            })
        })
        .collect()
}

fn history(p: &Value) -> impl Iterator<Item = &Value> {
    p.get("password_history")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|e| text(e, "password").is_some())
}

pub(crate) fn detail(session: &KwSession, secret: &[u8; 32], id: &str) -> Option<ItemDetail> {
    let c = Contents::open(session, secret)?;
    let item = c.sync.items.iter().find(|i| i.id == id)?;
    let (p, _) = c.payload(item)?;
    let kind = kind_of(&item.item_type);
    let t = |n: &str| text(&p, n);

    let visible = |key: &str, value: Option<String>, mono: bool| {
        value.filter(|v| !v.trim().is_empty()).map(|v| DetailField {
            key: Some(key.into()),
            label: key.into(),
            value: Some(v),
            secret: None,
            hidden: false,
            mono,
            extra: Vec::new(),
        })
    };
    let hidden = |key: &str, f: SecretField| DetailField {
        key: Some(key.into()),
        label: key.into(),
        value: None,
        secret: Some(f),
        hidden: true,
        mono: true,
        extra: Vec::new(),
    };

    let mut fields: Vec<DetailField> = Vec::new();
    match kind {
        ItemKind::Login => {
            if let Some(name) = t("username") {
                fields.push(DetailField {
                    key: Some("username".into()),
                    label: "username".into(),
                    value: Some(name),
                    secret: Some(SecretField::Username),
                    hidden: false,
                    mono: false,
                    extra: Vec::new(),
                });
            }
            if t("password").is_some() {
                fields.push(hidden("password", SecretField::Password));
            }
            if t("totp").is_some() {
                fields.push(hidden("totp", SecretField::Totp));
            }
        }
        ItemKind::Card => {
            fields.extend(visible("cardholder", t("cardholder_name"), false));
            fields.extend(visible("brand", t("brand"), false));
            if let Some((mm, yyyy)) = card_expiry(t("exp_month").as_deref(), t("exp_year").as_deref()) {
                let yy = year_short(&yyyy);
                fields.push(DetailField {
                    key: Some("expiry".into()),
                    label: "expiry".into(),
                    value: Some(format!("{mm}/{yyyy}")),
                    secret: Some(SecretField::CardExpLong),
                    hidden: false,
                    mono: true,
                    extra: vec![
                        DetailAction { label: format!("{mm}/{yy}"), secret: SecretField::CardExpShort },
                        DetailAction { label: mm, secret: SecretField::CardExpMonth },
                        DetailAction { label: yyyy, secret: SecretField::CardExpYear },
                    ],
                });
            }
            if let Some(number) = t("number") {
                fields.push(DetailField {
                    key: Some("cardNumber".into()),
                    label: "cardNumber".into(),
                    value: Some(mask_card_number(&number)),
                    secret: Some(SecretField::CardNumber),
                    hidden: true,
                    mono: true,
                    extra: Vec::new(),
                });
            }
            if t("code").is_some() {
                fields.push(hidden("cardCode", SecretField::CardCode));
            }
        }
        ItemKind::Identity => {
            let full = match (t("first_name"), t("last_name")) {
                (Some(f), Some(l)) => Some(format!("{f} {l}")),
                (f, l) => f.or(l),
            };
            fields.extend(visible("fullName", full, false));
            fields.extend(visible("email", t("email"), false));
            fields.extend(visible("phone", t("phone"), false));
        }
        ItemKind::SshKey => {
            fields.extend(visible("fingerprint", t("key_fingerprint"), true));
            fields.extend(visible("publicKey", t("public_key"), true));
            if t("private_key").is_some() {
                fields.push(hidden("privateKey", SecretField::PrivateKey));
            }
        }
        ItemKind::SecureNote => {}
    }

    let all = custom_fields(&p, kind);
    for (name, value, k) in &all {
        if name.trim().to_lowercase().starts_with(keyward_core::source::FIELD_PREFIX) {
            continue;
        }
        if *k == 2 {
            fields.push(DetailField {
                key: Some("checkbox".into()),
                label: name.clone(),
                value: Some(value.trim().eq_ignore_ascii_case("true").to_string()),
                secret: None,
                hidden: false,
                mono: false,
                extra: Vec::new(),
            });
            continue;
        }
        let is_hidden = *k == 1;
        if !is_hidden && value.trim().is_empty() {
            continue;
        }
        fields.push(DetailField {
            key: None,
            label: name.clone(),
            value: (!is_hidden).then(|| value.clone()),
            secret: Some(SecretField::Custom(name.clone())),
            hidden: is_hidden,
            mono: is_hidden,
            extra: Vec::new(),
        });
    }
    if p.get("notes").is_some_and(|n| !n.is_null()) {
        fields.push(DetailField {
            key: Some("note".into()),
            label: "note".into(),
            value: t("notes"),
            secret: Some(SecretField::Notes),
            hidden: false,
            mono: false,
            extra: Vec::new(),
        });
    }

    let folder_name = item
        .folder_id
        .as_deref()
        .and_then(|id| c.folder_names().into_iter().find(|(f, _)| f == id))
        .map(|(_, n)| n);
    Some(ItemDetail {
        id: item.id.clone(),
        name: t("name").or_else(|| t("username")).unwrap_or_default(),
        kind,
        folder_name,
        fields,
        custom: all
            .iter()
            .map(|(name, value, k)| CustomField {
                name: name.clone(),
                value: (*k != 1).then(|| value.clone()),
                hidden: *k == 1,
                linked_id: None,
                kind: *k,
            })
            .collect(),
        card: (kind == ItemKind::Card).then(|| CardEdit {
            cardholder_name: t("cardholder_name"),
            brand: t("brand"),
            exp_month: t("exp_month"),
            exp_year: t("exp_year"),
            number: None,
            code: None,
        }),
        identity: (kind == ItemKind::Identity).then(|| IdentityEdit {
            title: t("title"),
            first_name: t("first_name"),
            middle_name: t("middle_name"),
            last_name: t("last_name"),
            username: t("username"),
            company: t("company"),
            email: t("email"),
            phone: t("phone"),
            address1: t("address1"),
            address2: t("address2"),
            address3: t("address3"),
            city: t("city"),
            state: t("state"),
            postal_code: t("postal_code"),
            country: t("country"),
            ssn: t("ssn").map(Into::into),
            passport_number: t("passport_number").map(Into::into),
            license_number: t("license_number").map(Into::into),
        }),
        favorite: item.favorite,
        uris: if kind == ItemKind::Login { uris(&p) } else { Vec::new() },
        passkeys: if kind == ItemKind::Login { passkeys(&p) } else { Vec::new() },
        password_history: history(&p)
            .enumerate()
            .map(|(index, e)| PasswordHistoryEntry { index, last_used: text(e, "replaced_at") })
            .collect(),
        deleted: item.deleted_at.is_some(),
        reprompt: reprompt(&p),
    })
}

pub(crate) fn secret(
    session: &KwSession,
    secret_key: &[u8; 32],
    id: &str,
    field: &SecretField,
) -> anyhow::Result<keyward_core::proto::Secret> {
    let c = Contents::open(session, secret_key).ok_or_else(|| keyward_core::fault!("err.itemNotFound"))?;
    let item = c
        .sync
        .items
        .iter()
        .find(|i| i.id == id)
        .ok_or_else(|| keyward_core::fault!("err.itemNotFound"))?;
    let (p, _) = c.payload(item).ok_or_else(|| anyhow::anyhow!("err.undecryptable"))?;
    let missing = || anyhow::anyhow!("err.noSuchField");
    let take = |name: &str| text(&p, name).ok_or_else(missing);
    let value = match field {
        SecretField::Password => take("password")?,
        SecretField::Username => take("username")?,
        SecretField::Totp => crate::totp_code(&take("totp")?)?,
        SecretField::TotpSecret => take("totp")?,
        SecretField::CardNumber => take("number")?,
        SecretField::CardCode => take("code")?,
        SecretField::CardHolder => take("cardholder_name")?,
        SecretField::CardExpShort
        | SecretField::CardExpLong
        | SecretField::CardExpMonth
        | SecretField::CardExpYear => {
            let (mm, yyyy) =
                card_expiry(text(&p, "exp_month").as_deref(), text(&p, "exp_year").as_deref()).ok_or_else(missing)?;
            match field {
                SecretField::CardExpShort => format!("{mm}/{}", year_short(&yyyy)),
                SecretField::CardExpLong => format!("{mm}/{yyyy}"),
                SecretField::CardExpMonth => mm,
                _ => yyyy,
            }
        }
        SecretField::PrivateKey => take("private_key")?,
        SecretField::Notes => take("notes")?,
        SecretField::Custom(name) => custom_fields(&p, kind_of(&item.item_type))
            .into_iter()
            .find(|(n, _, _)| n == name)
            .map(|(_, v, _)| v)
            .ok_or_else(missing)?,
        SecretField::PasswordHistory(index) => {
            history(&p).nth(*index).and_then(|e| text(e, "password")).ok_or_else(missing)?
        }
    };
    Ok(Zeroizing::new(value))
}
