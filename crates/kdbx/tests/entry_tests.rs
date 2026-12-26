//! Whole-entry reading, on a file generated here with keepass-rs's `save_kdbx4` (dev only).

use chrono::NaiveDate;
use keepass::config::{DatabaseConfig, KdfConfig};
use keepass::db::{fields, Database as KpDb, EntryId, Value};
use keyward_kdbx::{open, Database, ReadError, Unlock, Uuid, Zeroizing};

const FIXTURES: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures");
const OTPAUTH: &str = "otpauth://totp/x:y?secret=JBSWY3DPEHPK3PXP&issuer=x&period=30&digits=6";

fn id(n: u128) -> Uuid {
    Uuid::from_u128(n)
}

fn unlock(pw: &str, key_file: Option<&[u8]>) -> Unlock {
    Unlock {
        password: Some(Zeroizing::new(pw.into())),
        key_file: key_file.map(|k| Zeroizing::new(k.to_vec())),
        max_memory_bytes: None,
    }
}

/// The file used by every test here (and by the bridge and Swift tests: `tests/fixtures/generated_full.kdbx`).
fn build() -> KpDb {
    let mut cfg = DatabaseConfig::default();
    cfg.kdf_config = KdfConfig::Aes { rounds: 10 };
    let mut db = KpDb::with_config(cfg);
    let t = |y, m, d, h, mi, s| NaiveDate::from_ymd_opt(y, m, d).unwrap().and_hms_opt(h, mi, s).unwrap();

    let mut root = db.root_mut();
    let mut work = root.add_group();
    work.edit(|g| g.name = "Работа".into());
    let mut srv = work.add_group();
    srv.edit(|g| g.name = "Серверы".into());
    let mut prod = srv.add_group();
    prod.edit(|g| g.name = "Продакшн".into());

    let mut e = prod.add_entry_with_id(EntryId::from(id(1))).unwrap();
    e.edit(|e| {
        e.set_unprotected(fields::TITLE, "Сервер");
        e.set_unprotected(fields::USERNAME, "админ");
        e.set_protected(fields::PASSWORD, "пароль-1");
        e.set_unprotected(fields::URL, "https://example.com");
        e.set_protected(fields::NOTES, "заметка");
        e.set_protected("Токен", "tok-secret");
        e.set_unprotected("Регион", "eu");
        e.set_unprotected("otp", OTPAUTH);
        e.tags = vec!["a".into(), "б".into()];
        e.times.expires = Some(true);
        e.times.expiry = t(2030, 1, 2, 3, 4, 5);
        e.times.last_modification = Some(t(2024, 5, 6, 7, 8, 9));
        // Five names so that a missing sort cannot pass by the luck of hash order.
        for (name, n) in [("e.bin", 4), ("d.bin", 3), ("c.bin", 2), ("b.bin", 1)] {
            e.add_attachment(name, Value::unprotected(vec![1u8; n]));
        }
        e.add_attachment("a.txt", Value::unprotected(b"hello".to_vec()));
        e.add_attachment("big.bin", Value::protected(vec![7u8; 1000]));
    });
    let mut s = srv.add_entry_with_id(EntryId::from(id(2))).unwrap();
    s.edit(|e| {
        e.set_unprotected(fields::TITLE, "legacy");
        e.set_protected("TOTP Seed", "JBSWY3DPEHPK3PXP");
        e.set_unprotected("TOTP Settings", "30;6");
    });
    s.parent_mut().add_entry_with_id(EntryId::from(id(3))).unwrap().edit(|e| {
        e.set_unprotected(fields::TITLE, "steam");
        e.set_protected("TOTP Seed", "JBSWY3DPEHPK3PXP");
        e.set_unprotected("TOTP Settings", "30;S");
    });
    s.parent_mut().add_entry_with_id(EntryId::from(id(4))).unwrap().edit(|e| {
        e.set_unprotected(fields::TITLE, "bad totp");
        e.set_unprotected("otp", "otpauth://totp/x?secret=!!!");
    });
    s.parent_mut().add_entry_with_id(EntryId::from(id(5))).unwrap().edit(|e| {
        e.set_unprotected(fields::TITLE, "passkey");
        e.set_unprotected("KPEX_PASSKEY_USERNAME", "u");
        e.set_protected("KPEX_PASSKEY_PRIVATE_KEY_PEM", "PEM-SECRET");
        e.set_unprotected("Plain", "p");
    });
    let r = format!("{{REF:{{}}@I:{}}}", id(1).simple());
    let r = |w: &str| r.replacen("{}", w, 1);
    s.parent_mut().add_entry_with_id(EntryId::from(id(6))).unwrap().edit(|e| {
        e.set_unprotected(fields::TITLE, r("T"));
        e.set_unprotected(fields::USERNAME, r("U"));
        e.set_protected(fields::PASSWORD, r("P"));
        e.set_unprotected(fields::URL, r("A"));
        e.set_protected(fields::NOTES, format!("n: {}!", r("N")));
        e.set_unprotected("X", r("P"));
    });
    s.parent_mut().add_entry_with_id(EntryId::from(id(7))).unwrap().edit(|e| {
        e.set_unprotected(fields::TITLE, "dangling");
        e.set_protected(fields::PASSWORD, format!("{{REF:P@I:{}}}", id(99).simple()));
    });
    s.parent_mut().add_entry_with_id(EntryId::from(id(8))).unwrap().edit(|e| {
        e.set_unprotected(fields::TITLE, "loop a");
        e.set_protected(fields::PASSWORD, format!("{{REF:P@I:{}}}", id(9).simple()));
    });
    s.parent_mut().add_entry_with_id(EntryId::from(id(9))).unwrap().edit(|e| {
        e.set_unprotected(fields::TITLE, "loop b");
        e.set_protected(fields::PASSWORD, format!("{{REF:P@I:{}}}", id(8).simple()));
    });
    s.parent_mut().add_entry_with_id(EntryId::from(id(10))).unwrap().edit(|e| {
        e.set_unprotected(fields::TITLE, "bare");
        e.times.expires = Some(false);
        e.times.expiry = t(2031, 1, 1, 0, 0, 0);
    });
    db
}

