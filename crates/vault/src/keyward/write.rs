//! Writing to a keyward-server account: items and folders. Nothing is queued
//! the way Bitwarden's edits are: a write that does not go through is an error
//! now, and nothing is kept for later.
//!
//! The server replaces a whole item, so an edit changes the known members of
//! the decrypted payload in place and sends everything else back as it came:
//! `imported`, passkeys, names this code has never heard of. `meta`,
//! `blind_idx` and `revision_date` go back untouched; the last one is what the
//! server compares, so an item changed elsewhere since the last sync is a
//! conflict and is not overwritten.

use keyward_core::edits::{ItemEdit, PendingEdit};
use keyward_core::items::ItemKind;
use keyward_kw::client::{random_uuid, Api, Error};
use keyward_kw::crypto::{item_aad, seal_blob};
use serde_json::{json, Value};

use super::read::{kind_of, own_names, plain, text, Contents, Place, KNOWN};
use super::sync::{failed as sync_failed, refresh};
use crate::session::Session;
use crate::Vault;

/// What one write asks of the server.
pub(crate) enum Op {
    CreateItem(Value),
    UpdateItem { id: String, body: Value },
    Trash(String),
    Restore(String),
    Purge(Vec<String>),
    CreateFolder { vault_id: String, name_enc: String },
    RenameFolder { id: String, name_enc: String, revision_date: String },
    DeleteFolder(String),
}

fn failed(e: Error) -> anyhow::Error {
    match e {
        Error::Conflict(_) => keyward_core::fault!("err.changedElsewhere"),
        e @ (Error::Unauthorized | Error::Insecure) => sync_failed(e),
        e => keyward_core::fault!("err.writeFailed", "reason" => e),
    }
}

/// One call, `$request` written once with `$t` for the access token: an
/// expired token is traded for a new one once, with the rotation saved before
/// the call is repeated.
macro_rules! call {
    ($api:ident, $token:ident, $db:ident, $persist:ident, $t:ident => $request:expr) => {{
        let first = {
            let $t: &str = $token.as_str();
            $request.await
        };
        match first {
            Err(Error::Unauthorized) => {
                *$token = refresh($api, $db, &mut *$persist).await?;
                let $t: &str = $token.as_str();
                $request.await
            }
            answer => answer,
        }
        .map_err(failed)
    }};
}

/// Sends the write; the id the server gave a new folder, if that is what it was.
pub(crate) async fn send(
    server: &str,
    db: &mut Session,
    mut persist: impl FnMut(&Session) -> anyhow::Result<()>,
    op: &Op,
) -> anyhow::Result<Option<String>> {
    let mut token = db.access_token.clone().ok_or_else(|| keyward_core::fault!("err.noTokens"))?;
    let api = &Api::new(server).map_err(sync_failed)?;
    let (token, persist) = (&mut token, &mut persist);
    match op {
        Op::CreateItem(body) => call!(api, token, db, persist, t => api.create_item(t, body)).map(drop)?,
        Op::UpdateItem { id, body } => call!(api, token, db, persist, t => api.update_item(t, id, body)).map(drop)?,
        Op::Trash(id) => call!(api, token, db, persist, t => api.trash_item(t, id))?,
        Op::Restore(id) => call!(api, token, db, persist, t => api.restore_item(t, id))?,
        Op::Purge(ids) => {
            for id in ids {
                call!(api, token, db, persist, t => api.delete_item_forever(t, id))?;
            }
        }
        Op::CreateFolder { vault_id, name_enc } => {
            let made = call!(api, token, db, persist, t => api.create_folder(t, vault_id, name_enc))?;
            return Ok(Some(made.id));
        }
        Op::RenameFolder { id, name_enc, revision_date } => {
            call!(api, token, db, persist, t => api.rename_folder(t, id, name_enc, revision_date)).map(drop)?
        }
        Op::DeleteFolder(id) => call!(api, token, db, persist, t => api.delete_folder(t, id))?,
    }
    Ok(None)
}

// ── Planning: what to send, from the last sync ────────────────────────────────

fn unsupported() -> anyhow::Error {
    keyward_core::fault!("err.unsupportedByServer")
}