fn save(db: &KpDb, key_file: Option<&[u8]>) -> Vec<u8> {
    let mut key = keepass::DatabaseKey::new().with_password("pw");
    if let Some(k) = key_file {
        key = key.with_keyfile(&mut &*k).unwrap();
    }
    let mut out = Vec::new();
    db.save(&mut out, key).unwrap();
    out
}

fn opened() -> Database {
    open(&save(&build(), None), &unlock("pw", None)).unwrap()
}

fn text(v: Option<Zeroizing<String>>) -> Option<String> {
    v.map(|s| s.to_string())
}

/// Run once with KDBX_WRITE_FIXTURE=1 to refresh the committed file used by the bridge and Swift tests.
#[test]
fn write_fixture_on_request() {
    if std::env::var_os("KDBX_WRITE_FIXTURE").is_none() {
        return;
    }
    std::fs::write(format!("{FIXTURES}/generated_full.kdbx"), save(&build(), None)).unwrap();
}

#[test]
fn committed_fixture_matches_the_generator() {
    let bytes = std::fs::read(format!("{FIXTURES}/generated_full.kdbx")).unwrap();
    let db = open(&bytes, &unlock("pw", None)).unwrap();
    assert_eq!(db.entries().len(), 10);
    assert_eq!(text(db.password(id(1))), Some("пароль-1".into()));
}

#[test]
fn list_carries_only_non_secret_facts() {
    let db = opened();
    let e = |n| db.entries().iter().find(|e| e.id == id(n)).unwrap().clone();
    let one = e(1);
    assert_eq!(&one.group_path[one.group_path.len() - 3..], ["Работа", "Серверы", "Продакшн"]);
    assert!(one.has_password && one.has_totp && !one.has_passkey);
    assert_eq!(one.tags, ["a", "б"]);
    assert_eq!(one.expires, Some(1893553445));
    assert_eq!(one.modified, Some(1714979289));
    let atts: Vec<_> = one.attachments.iter().map(|a| (a.name.as_str(), a.size)).collect();
    assert_eq!(atts, [("a.txt", 5), ("b.bin", 1), ("big.bin", 1000), ("c.bin", 2), ("d.bin", 3), ("e.bin", 4)]);

    let bare = e(10);
    assert!(!bare.has_password && !bare.has_totp && bare.expires.is_none() && bare.tags.is_empty());
    assert!(bare.attachments.is_empty());
    assert!(e(5).has_passkey);
}

#[test]
fn notes_and_password_are_fetched_on_request() {
    let db = opened();
    assert_eq!(text(db.notes(id(1))), Some("заметка".into()));
    assert_eq!(text(db.notes(id(10))), None);
    assert_eq!(text(db.notes(id(1000))), None);
}