fn sealed(value: &[u8], place: &Place, aad: &[u8]) -> anyhow::Result<String> {
    seal_blob(value, &place.key, aad).map_err(|e| keyward_core::fault!("err.encryptValue", "reason" => e))
}

/// The item and its vault, if one may write to it.
pub(super) fn writable<'a>(c: &'a Contents, id: &str) -> anyhow::Result<(&'a keyward_kw::model::ItemDto, &'a Place)> {
    let item = c
        .sync
        .items
        .iter()
        .find(|i| i.id == id)
        .ok_or_else(|| keyward_core::fault!("err.itemNotFoundSync"))?;
    let place = c.places.get(&item.vault_id).ok_or_else(|| keyward_core::fault!("err.noKeysForItem"))?;
    if place.read_only {
        return Err(keyward_core::fault!("err.collectionReadOnly"));
    }
    Ok((item, place))
}

pub(super) fn personal<'a>(c: &'a Contents) -> anyhow::Result<(&'a String, &'a Place)> {
    let (id, place) = c
        .places
        .iter()
        .find(|(_, p)| p.personal)
        .ok_or_else(|| keyward_core::fault!("err.noKeysForItem"))?;
    if place.read_only {
        return Err(keyward_core::fault!("err.collectionReadOnly"));
    }
    Ok((id, place))
}

/// The vault a new item goes to: the personal one, or the one collection chosen.
fn target<'a>(c: &'a Contents, org_id: Option<&str>, collections: &'a [String]) -> anyhow::Result<(&'a String, &'a Place)> {
    let Some(org) = org_id else {
        if !collections.is_empty() {
            return Err(keyward_core::fault!("err.collectionsNeedOrg"));
        }
        return personal(c);
    };
    let [id] = collections else {
        return Err(if collections.is_empty() {
            keyward_core::fault!("err.collectionRequired")
        } else {
            unsupported()
        });
    };
    let (id, place) = c
        .places
        .get_key_value(id)
        .filter(|(_, p)| !p.personal)
        .ok_or_else(|| keyward_core::fault!("err.collectionNotFound"))?;
    if place.org_id != org {
        return Err(keyward_core::fault!("err.collectionNotInOrg"));
    }
    if place.read_only {
        return Err(keyward_core::fault!("err.collectionReadOnly"));
    }
    Ok((id, place))
}

/// Sets a named member to a text; a different empty one is cleared to null, as iOS does.
fn put(p: &mut Value, name: &str, value: &str) {
    if p.get(name).and_then(plain).unwrap_or_default() == value {
        return;
    }
    p[name] = if value.is_empty() { Value::Null } else { Value::String(value.into()) };
}

fn put_all(p: &mut Value, fields: &[(&str, Option<&str>)]) {
    for (name, value) in fields {
        if let Some(v) = value {
            put(p, name, if v.trim().is_empty() { "" } else { v });
        }
    }
}

fn same(a: &str, b: &str) -> bool {
    a.trim().eq_ignore_ascii_case(b.trim())
}

/// Where a custom field lies: a loose member of the payload, or in `fields`.
enum Slot {
    Loose(String),
    Listed(usize),
}

fn slot(p: &Value, kind: ItemKind, name: &str) -> Option<Slot> {
    let own = own_names(kind);
    let loose = p.as_object().into_iter().flatten().find(|(k, v)| {
        !own.contains(&k.as_str()) && !KNOWN.contains(&k.as_str()) && plain(v).is_some() && same(k, name)
    });
    if let Some((k, _)) = loose {
        return Some(Slot::Loose(k.clone()));
    }
    let listed = p.get("fields")?.as_array()?;
    listed
        .iter()
        .position(|f| f.get("name").and_then(plain).is_some_and(|n| same(&n, name)))
        .map(Slot::Listed)
}

fn fields_of(p: &mut Value) -> anyhow::Result<&mut Vec<Value>> {
    if matches!(p.get("fields"), None | Some(Value::Null)) {
        p["fields"] = json!([]);
    }
    p["fields"].as_array_mut().ok_or_else(unsupported)
}

fn field_kind(f: &Value) -> u8 {
    match f.get("type").and_then(Value::as_str) {
        Some("boolean") => 2,
        Some("hidden") => 1,
        _ => 0,
    }
}

fn custom_edits(p: &mut Value, kind: ItemKind, edit: &ItemEdit) -> anyhow::Result<()> {
    for rename in &edit.rename_custom {
        let (from, to) = (rename.from.trim(), rename.to.trim());
        if to.is_empty() {
            return Err(keyward_core::fault!("err.draftFieldNameEmpty"));
        }
        if !from.eq_ignore_ascii_case(to) && slot(p, kind, to).is_some() {
            return Err(keyward_core::fault!("err.customFieldTaken"));
        }
        match slot(p, kind, from).ok_or_else(|| keyward_core::fault!("err.customFieldAbsent"))? {
            Slot::Listed(i) => fields_of(p)?[i]["name"] = json!(to),
            // A loose member moves into `fields`: the new name could be one the payload gives a meaning to.
            Slot::Loose(key) => {
                let value = p[&key].take();
                fields_of(p)?.push(json!({"name": to, "value": value, "type": "hidden"}));
            }
        }
    }
    for name in &edit.remove_custom {
        while let Some(found) = slot(p, kind, name) {
            match found {
                Slot::Listed(i) => drop(fields_of(p)?.remove(i)),
                Slot::Loose(key) => p[&key] = Value::Null,
            }
        }
    }
    for field in &edit.custom {
        let kind_name = match field.kind {
            0 => "text",
            1 => "hidden",
            2 => "boolean",
            _ => return Err(unsupported()),
        };
        let value = json!(field.value.as_str());
        match slot(p, kind, &field.name) {
            Some(Slot::Listed(i)) => {
                let entry = &mut fields_of(p)?[i];
                entry["value"] = value;
                if field_kind(entry) != field.kind {
                    entry["type"] = json!(kind_name);
                }
            }
            Some(Slot::Loose(key)) if field.kind == 1 => p[&key] = value,
            other => {
                if let Some(Slot::Loose(key)) = other {
                    p[&key] = Value::Null;
                }
                fields_of(p)?.push(json!({"name": field.name, "value": value, "type": kind_name}));
            }
        }
    }
    if edit.order_custom.is_empty() {
        return Ok(());
    }
    let rank = |f: &Value| {
        let name = f.get("name").and_then(plain)?;
        edit.order_custom.iter().position(|o| same(o, &name))
    };
    fields_of(p)?.sort_by_key(|f| rank(f).map_or((true, 0), |r| (false, r)));
    Ok(())
}

fn uri_edits(p: &mut Value, uris: &[String]) {
    let uris: Vec<&str> = uris.iter().map(|u| u.trim()).filter(|u| !u.is_empty()).collect();
    put(p, "url", uris.first().copied().unwrap_or_default());
    let had_more = p.get("urls").and_then(Value::as_array).is_some_and(|a| !a.is_empty());
    if uris.len() > 1 || had_more {
        p["urls"] = json!(uris.iter().skip(1).collect::<Vec<_>>());
    }
}

/// A replaced password goes into the history, newest first, five at most, as iOS keeps it.
fn remember_password(p: &mut Value, new: &str) {
    let Some(old) = text(p, "password").filter(|o| o != new) else { return };
    let mut history = vec![json!({"password": old, "replaced_at": crate::iso_now()})];
    history.extend(p.get("password_history").and_then(Value::as_array).cloned().unwrap_or_default());
    history.truncate(5);
    p["password_history"] = Value::Array(history);
}