#[test]
fn custom_fields_are_sorted_by_name_and_exclude_standard_totp_and_passkey_fields() {
    let db = opened();
    let f = |n| db.custom_fields(id(n)).into_iter().map(|f| (f.name, f.protected)).collect::<Vec<_>>();
    assert_eq!(f(1), [("Регион".to_string(), false), ("Токен".to_string(), true)]);
    assert!(f(2).is_empty() && f(3).is_empty() && f(4).is_empty());
    assert_eq!(f(5), [("Plain".to_string(), false)]);
    assert!(f(1000).is_empty());
}

#[test]
fn field_value_returns_custom_fields_only() {
    let db = opened();
    assert_eq!(text(db.field_value(id(1), "Токен")), Some("tok-secret".into()));
    assert_eq!(text(db.field_value(id(1), "Регион")), Some("eu".into()));
    for (n, name) in [(1, "Password"), (1, "otp"), (2, "TOTP Seed"), (5, "KPEX_PASSKEY_PRIVATE_KEY_PEM"), (1, "нет"), (1000, "x")] {
        assert_eq!(text(db.field_value(id(n), name)), None, "{name}");
    }
}

#[test]
fn attachment_bytes_respect_the_limit() {
    let db = opened();
    let ok = |n, name: &str, max| db.attachment(id(n), name, max);
    assert_eq!(ok(1, "a.txt", 5).unwrap().unwrap().as_slice(), b"hello");
    assert!(matches!(ok(1, "a.txt", 4), Err(ReadError::TooLarge { size: 5, limit: 4 })));
    assert_eq!(ok(1, "big.bin", 1000).unwrap().unwrap().len(), 1000);
    assert!(matches!(ok(1, "big.bin", 0), Err(ReadError::TooLarge { size: 1000, limit: 0 })));
    assert!(ok(1, "none", 10).unwrap().is_none());
    assert!(ok(1000, "a.txt", 10).unwrap().is_none());
}

#[test]
fn totp_uri_covers_both_kinds_and_reports_unreadable() {
    let db = opened();
    assert_eq!(db.totp_uri(id(1)).unwrap().unwrap().as_str(), OTPAUTH);
    assert_eq!(
        db.totp_uri(id(2)).unwrap().unwrap().as_str(),
        "otpauth://totp/keyward?secret=JBSWY3DPEHPK3PXP&period=30&digits=6"
    );
    assert_eq!(db.totp_uri(id(3)).unwrap().unwrap().as_str(), "steam://JBSWY3DPEHPK3PXP");
    assert!(matches!(db.totp_uri(id(4)), Err(ReadError::Totp(_))));
    assert!(db.entries().iter().find(|e| e.id == id(4)).unwrap().has_totp);
    assert!(db.totp_uri(id(10)).unwrap().is_none());
    assert!(db.totp_uri(id(1000)).unwrap().is_none());
}

#[test]
fn references_resolve_when_the_target_exists() {
    let db = opened();
    let six = db.entries().iter().find(|e| e.id == id(6)).unwrap();
    assert_eq!(six.title.as_deref(), Some("Сервер"));
    assert_eq!(six.username.as_deref(), Some("админ"));
    assert_eq!(six.url.as_deref(), Some("https://example.com"));
    assert_eq!(text(db.password(id(6))), Some("пароль-1".into()));
    assert_eq!(text(db.notes(id(6))), Some("n: заметка!".into()));
    // Custom fields are not resolved.
    assert!(text(db.field_value(id(6), "X")).unwrap().starts_with("{REF:"));
}

#[test]
fn unresolvable_and_looping_references_return_the_raw_text() {
    let db = opened();
    assert_eq!(text(db.password(id(7))), Some(format!("{{REF:P@I:{}}}", id(99).simple())));
    for n in [8, 9] {
        let p = text(db.password(id(n))).unwrap();
        assert!(p.starts_with("{REF:P@I:"), "{p}");
    }
}

#[test]
fn hostile_reference_text_never_panics() {
    let mut kp = build();
    let junk = ["{REF:", "{REF:}", "{REF:P@I:", "{REF:P@I:}}", "{REF:Ж@Я:ы}", "}{REF:P@I:ж", "{REF:P@I:{REF:P@I:{REF:", "{REF:P@I:00000000000000000000000000000001"];
    for (i, j) in junk.iter().enumerate() {
        kp.root_mut().add_entry_with_id(EntryId::from(id(100 + i as u128))).unwrap().edit(|e| {
            e.set_unprotected(fields::TITLE, *j);
            e.set_protected(fields::PASSWORD, *j);
            e.set_unprotected("otp", *j);
        });
    }
    let db = open(&save(&kp, None), &unlock("pw", None)).unwrap();
    for (i, want) in junk.iter().enumerate() {
        let n = 100 + i as u128;
        assert_eq!(text(db.password(id(n))).as_deref(), Some(*want));
        assert!(db.totp_uri(id(n)).is_err());
    }
}

#[test]
fn reference_cycles_and_chains_stop_where_the_guards_say() {
    let mut kp = build();
    let link = |n: u128| format!("{{REF:P@I:{}}}", id(n).simple());
    let mut set = |n: u128, pw: String| {
        kp.root_mut().add_entry_with_id(EntryId::from(id(n))).unwrap().edit(|e| e.set_protected(fields::PASSWORD, pw));
    };
    // A four-entry cycle (even length: the depth limit alone would end on another text): only the "already being expanded" guard gives exactly this text.
    set(20, link(21));
    set(21, link(22));
    set(22, link(23));
    set(23, link(20));
    // A chain of 12 links ending in "end": 8 expansions resolve (from 204), a longer one is cut.
    for n in 200..212 {
        set(n, link(n + 1));
    }
    set(212, "end".into());
    let db = open(&save(&kp, None), &unlock("pw", None)).unwrap();
    assert_eq!(text(db.password(id(20))), Some(link(20)));
    assert_eq!(text(db.password(id(204))), Some("end".into()));
    assert_eq!(text(db.password(id(203))), Some(link(212)));
    assert_eq!(text(db.password(id(200))), Some(link(209)));
}

#[test]
fn an_empty_password_is_not_a_password() {
    let mut kp = build();
    kp.root_mut().add_entry_with_id(EntryId::from(id(30))).unwrap().edit(|e| e.set_protected(fields::PASSWORD, ""));
    let db = open(&save(&kp, None), &unlock("pw", None)).unwrap();
    assert!(!db.entries().iter().find(|e| e.id == id(30)).unwrap().has_password);
}

#[test]
fn passkey_private_key_is_not_reachable_or_printed() {
    let db = opened();
    assert!(db.custom_fields(id(5)).iter().all(|f| !f.name.starts_with("KPEX_")));
    let dump = format!("{db:?} {:?} {:?}", db.entries(), db.custom_fields(id(1)));
    for secret in ["PEM-SECRET", "tok-secret", "пароль-1", "заметка", "JBSWY3DPEHPK3PXP"] {
        assert!(!dump.contains(secret), "{secret} leaked into Debug");
    }
}

#[test]
fn key_file_of_any_kind_is_hashed() {
    let content = b"this is just some text, not a key file at all";
    let bytes = save(&build(), Some(content));
    let db = open(&bytes, &Unlock { password: Some(Zeroizing::new("pw".into())), key_file: Some(Zeroizing::new(content.to_vec())), max_memory_bytes: None }).unwrap();
    assert_eq!(db.entries().len(), 10);
    let other = Unlock { password: Some(Zeroizing::new("pw".into())), key_file: Some(Zeroizing::new(b"other".to_vec())), max_memory_bytes: None };
    assert!(matches!(open(&bytes, &other), Err(keyward_kdbx::OpenError::WrongCredentials)));
}

/// Eight entries, each naming the next one ten times: 10^7 lookups without a budget.
#[test]
fn references_that_multiply_are_cut_short() {
    let mut cfg = DatabaseConfig::default();
    cfg.kdf_config = KdfConfig::Aes { rounds: 10 };
    let mut db = KpDb::with_config(cfg);
    for n in 1..=8u128 {
        let mut root = db.root_mut();
        root.add_entry_with_id(EntryId::from(id(n))).unwrap().edit(|e| {
            e.set_unprotected(fields::TITLE, format!("{{REF:T@I:{}}}", id(n + 1).simple()).repeat(10));
        });
    }
    let db = open(&save(&db, None), &unlock("pw", None)).unwrap();
    for e in db.entries() {
        assert!(e.title.as_ref().unwrap().len() < 100_000, "{}", e.title.as_ref().unwrap().len());
    }
}