pub(super) fn apply(p: &mut Value, kind: ItemKind, edit: &ItemEdit) -> anyhow::Result<()> {
    if edit.ssh_key.is_some() || !edit.add_passkeys.is_empty() {
        return Err(unsupported());
    }
    if let Some(name) = &edit.name {
        if name.trim().is_empty() {
            return Err(keyward_core::fault!("err.itemNeedsName"));
        }
        put(p, "name", name.trim());
    }
    if let Some(notes) = &edit.notes {
        put(p, "notes", notes);
    }
    if kind == ItemKind::Login {
        if let Some(new) = &edit.password {
            remember_password(p, new);
        }
        if let Some(totp) = edit.totp.as_deref().filter(|t| !t.is_empty()) {
            crate::check_totp_secret(totp)?;
        }
        put_all(
            p,
            &[
                ("username", edit.username.as_deref()),
                ("password", edit.password.as_deref().map(String::as_str)),
                ("totp", edit.totp.as_deref().map(String::as_str)),
            ],
        );
        if let Some(uris) = &edit.uris {
            uri_edits(p, uris);
        }
    }
    if let (ItemKind::Card, Some(c)) = (kind, &edit.card) {
        put_all(
            p,
            &[
                ("cardholder_name", c.cardholder_name.as_deref()),
                ("number", c.number.as_deref().map(String::as_str)),
                ("brand", c.brand.as_deref()),
                ("exp_month", c.exp_month.as_deref()),
                ("exp_year", c.exp_year.as_deref()),
                ("code", c.code.as_deref().map(String::as_str)),
            ],
        );
    }
    if let (ItemKind::Identity, Some(i)) = (kind, &edit.identity) {
        let secret = |s: &Option<keyward_core::proto::Secret>| s.as_deref().map(String::as_str).map(str::to_owned);
        let (ssn, passport, license) = (secret(&i.ssn), secret(&i.passport_number), secret(&i.license_number));
        put_all(
            p,
            &[
                ("title", i.title.as_deref()),
                ("first_name", i.first_name.as_deref()),
                ("middle_name", i.middle_name.as_deref()),
                ("last_name", i.last_name.as_deref()),
                ("username", i.username.as_deref()),
                ("company", i.company.as_deref()),
                ("email", i.email.as_deref()),
                ("phone", i.phone.as_deref()),
                ("address1", i.address1.as_deref()),
                ("address2", i.address2.as_deref()),
                ("address3", i.address3.as_deref()),
                ("city", i.city.as_deref()),
                ("state", i.state.as_deref()),
                ("postal_code", i.postal_code.as_deref()),
                ("country", i.country.as_deref()),
                ("ssn", ssn.as_deref()),
                ("passport_number", passport.as_deref()),
                ("license_number", license.as_deref()),
            ],
        );
    }
    if let Some(on) = edit.reprompt {
        let was = matches!(p.get("reprompt"), Some(Value::Bool(true))) || p.get("reprompt").and_then(Value::as_i64) == Some(1);
        if on || was {
            p["reprompt"] = json!(on);
        }
    }
    custom_edits(p, kind, edit)?;
    if !edit.remove_passkeys.is_empty() {
        if let Some(list) = p.get_mut("passkeys").and_then(Value::as_array_mut) {
            let before = list.len();
            list.retain(|k| {
                !k.get("credentialId").and_then(plain).is_some_and(|id| edit.remove_passkeys.contains(&id))
            });
            if list.len() == before {
                return Err(keyward_core::fault!("err.passkeyGone"));
            }
        }
    }
    if edit.clear_password_history {
        if p.get("password_history").and_then(Value::as_array).is_none_or(|h| h.is_empty()) {
            return Err(keyward_core::fault!("err.passwordHistoryEmpty"));
        }
        p["password_history"] = json!([]);
    }
    Ok(())
}

pub(super) fn plan_create(
    c: &Contents,
    kind: u8,
    folder_id: Option<String>,
    org_id: Option<&str>,
    collections: &[String],
    edit: &ItemEdit,
) -> anyhow::Result<(Op, String)> {
    let item_type = match kind {
        1 => "login",
        2 => "note",
        3 => "card",
        4 => "identity",
        // The key would have to be made here, with Bitwarden's code.
        5 => return Err(unsupported()),
        _ => return Err(keyward_core::fault!("err.itemKindNotCreatable")),
    };
    if edit.name.as_deref().is_none_or(|n| n.trim().is_empty()) {
        return Err(keyward_core::fault!("err.itemNeedsName"));
    }
    let (vault_id, place) = target(c, org_id, collections)?;
    check_folder(c, folder_id.as_deref(), vault_id)?;
    let mut payload = json!({});
    apply(&mut payload, kind_of(item_type), edit)?;
    let id = random_uuid();
    let data_enc = sealed(payload.to_string().as_bytes(), place, &item_aad(vault_id, &id, item_type))?;
    let body = json!({
        "item_id": id, "vault_id": vault_id, "item_type": item_type, "key_version": place.key_version,
        "data_enc": data_enc, "favorite": edit.favorite.unwrap_or(false), "folder_id": folder_id,
    });
    Ok((Op::CreateItem(body), id))
}

fn check_folder(c: &Contents, folder_id: Option<&str>, vault_id: &str) -> anyhow::Result<()> {
    let Some(id) = folder_id else { return Ok(()) };
    if c.sync.folders.iter().any(|f| f.id == id && f.vault_id == vault_id) {
        return Ok(());
    }
    Err(keyward_core::fault!("err.folderNotFound"))
}

pub(super) fn plan_update(c: &Contents, id: &str, edit: &ItemEdit) -> anyhow::Result<(Op, String)> {
    if edit.is_empty() {
        return Err(keyward_core::fault!("err.nothingToSave"));
    }
    let (item, place) = writable(c, id)?;
    // An item that did not open is never written over.
    let (mut payload, _) = c.payload(item).ok_or_else(|| keyward_core::fault!("err.undecryptable"))?;
    apply(&mut payload, kind_of(&item.item_type), edit)?;
    if let Some(Some(folder)) = &edit.folder_id {
        check_folder(c, Some(folder), &item.vault_id)?;
    }
    let folder_id = edit.folder_id.clone().unwrap_or_else(|| item.folder_id.clone());
    let aad = item_aad(&item.vault_id, &item.id, &item.item_type);
    let body = json!({
        "vault_id": item.vault_id, "item_type": item.item_type, "key_version": place.key_version,
        "data_enc": sealed(payload.to_string().as_bytes(), place, &aad)?,
        "meta": item.meta, "blind_idx": item.blind_idx, "revision_date": item.revision_date,
        "favorite": edit.favorite.unwrap_or(item.favorite), "folder_id": folder_id,
    });
    let name = text(&payload, "name").unwrap_or_else(|| id.to_string());
    Ok((Op::UpdateItem { id: id.into(), body }, name))
}

pub(super) fn plan_purge(c: &Contents, ids: &[String]) -> anyhow::Result<(Op, usize)> {
    let mut out: Vec<String> = Vec::with_capacity(ids.len());
    for id in ids {
        let (item, _) = writable(c, id)?;
        if item.deleted_at.is_none() {
            return Err(keyward_core::fault!("err.deleteOnlyFromTrash"));
        }
        if !out.contains(id) {
            out.push(id.clone());
        }
    }
    let count = out.len();
    Ok((Op::Purge(out), count))
}

pub(super) fn plan_rename_folder(c: &Contents, id: &str, name: &str) -> anyhow::Result<(Op, ())> {
    let (folder, place) = writable_folder(c, id)?;
    let name_enc = sealed(named(name)?.as_bytes(), place, &[])?;
    Ok((Op::RenameFolder { id: id.into(), name_enc, revision_date: folder.revision_date.clone() }, ()))
}

pub(super) fn writable_folder<'a>(c: &'a Contents, id: &str) -> anyhow::Result<(&'a keyward_kw::model::FolderDto, &'a Place)> {
    let folder = c
        .sync
        .folders
        .iter()
        .find(|f| f.id == id)
        .ok_or_else(|| keyward_core::fault!("err.folderNotFound"))?;
    let place = c.places.get(&folder.vault_id).ok_or_else(|| keyward_core::fault!("err.noKeysForItem"))?;
    if place.read_only {
        return Err(keyward_core::fault!("err.collectionReadOnly"));
    }
    Ok((folder, place))
}

pub(super) fn named(name: &str) -> anyhow::Result<&str> {
    let name = name.trim();
    if name.is_empty() {
        return Err(keyward_core::fault!("err.nameEmpty"));
    }
    Ok(name)
}

// ── The vault's side ──────────────────────────────────────────────────────────

impl Vault {
    /// Plans against the last sync and sends, under the account's lock; then
    /// syncs, so the local copy shows the change.
    async fn kw_write<T>(
        &self,
        plan: impl FnOnce(&Contents) -> anyhow::Result<(Op, T)>,
    ) -> anyhow::Result<(Option<String>, T)> {
        let secret = self.kw.as_ref().ok_or_else(|| keyward_core::fault!("err.vaultLocked"))?;
        let done = crate::sync::write(
            &self.account.id,
            &self.account.base_url,
            || self.db(),
            |db| self.save_db(db),
            |kw| plan(&Contents::open(kw, secret).ok_or_else(|| keyward_core::fault!("err.itemNotFoundSync"))?),
        )
        .await?;
        self.sync().await?;
        Ok(done)
    }

    pub(crate) async fn kw_create_item(
        &self,
        kind: u8,
        folder_id: Option<String>,
        org_id: Option<String>,
        collection_ids: Vec<String>,
        edit: ItemEdit,
    ) -> anyhow::Result<String> {
        let (_, id) = self
            .kw_write(|c| plan_create(c, kind, folder_id, org_id.as_deref(), &collection_ids, &edit))
            .await?;
        tracing::info!(%id, "the item was created");
        Ok(id)
    }

    pub(crate) async fn kw_update_item(&self, entry_id: &str, edit: ItemEdit) -> anyhow::Result<PendingEdit> {
        let (_, name) = self.kw_write(|c| plan_update(c, entry_id, &edit)).await?;
        Ok(PendingEdit {
            id: keyward_core::edits::edit_id(),
            account_id: self.account.id.clone(),
            entry_id: entry_id.to_string(),
            entry_name: name,
            created_at: crate::edits::now_rfc3339(),
            changed: crate::edits::changed_fields(&edit.labels()),
            state: keyward_core::edits::EditState::Pushed,
            locked: false,
            damaged: false,
        })
    }

    pub(crate) async fn kw_trash_item(&self, entry_id: &str) -> anyhow::Result<()> {
        self.kw_write(|c| writable(c, entry_id).map(|_| (Op::Trash(entry_id.into()), ()))).await?;
        tracing::info!(entry = %entry_id, "the item is in the trash");
        Ok(())
    }

    pub(crate) async fn kw_restore_item(&self, entry_id: &str) -> anyhow::Result<()> {
        self.kw_write(|c| writable(c, entry_id).map(|_| (Op::Restore(entry_id.into()), ()))).await?;
        tracing::info!(entry = %entry_id, "the item was restored");
        Ok(())
    }

    pub(crate) async fn kw_purge_items(&self, entry_ids: &[String]) -> anyhow::Result<usize> {
        if entry_ids.is_empty() {
            return Ok(0);
        }
        let (_, count) = self.kw_write(|c| plan_purge(c, entry_ids)).await?;
        tracing::info!(count, "the items were deleted for good");
        Ok(count)
    }

    pub(crate) async fn kw_create_folder(&self, name: &str) -> anyhow::Result<String> {
        let name = named(name)?;
        let (id, _) = self
            .kw_write(|c| {
                let (vault_id, place) = personal(c)?;
                let name_enc = sealed(name.as_bytes(), place, &[])?;
                Ok((Op::CreateFolder { vault_id: vault_id.clone(), name_enc }, ()))
            })
            .await?;
        let id = id.ok_or_else(|| keyward_core::fault!("err.writeFailed", "reason" => "the server named no folder"))?;
        tracing::info!(%id, "the folder was created");
        Ok(id)
    }

    pub(crate) async fn kw_rename_folder(&self, folder_id: &str, name: &str) -> anyhow::Result<()> {
        self.kw_write(|c| plan_rename_folder(c, folder_id, name)).await?;
        Ok(())
    }

    pub(crate) async fn kw_delete_folder(&self, folder_id: &str) -> anyhow::Result<()> {
        self.kw_write(|c| writable_folder(c, folder_id).map(|_| (Op::DeleteFolder(folder_id.into()), ()))).await?;
        tracing::warn!(%folder_id, "the folder was deleted");
        Ok(())
    }
}
