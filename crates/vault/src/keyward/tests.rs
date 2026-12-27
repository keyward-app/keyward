//! A keyward-server account against a loopback stub: login, unlock, sync and
//! read, with the keys and blobs made here the way the server's clients make
//! them.

use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

use base64::Engine as _;
use keyward_core::detail::SecretField;
use keyward_kw::client::{Api, Device};
use keyward_kw::crypto::{item_aad, seal_blob, seal_to_public_key, KdfParams, MasterKey};
use serde_json::{json, Value};

use super::{login, read, sync, unlock};
use crate::session::Session;

const EMAIL: &str = "me@example.net";
const PASSWORD: &str = "correct horse battery";
const FLOOR: KdfParams = KdfParams { memory: 65_536, iters: 3, parallel: 1 };
const SALT: [u8; 16] = [9; 16];
const USER: &str = "user-1";

fn b64(b: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(b)
}

/// One request in, one answer out: `(method, path, body) -> (status, body)`.
type Handler = Arc<dyn Fn(&str, &str, &str) -> (u16, String) + Send + Sync>;

fn serve(handler: Handler) -> (String, Arc<Mutex<Vec<String>>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(Vec::new()));
    let log = seen.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { break };
            stream.set_read_timeout(Some(std::time::Duration::from_secs(5))).unwrap();
            let mut data = Vec::new();
            let mut buf = [0; 4096];
            loop {
                let n = stream.read(&mut buf).unwrap_or(0);
                data.extend_from_slice(&buf[..n]);
                let Some(end) = data.windows(4).position(|w| w == b"\r\n\r\n") else {
                    if n == 0 { break } else { continue }
                };
                let head = String::from_utf8_lossy(&data[..end]).to_lowercase();
                let len = head
                    .lines()
                    .find_map(|l| l.strip_prefix("content-length: ").and_then(|v| v.trim().parse::<usize>().ok()))
                    .unwrap_or(0);
                if data.len() >= end + 4 + len || n == 0 { break }
            }
            let text = String::from_utf8_lossy(&data).to_string();
            let mut line = text.lines().next().unwrap_or("").split_whitespace();
            let (method, path) = (line.next().unwrap_or(""), line.next().unwrap_or(""));
            let body = text.split("\r\n\r\n").nth(1).unwrap_or("");
            log.lock().unwrap().push(format!("{method} {path}"));
            let (status, out) = handler(method, path, body);
            let _ = write!(
                stream,
                "HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{out}",
                out.len()
            );
        }
    });
    (url, seen)
}

/// Everything the server would hold for one account.
struct World {
    secret: [u8; 32],
    personal_key: [u8; 32],
    shared_key: [u8; 32],
    prelogin: Value,
    sync: Value,
    protected_private_key: String,
    auth_hash: String,
}

fn item(vault: &str, key: &[u8; 32], id: &str, kind: &str, payload: Value) -> Value {
    let aad = item_aad(vault, id, kind);
    json!({
        "id": id, "vault_id": vault, "folder_id": null, "item_type": kind,
        "data_enc": seal_blob(payload.to_string().as_bytes(), key, &aad).unwrap(),
        "key_version": 1, "meta": {}, "favorite": false, "archived_at": null, "deleted_at": null,
        "blind_idx": [], "revision_date": "2026-01-01T00:00:00Z", "revision": 1
    })
}

fn world(kdf: &KdfParams) -> World {
    let secret = [0x42u8; 32];
    let public = crypto_box::SecretKey::from(secret).public_key();
    let master = MasterKey::derive(PASSWORD, &SALT, kdf).unwrap();
    let mut pair = secret.to_vec();
    pair.extend_from_slice(&[0x24; 32]);
    let protected = seal_blob(&pair, &master.unlock_key().0, USER.as_bytes()).unwrap();
    let (personal_key, shared_key) = ([0x07u8; 32], [0x08u8; 32]);
    let seal_key = |k: &[u8; 32]| seal_to_public_key(k, &public).unwrap();
    let name = |s: &str, k: &[u8; 32]| seal_blob(s.as_bytes(), k, &[]).unwrap();
    let org_key = [0x09u8; 32];
    let mut folder_item = item("v1", &personal_key, "i-folder", "login", json!({"name": "Filed", "password": "x"}));
    folder_item["folder_id"] = json!("f1");
    let sync = json!({
        "profile": {"user_id": USER, "email": EMAIL, "name": null, "public_key": "p", "identity_public_key": "i",
                    "protected_private_key": protected, "security_stamp": "s"},
        "orgs": [
            {"id": "o1", "name_enc": name("Mine", &org_key), "role": "owner", "wrapped_org_key": seal_key(&org_key),
             "disabled_builtins": [], "revision_date": "2026-01-01T00:00:00Z", "revision": 1},
            {"id": "o2", "name_enc": name("Team", &org_key), "role": "member", "wrapped_org_key": seal_key(&org_key),
             "disabled_builtins": [], "revision_date": "2026-01-01T00:00:00Z", "revision": 1}
        ],
        "vaults": [
            {"id": "v1", "org_id": "o1", "name_enc": name("Personal", &personal_key), "is_default": true, "role": "write",
             "wrapped_vault_key": seal_key(&personal_key), "key_version": 1, "needs_rotation": false,
             "revision_date": "2026-01-01T00:00:00Z", "revision": 1},
            {"id": "v2", "org_id": "o2", "name_enc": name("Shared ops", &shared_key), "is_default": false, "role": "read",
             "wrapped_vault_key": seal_key(&shared_key), "key_version": 1, "needs_rotation": false,
             "revision_date": "2026-01-01T00:00:00Z", "revision": 1}
        ],
        "templates": [],
        "folders": [{"id": "f1", "vault_id": "v1", "name_enc": name("Work", &personal_key),
                     "revision_date": "2026-01-01T00:00:00Z", "revision": 1}],
        "items": [
            item("v1", &personal_key, "i-login", "login", json!({
                "name": "Mail", "username": "me", "password": "pw-1", "url": "https://mail.example.net",
                "notes": "a note", "reprompt": true,
                "passkeys": [{"credentialId": "cred-1", "rpId": "example.net", "userName": "me", "discoverable": "true", "counter": "3"}],
                "password_history": [{"password": "old-pw", "replaced_at": "2025-01-01T00:00:00Z"}],
                "fields": [{"name": "pin", "value": "1234", "type": "hidden"}],
                "imported": {"source": "bitwarden", "secret_like": "must-not-show"}
            })),
            folder_item,
            item("v2", &shared_key, "i-shared", "card", json!({"name": "Team card", "number": "4111111111111111", "exp_month": "9", "exp_year": "29"})),
        ],
        "deleted": {"items": [], "folders": [], "templates": [], "vaults": [], "orgs": []},
        "revoked_vaults": [],
        "revision": 7
    });
    World {
        secret,
        personal_key,
        shared_key,
        prelogin: json!({"kdf_type": "argon2id", "kdf_memory": kdf.memory, "kdf_iters": kdf.iters,
                         "kdf_parallel": kdf.parallel, "kdf_salt": b64(&SALT)}),
        sync,
        protected_private_key: protected,
        auth_hash: b64(&master.auth_hash()),
    }
}

fn handler(w: &Arc<World>) -> Handler {
    let w = w.clone();
    Arc::new(move |method, path, body| match (method, path) {
        ("POST", "/api/v1/prelogin") => (200, w.prelogin.to_string()),
        ("POST", "/api/v1/login") => {
            let sent: Value = serde_json::from_str(body).unwrap_or_default();
            if sent["auth_hash"] != w.auth_hash.as_str() {
                return (401, r#"{"error":{"code":"invalid_credentials","message":"no"}}"#.into());
            }
            assert!(keyward_kw::client::is_uuid(sent["device_id"].as_str().unwrap_or("")), "device id: {sent}");
            let kdf = json!({"type": "argon2id", "memory": w.prelogin["kdf_memory"], "iters": w.prelogin["kdf_iters"],
                             "parallel": w.prelogin["kdf_parallel"]});
            (200, json!({"access_token": "a", "token_type": "Bearer", "expires_in": 3600, "refresh_token": "r",
                         "protected_private_key": w.protected_private_key, "kdf": kdf}).to_string())
        }
        ("GET", "/api/v1/sync") => (200, w.sync.to_string()),
        ("GET", "/api/v1/orgs/o1") => (200, r#"{"is_personal":true}"#.into()),
        ("GET", "/api/v1/orgs/o2") => (200, r#"{"is_personal":false}"#.into()),
        _ => (404, r#"{"error":{"code":"not_found","message":"no"}}"#.into()),
    })
}

fn device() -> Device<'static> {
    Device { id: "0b0b6f3e-3c1a-4c3b-9e0a-5d6f7a8b9c0d", name: "test", platform: "linux" }
}

/// Logs in and syncs against the stub; the session as the vault would keep it.
async fn session_for(url: &str, password: &str) -> anyhow::Result<Session> {
    let api = Api::new(url).unwrap();
    let (tokens, kw) = login::log_in(&api, EMAIL, password, &device(), None).await?;
    let mut db = Session {
        access_token: Some(tokens.access_token),
        refresh_token: Some(tokens.refresh_token),
        keyward: Some(kw),
        ..Session::default()
    };
    sync::run(url, &mut db, |_| Ok(())).await?;
    Ok(db)
}

fn names(c: &keyward_core::items::Catalog) -> Vec<String> {
    let mut v: Vec<String> = c.items.iter().map(|i| i.name.clone()).collect();
    v.sort();
    v
}

#[tokio::test]
async fn kw_login_unlock_sync_roundtrip() {
    let w = Arc::new(world(&FLOOR));
    let (url, _) = serve(handler(&w));
    let db = session_for(&url, PASSWORD).await.unwrap();
    assert!(!db.needs_login());
    assert_eq!(db.entry_count(), 3);

    // The sealed file's JSON keeps working: the session is the same after a round trip.
    let db: Session = serde_json::from_slice(&serde_json::to_vec(&db).unwrap()).unwrap();
    let kw = db.keyward.as_ref().unwrap();
    let key = unlock::unlock(PASSWORD, kw).unwrap();
    assert_eq!(*key, w.secret);

    let c = read::catalog(kw, &key);
    assert_eq!(names(&c), ["Filed", "Mail", "Team card"]);
    let by = |id: &str| c.items.iter().find(|i| i.id == id).unwrap();
    // The personal vault is the account's own; the other vault is a collection of its organisation.
    assert_eq!((by("i-login").org_id.clone(), by("i-login").collection_ids.clone()), (None, vec![]));
    assert_eq!(by("i-shared").org_id.as_deref(), Some("o2"));
    assert_eq!(by("i-shared").collection_ids, ["v2"]);
    assert_eq!(by("i-shared").org_name.as_deref(), Some("Team"));
    assert_eq!(by("i-shared").card_brand.as_deref(), Some("Visa"));
    assert_eq!(by("i-shared").expires.as_deref(), Some("2029-09"));
    assert_eq!(by("i-login").subtitle.as_deref(), Some("me"));
    assert_eq!((by("i-folder").folder_id.as_deref(), by("i-folder").folder_name.as_deref()), (Some("f1"), Some("Work")));
    assert_eq!(c.collections.iter().map(|c| (c.id.as_str(), c.name.as_str(), c.read_only)).collect::<Vec<_>>(), [("v2", "Shared ops", true)]);
    assert_eq!(c.folders.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(), ["Work"]);
    assert_eq!(c.orgs.iter().map(|o| o.name.as_str()).collect::<Vec<_>>(), ["Team"]);

    let d = read::detail(kw, &key, "i-login").unwrap();
    assert_eq!(d.uris, ["https://mail.example.net"]);
    assert!(d.reprompt);
    assert_eq!((d.passkeys.len(), d.passkeys[0].rp_id.as_str(), d.passkeys[0].counter), (1, "example.net", Some(3)));
    assert_eq!(d.password_history.len(), 1);
    // Unknown object keys are never shown, nor is a secret put in the clear in the card.
    let shown = serde_json::to_string(&d).unwrap();
    assert!(!shown.contains("must-not-show") && !shown.contains("imported") && !shown.contains("pw-1") && !shown.contains("1234"), "{shown}");

    let secret = |id: &str, f: SecretField| read::secret(kw, &key, id, &f).map(|s| s.to_string());
    assert_eq!(secret("i-login", SecretField::Password).unwrap(), "pw-1");
    assert_eq!(secret("i-login", SecretField::Custom("pin".into())).unwrap(), "1234");
    assert_eq!(secret("i-login", SecretField::PasswordHistory(0)).unwrap(), "old-pw");
    assert_eq!(secret("i-shared", SecretField::CardExpShort).unwrap(), "09/29");
    assert_eq!(secret("i-login", SecretField::CardNumber).unwrap_err().to_string(), "err.noSuchField");
    assert_eq!(secret("nope", SecretField::Password).unwrap_err().to_string(), "err.itemNotFound");
    let _ = (w.personal_key, w.shared_key);
}

#[tokio::test]
#[allow(non_snake_case)]
async fn kw_unlock_wrong_password_is_badPassword() {
    let w = Arc::new(world(&FLOOR));
    let (url, _) = serve(handler(&w));
    // The server refuses the proof of a wrong password at login...
    let err = session_for(&url, "wrong").await.err().unwrap();
    assert_eq!(err.to_string(), "err.badPassword");
    // ...and the wrapped key refuses it at unlock: the same fault as Bitwarden's.
    let db = session_for(&url, PASSWORD).await.unwrap();
    let err = unlock::unlock("wrong", db.keyward.as_ref().unwrap()).err().unwrap();
    assert_eq!(err.to_string(), "err.badPassword");
}

#[test]
fn kw_kdf_floor_rejected() {
    let p = |memory, iters, parallel| KdfParams { memory, iters, parallel };
    // (asked, stored, expected fault)
    let cases = [
        (p(65_535, 3, 1), None, Some("err.kdfTooWeak")),
        (p(65_536, 2, 1), None, Some("err.kdfTooWeak")),
        (p(65_536, 3, 0), None, Some("err.kdfTooWeak")),
        (p(1_048_577, 3, 1), None, Some("err.kdfTooWeak")),
        (p(65_536, 3, 1), None, None),
        (p(131_072, 4, 2), Some(p(131_072, 4, 2)), None),
        (p(131_072, 5, 2), Some(p(131_072, 4, 2)), None),
        (p(131_071, 4, 2), Some(p(131_072, 4, 2)), Some("err.kdfDowngrade")),
        (p(131_072, 3, 2), Some(p(131_072, 4, 2)), Some("err.kdfDowngrade")),
        (p(131_072, 4, 1), Some(p(131_072, 4, 2)), Some("err.kdfDowngrade")),
    ];
    for (asked, stored, want) in cases {
        let got = login::checked(asked.clone(), stored.as_ref()).err().map(|e| e.to_string());
        assert_eq!(got.as_deref(), want, "{}/{}/{} against {:?}", asked.memory, asked.iters, asked.parallel, stored.map(|s| s.memory));
    }
}

#[tokio::test]
async fn kw_weak_or_downgraded_kdf_stops_before_the_password_is_sent() {
    let w = Arc::new(world(&FLOOR));
    let weak = Arc::new(World { prelogin: json!({"kdf_type": "argon2id", "kdf_memory": 1024, "kdf_iters": 3, "kdf_parallel": 1, "kdf_salt": b64(&SALT)}), ..clone_world(&w) });
    let (url, seen) = serve(handler(&weak));
    let err = session_for(&url, PASSWORD).await.err().unwrap();
    assert_eq!(err.to_string(), "err.kdfTooWeak");
    assert_eq!(*seen.lock().unwrap(), ["POST /api/v1/prelogin"], "no login request after a weak KDF");

    // Downgrade against what the account had at its last login.
    let (url, seen) = serve(handler(&w));
    let api = Api::new(&url).unwrap();
    let mut known = session_for(&url, PASSWORD).await.unwrap().keyward.unwrap();
    known.kdf.iters = 4;
    seen.lock().unwrap().clear();
    let err = login::log_in(&api, EMAIL, PASSWORD, &device(), Some(&known)).await.err().unwrap();
    assert_eq!(err.to_string(), "err.kdfDowngrade");
    assert_eq!(*seen.lock().unwrap(), ["POST /api/v1/prelogin"]);

    // A stored session altered on disk cannot weaken the unlock either.
    known.kdf.memory = 1024;
    assert_eq!(unlock::unlock(PASSWORD, &known).err().unwrap().to_string(), "err.kdfTooWeak");
}

fn clone_world(w: &World) -> World {
    World {
        secret: w.secret,
        personal_key: w.personal_key,
        shared_key: w.shared_key,
        prelogin: w.prelogin.clone(),
        sync: w.sync.clone(),
        protected_private_key: w.protected_private_key.clone(),
        auth_hash: w.auth_hash.clone(),
    }
}

#[tokio::test]
async fn kw_an_unfinished_key_change_hides_nothing() {
    let mut w = world(&FLOOR);
    let fresh = [0x0Au8; 32];
    let public = crypto_box::SecretKey::from(w.secret).public_key();
    let vault = &mut w.sync["vaults"][0];
    vault["key_version"] = json!(2);
    vault["wrapped_vault_key"] = json!(seal_to_public_key(&fresh, &public).unwrap());
    vault["name_enc"] = json!(seal_blob(b"Personal", &fresh, &[]).unwrap());
    vault["previous_key_enc"] = json!(seal_blob(&w.personal_key, &fresh, &[]).unwrap());
    let mut moved = item("v1", &fresh, "i-moved", "login", json!({"name": "Moved", "password": "x"}));
    moved["key_version"] = json!(2);
    w.sync["items"].as_array_mut().unwrap().push(moved);
    let (url, _) = serve(handler(&Arc::new(w)));
    let db = session_for(&url, PASSWORD).await.unwrap();

    let kw = db.keyward.as_ref().unwrap();
    let c = read::catalog(kw, &unlock::unlock(PASSWORD, kw).unwrap());
    assert_eq!(names(&c), ["Filed", "Mail", "Moved", "Team card"]);
    assert_eq!(c.folders.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(), ["Work"]);
}

#[tokio::test]
async fn kw_item_aad_swap_detected() {
    let w = world(&FLOOR);
    let mut moved = clone_world(&w);
    let blob = |id: &str| moved.sync["items"].as_array().unwrap().iter().find(|i| i["id"] == id).unwrap()["data_enc"].clone();
    let (login_blob, folder_blob) = (blob("i-login"), blob("i-folder"));
    // The server hands the login's blob to another item, and retypes a third.
    for it in moved.sync["items"].as_array_mut().unwrap() {
        match it["id"].as_str().unwrap() {
            "i-folder" => it["data_enc"] = login_blob.clone(),
            "i-shared" => { it["item_type"] = json!("note"); }
            _ => {}
        }
    }
    let _ = folder_blob;
    let moved = Arc::new(moved);
    let (url, _) = serve(handler(&moved));
    let db = session_for(&url, PASSWORD).await.unwrap();
    let kw = db.keyward.as_ref().unwrap();
    let key = unlock::unlock(PASSWORD, kw).unwrap();
    // The two tampered items are hidden; the untouched one still shows.
    assert_eq!(names(&read::catalog(kw, &key)), ["Mail"]);
    for id in ["i-folder", "i-shared"] {
        assert!(read::detail(kw, &key, id).is_none(), "{id}");
        assert_eq!(read::secret(kw, &key, id, &SecretField::Password).unwrap_err().to_string(), "err.undecryptable");
    }
}

#[test]
fn kw_device_id_sent_is_a_uuid_even_when_the_shared_file_holds_another_kind() {
    let (_g, _dir) = crate::session::tests::sandbox("kw-device");
    let shared = keyward_core::paths::device_id_file();
    std::fs::create_dir_all(shared.parent().unwrap()).unwrap();
    std::fs::write(&shared, "not-a-uuid-rbw-made").unwrap();
    let id = login::device_id().unwrap();
    assert!(keyward_kw::client::is_uuid(&id), "{id}");
    assert_eq!(login::device_id().unwrap(), id, "stable between logins");
    assert_eq!(std::fs::read_to_string(&shared).unwrap(), "not-a-uuid-rbw-made", "the shared file is left alone");

    // A UUID already there is used as it is.
    std::fs::write(&shared, "0b0b6f3e-3c1a-4c3b-9e0a-5d6f7a8b9c0d").unwrap();
    assert_eq!(login::device_id().unwrap(), "0b0b6f3e-3c1a-4c3b-9e0a-5d6f7a8b9c0d");
}

#[tokio::test]
async fn kw_sync_answering_for_another_account_is_refused() {
    let w = Arc::new(world(&FLOOR));
    let (url, _) = serve(handler(&w));
    let mut db = session_for(&url, PASSWORD).await.unwrap();
    db.keyward.as_mut().unwrap().user_id = "someone-else".into();
    let err = sync::run(&url, &mut db, |_| Ok(())).await.err().unwrap();
    assert!(err.to_string().starts_with("err.syncFailed"), "{err}");
    assert_eq!(db.keyward.as_ref().unwrap().user_id, "someone-else", "nothing was overwritten");
}

/// Against a real keyward-server started by hand: `KW_REAL_URL`,
/// `KW_REAL_EMAIL`, `KW_REAL_PASSWORD`; the account holds a login named
/// "Real item" whose password is "real-pw". Not run by default.
#[tokio::test]
#[ignore]
async fn kw_real_server_login_sync_read() {
    let (url, email, password) = (
        std::env::var("KW_REAL_URL").unwrap(),
        std::env::var("KW_REAL_EMAIL").unwrap(),
        std::env::var("KW_REAL_PASSWORD").unwrap(),
    );
    let api = Api::new(&url).unwrap();
    let (tokens, kw) = login::log_in(&api, &email, &password, &device(), None).await.unwrap();
    let mut db = Session {
        access_token: Some(tokens.access_token),
        refresh_token: Some(tokens.refresh_token),
        keyward: Some(kw),
        ..Session::default()
    };
    let count = sync::run(&url, &mut db, |_| Ok(())).await.unwrap();
    let kw = db.keyward.as_ref().unwrap();
    let key = unlock::unlock(&password, kw).unwrap();
    let c = read::catalog(kw, &key);
    println!("synced {count} items; catalog {:?}; folders {}", names(&c), c.folders.len());
    let it = c.items.iter().find(|i| i.name == "Real item").expect("the item is in the catalog");
    assert_eq!(it.org_id, None, "the default vault of the personal org is the account's own");
    let pw = read::secret(kw, &key, &it.id, &SecretField::Password).unwrap();
    assert_eq!(pw.as_str(), "real-pw");
    assert_eq!(unlock::unlock("wrong password", kw).err().unwrap().to_string(), "err.badPassword");
}

#[tokio::test]
async fn kw_account_is_unlocked_after_unlock_and_locked_after_lock() {
    use keyward_core::accounts::{Account, ServerKind};
    use keyward_core::vault_state::VaultState;
    let w = Arc::new(world(&FLOOR));
    let (url, _) = serve(handler(&w));
    let db = Arc::new(session_for(&url, PASSWORD).await.unwrap());
    let mut v = crate::Vault::for_account(Account::with_kind(&url, EMAIL, None, ServerKind::Keyward));
    assert!(matches!(v.state_of(Ok(db.clone())), VaultState::Locked { .. }));
    v.kw = Some(unlock::unlock(PASSWORD, db.keyward.as_ref().unwrap()).unwrap());
    assert!(matches!(v.state_of(Ok(db.clone())), VaultState::Unlocked { entries: 3, .. }));
    v.lock();
    assert!(matches!(v.state_of(Ok(db.clone())), VaultState::Locked { .. }));

    // The same address set up as the other kind does not read this session.
    assert!(v.is_ours(&db));
    let other = crate::Vault::for_account(Account::new(&url, EMAIL, None));
    assert!(!other.is_ours(&db));
}

#[tokio::test]
async fn kw_sync_keeps_the_private_key_that_matches_the_stored_kdf() {
    let mut w = world(&FLOOR);
    w.sync["profile"]["protected_private_key"] = json!("changed-elsewhere");
    let w = Arc::new(w);
    let (url, _) = serve(handler(&w));
    let db = session_for(&url, PASSWORD).await.unwrap();
    let kw = db.keyward.as_ref().unwrap();
    assert_eq!(*unlock::unlock(PASSWORD, kw).unwrap(), w.secret);
    assert!(unlock::opens(PASSWORD, kw, &w.secret).unwrap());
    assert!(!unlock::opens("wrong", kw, &w.secret).unwrap());
    assert!(!unlock::opens(PASSWORD, kw, &[0; 32]).unwrap(), "another account's key");
}

/// A server that takes only `access`, and trades refresh token "r" for it.
fn expiring(w: &Arc<World>, access: &'static str) -> Handler {
    let inner = handler(w);
    let fresh = Mutex::new(false);
    Arc::new(move |method, path, body| {
        let mut fresh = fresh.lock().unwrap();
        match (method, path) {
            ("GET", "/api/v1/sync") if !*fresh => (401, r#"{"error":{"code":"unauthorized","message":"no"}}"#.into()),
            ("POST", "/api/v1/refresh") => {
                let sent: Value = serde_json::from_str(body).unwrap();
                if sent["refresh_token"] != "r" || sent["device_id"] != device().id {
                    return (401, r#"{"error":{"code":"invalid_credentials","message":"no"}}"#.into());
                }
                *fresh = true;
                (200, json!({"access_token": access, "token_type": "Bearer", "expires_in": 900, "refresh_token": "r2"}).to_string())
            }
            _ => inner(method, path, body),
        }
    })
}

#[tokio::test]
async fn kw_refresh_rotation_persisted_before_retry() {
    let w = Arc::new(world(&FLOOR));
    let (url, _) = serve(handler(&w));
    let mut db = session_for(&url, PASSWORD).await.unwrap();
    let (url, seen) = serve(expiring(&w, "a2"));
    let mut saved = Vec::new();
    sync::run(&url, &mut db, |db| {
        saved.push((db.refresh_token.clone().unwrap(), seen.lock().unwrap().len()));
        Ok(())
    })
    .await
    .unwrap();
    // Saved after the refresh (request 2) and before the second sync; the
    // organisations were known and not asked about again.
    assert_eq!(saved, [("r2".to_string(), 2), ("r2".to_string(), 3)]);
    assert_eq!(*seen.lock().unwrap(), ["GET /api/v1/sync", "POST /api/v1/refresh", "GET /api/v1/sync"]);
    assert_eq!(db.access_token.as_deref(), Some("a2"));
    assert_eq!(db.keyward.as_ref().unwrap().personal_orgs, ["o1"]);
}

#[tokio::test]
async fn kw_refused_refresh_asks_for_a_login_and_an_outage_does_not() {
    let w = Arc::new(world(&FLOOR));
    let (url, _) = serve(handler(&w));
    let fresh = session_for(&url, PASSWORD).await.unwrap();

    let mut db = fresh.clone();
    db.refresh_token = Some("spent".into());
    let (url, _) = serve(expiring(&w, "a2"));
    let err = sync::run(&url, &mut db, |_| Ok(())).await.err().unwrap();
    assert_eq!(err.to_string(), "err.sessionEnded");
    assert!(db.needs_login());

    let mut db = fresh;
    let (url, _) = serve(Arc::new(|_, path, _| if path.ends_with("/sync") { (401, String::new()) } else { (503, String::new()) }));
    assert!(sync::run(&url, &mut db, |_| Ok(())).await.is_err());
    assert!(!db.needs_login(), "a server that is down does not sign the person out");
}

mod writes {
    use keyward_core::edits::{CardEdit, CustomEdit, CustomRename, ItemEdit};
    use keyward_core::items::ItemKind;
    use keyward_kw::crypto::open;

    use super::super::read::Contents;
    use super::super::write::{apply, plan_create, plan_purge, plan_rename_folder, plan_update, personal, writable, Op};
    use super::*;

    /// (method, path, body) of what reached the stub.
    type Seen = Arc<Mutex<Vec<(String, String, String)>>>;

    fn dto(id: &str, key: &[u8; 32]) -> String {
        item("v1", key, id, "login", json!({"name": "x"})).to_string()
    }

    /// The server's side of a write: items and folders answer as the real routes do.
    fn writing(w: &Arc<World>, put: u16) -> (String, Seen) {
        let inner = handler(w);
        let key = w.personal_key;
        let seen = Seen::default();
        let log = seen.clone();
        let (url, _) = serve(Arc::new(move |method, path, body| {
            if method != "GET" && !path.ends_with("/refresh") {
                log.lock().unwrap().push((method.into(), path.into(), body.into()));
            }
            match (method, path) {
                ("POST", "/api/v1/items") => (201, dto("made", &key)),
                ("PUT", p) if p.starts_with("/api/v1/items/") => match put {
                    200 => (200, dto("i-login", &key)),
                    status => (status, r#"{"error":{"code":"conflict","message":"stale"}}"#.into()),
                },
                ("POST", "/api/v1/folders") => (201, json!({"id": "f-new", "vault_id": "v1", "name_enc": "n", "revision_date": "d", "revision": 1}).to_string()),
                ("PUT", p) if p.starts_with("/api/v1/folders/") && put != 200 => (put, r#"{"error":{"code":"conflict","message":"stale"}}"#.into()),
                ("PUT", p) if p.starts_with("/api/v1/folders/") => (200, json!({"id": "f1", "vault_id": "v1", "name_enc": "n", "revision_date": "d", "revision": 1}).to_string()),
                ("DELETE", p) if p.starts_with("/api/v1/folders/") || p.ends_with("/hard") => (204, String::new()),
                ("DELETE" | "POST", p) if p.starts_with("/api/v1/items/") => (200, String::new()),
                _ => inner(method, path, body),
            }
        }));
        (url, seen)
    }

    async fn run<T>(
        w: &World,
        url: &str,
        db: &Session,
        plan: impl FnOnce(&Contents) -> anyhow::Result<(Op, T)>,
    ) -> anyhow::Result<(Option<String>, T)> {
        let id = format!("kw-write-{}", keyward_kw::client::random_uuid());
        crate::sync::write(&id, url, || Ok(db.clone()), |_| Ok(()), |kw| plan(&Contents::open(kw, &w.secret).unwrap())).await
    }

    fn named(name: &str) -> ItemEdit {
        ItemEdit { name: Some(name.into()), ..Default::default() }
    }

    fn secret(s: &str) -> keyward_core::proto::Secret {
        s.to_string().into()
    }

    fn payload_of(body: &str, key: &[u8; 32], vault: &str, id: &str, kind: &str) -> Value {
        let body: Value = serde_json::from_str(body).unwrap();
        let bytes = open(body["data_enc"].as_str().unwrap(), key, &item_aad(vault, id, kind)).unwrap();
        serde_json::from_slice(&bytes).unwrap()
    }

    async fn stand(w: World) -> (Arc<World>, Session) {
        let w = Arc::new(w);
        let (url, _) = serve(handler(&w));
        let db = session_for(&url, PASSWORD).await.unwrap();
        (w, db)
    }

    #[tokio::test]
    async fn a_created_item_opens_with_the_read_path_in_the_personal_vault() {
        let (w, db) = stand(world(&FLOOR)).await;
        let (url, seen) = writing(&w, 200);
        let edit = ItemEdit {
            name: Some(" Bank ".into()),
            username: Some("me".into()),
            password: Some(secret("pw-new")),
            uris: Some(vec!["https://bank.example".into(), " ".into()]),
            favorite: Some(true),
            ..Default::default()
        };
        let (_, id) = run(&w, &url, &db, |c| plan_create(c, 1, Some("f1".into()), None, &[], &edit)).await.unwrap();

        let sent = seen.lock().unwrap().clone();
        assert_eq!((sent.len(), sent[0].0.as_str(), sent[0].1.as_str()), (1, "POST", "/api/v1/items"));
        let body: Value = serde_json::from_str(&sent[0].2).unwrap();
        assert!(keyward_kw::client::is_uuid(&id) && body["item_id"] == id.as_str());
        assert_eq!(
            (&body["vault_id"], &body["item_type"], &body["key_version"], &body["favorite"], &body["folder_id"]),
            (&json!("v1"), &json!("login"), &json!(1), &json!(true), &json!("f1"))
        );

        // What the next sync would bring back is read as any item is.
        let mut served = world(&FLOOR);
        let mut made = item("v1", &w.personal_key, &id, "login", json!({}));
        for name in ["data_enc", "folder_id", "favorite"] {
            made[name] = body[name].clone();
        }
        served.sync["items"].as_array_mut().unwrap().push(made);
        let (w2, db2) = stand(served).await;
        let (kw, key) = (db2.keyward.as_ref().unwrap(), w2.secret);
        let d = read::detail(kw, &key, &id).unwrap();
        assert_eq!((d.name.as_str(), d.uris.clone(), d.favorite, d.folder_name.as_deref()), ("Bank", vec!["https://bank.example".to_string()], true, Some("Work")));
        assert_eq!(read::secret(kw, &key, &id, &SecretField::Password).unwrap().to_string(), "pw-new");
    }

    #[tokio::test]
    async fn a_new_item_is_refused_before_any_request_unless_it_has_a_writable_place() {
        let mut served = world(&FLOOR);
        served.sync["vaults"][1]["role"] = json!("write");
        let (w, db) = stand(served).await;
        let (url, seen) = writing(&w, 200);
        let two = ["v2".to_string(), "v1".to_string()];
        // (kind, name, org, collections, error)
        for (kind, name, org, collections, want) in [
            (1, "ok", None, vec![], None),
            (1, "ok", Some("o2"), vec!["v2".to_string()], None),
            (2, "note", None, vec![], None),
            (1, "  ", None, vec![], Some("err.itemNeedsName")),
            (5, "ssh", None, vec![], Some("err.unsupportedByServer")),
            (9, "x", None, vec![], Some("err.itemKindNotCreatable")),
            (1, "x", None, vec!["v2".to_string()], Some("err.collectionsNeedOrg")),
            (1, "x", Some("o2"), vec![], Some("err.collectionRequired")),
            (1, "x", Some("o2"), two.to_vec(), Some("err.unsupportedByServer")),
            (1, "x", Some("o2"), vec!["nope".to_string()], Some("err.collectionNotFound")),
            (1, "x", Some("o2"), vec!["v1".to_string()], Some("err.collectionNotFound")),
            (1, "x", Some("o1"), vec!["v2".to_string()], Some("err.collectionNotInOrg")),
        ] {
            let before = seen.lock().unwrap().len();
            let r = run(&w, &url, &db, |c| plan_create(c, kind, None, org, &collections, &named(name))).await;
            let sent = seen.lock().unwrap().len() - before;
            match want {
                None => assert!(r.is_ok() && sent == 1, "{name} {org:?}: {:?}", r.err()),
                Some(code) => assert!(r.err().unwrap().to_string() == code && sent == 0, "{code}"),
            }
        }
        // The collection's vault is where it goes.
        let sent = seen.lock().unwrap();
        assert_eq!(serde_json::from_str::<Value>(&sent[1].2).unwrap()["vault_id"], "v2");
    }

    #[tokio::test]
    async fn a_read_only_vault_is_refused_before_any_request() {
        let mut served = world(&FLOOR);
        served.sync["folders"].as_array_mut().unwrap().push(json!({"id": "f2", "vault_id": "v2", "name_enc": "x", "revision_date": "d", "revision": 1}));
        let (w, db) = stand(served).await;
        let (url, seen) = writing(&w, 200);
        let want = "err.collectionReadOnly";
        let e = |r: anyhow::Result<(Option<String>, ())>| r.err().unwrap().to_string();
        assert_eq!(e(run(&w, &url, &db, |c| plan_update(c, "i-shared", &named("x")).map(|(o, _)| (o, ()))).await), want);
        assert_eq!(e(run(&w, &url, &db, |c| writable(c, "i-shared").map(|_| (Op::Trash("i-shared".into()), ()))).await), want);
        assert_eq!(e(run(&w, &url, &db, |c| plan_purge(c, &["i-shared".into()]).map(|(o, _)| (o, ()))).await), want);
        assert_eq!(e(run(&w, &url, &db, |c| plan_rename_folder(c, "f2", "x")).await), want);
        assert_eq!(e(run(&w, &url, &db, |c| plan_create(c, 1, None, Some("o2"), &["v2".to_string()], &named("x")).map(|(o, _)| (o, ()))).await), want);
        assert!(seen.lock().unwrap().is_empty());
        assert!(personal(&Contents::open(db.keyward.as_ref().unwrap(), &w.secret).unwrap()).is_ok());
    }

    #[tokio::test]
    async fn an_item_that_did_not_decrypt_is_never_written_over() {
        let mut served = world(&FLOOR);
        let mut bad = item("v1", &served.personal_key, "i-bad", "login", json!({"name": "x"}));
        bad["data_enc"] = json!(b64(&[1; 40]));
        let mut array = item("v1", &served.personal_key, "i-array", "login", json!([1]));
        array["revision_date"] = json!("2026-01-01T00:00:00Z");
        served.sync["items"].as_array_mut().unwrap().extend([bad, array]);
        let (w, db) = stand(served).await;
        let (url, seen) = writing(&w, 200);
        for id in ["i-bad", "i-array"] {
            let r = run(&w, &url, &db, |c| plan_update(c, id, &named("x"))).await;
            assert_eq!(r.err().unwrap().to_string(), "err.undecryptable");
        }
        assert!(seen.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn an_edit_sends_the_rest_back_as_it_was() {
        let (w, db) = stand(world(&FLOOR)).await;
        let (url, seen) = writing(&w, 200);
        let edit = ItemEdit {
            name: Some("Mail 2".into()),
            password: Some(secret("pw-2")),
            custom: vec![CustomEdit { name: "extra".into(), value: secret("e"), kind: 0, linked_id: None }],
            folder_id: Some(Some("f1".into())),
            favorite: Some(true),
            ..Default::default()
        };
        let (_, name) = run(&w, &url, &db, |c| plan_update(c, "i-login", &edit)).await.unwrap();
        assert_eq!(name, "Mail 2");
        let sent = seen.lock().unwrap().clone();
        assert_eq!((sent.len(), sent[0].0.as_str(), sent[0].1.as_str()), (1, "PUT", "/api/v1/items/i-login"));
        let body: Value = serde_json::from_str(&sent[0].2).unwrap();
        assert_eq!(
            (&body["revision_date"], &body["meta"], &body["blind_idx"], &body["key_version"], &body["vault_id"], &body["item_type"]),
            (&json!("2026-01-01T00:00:00Z"), &json!({}), &json!([]), &json!(1), &json!("v1"), &json!("login"))
        );
        assert_eq!((&body["favorite"], &body["folder_id"]), (&json!(true), &json!("f1")));

        let now = payload_of(&sent[0].2, &w.personal_key, "v1", "i-login", "login");
        let was = &w.sync["items"][0];
        let before = payload_of(&json!({"data_enc": was["data_enc"]}).to_string(), &w.personal_key, "v1", "i-login", "login");
        assert_eq!((&now["name"], &now["password"]), (&json!("Mail 2"), &json!("pw-2")));
        for kept in ["imported", "passkeys", "username", "url", "notes", "reprompt"] {
            assert_eq!(now[kept], before[kept], "{kept}");
        }
        assert_eq!(now["password_history"][0]["password"], "pw-1");
        assert_eq!(now["password_history"][1], before["password_history"][0]);
        assert_eq!(now["fields"], json!([{"name": "pin", "value": "1234", "type": "hidden"}, {"name": "extra", "value": "e", "type": "text"}]));
    }

    #[tokio::test]
    async fn an_edit_can_clear_the_folder_but_not_use_another_vaults() {
        let mut served = world(&FLOOR);
        served.sync["folders"].as_array_mut().unwrap().push(json!({"id": "f2", "vault_id": "v2", "name_enc": "x", "revision_date": "d", "revision": 1}));
        let (w, db) = stand(served).await;
        let (url, seen) = writing(&w, 200);
        let moved = |f: Option<Option<&str>>| ItemEdit { folder_id: f.map(|f| f.map(String::from)), favorite: Some(false), ..Default::default() };
        for (folder, want) in [(Some(None), Ok(Value::Null)), (Some(Some("f2")), Err("err.folderNotFound")), (Some(Some("nope")), Err("err.folderNotFound"))] {
            let r = run(&w, &url, &db, |c| plan_update(c, "i-folder", &moved(folder))).await;
            match want {
                Ok(v) => {
                    r.unwrap();
                    let sent = seen.lock().unwrap();
                    assert_eq!(serde_json::from_str::<Value>(&sent[0].2).unwrap()["folder_id"], v);
                }
                Err(code) => assert_eq!(r.err().unwrap().to_string(), code),
            }
        }
        assert_eq!(seen.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn a_conflict_is_an_error_and_is_not_repeated() {
        let (w, db) = stand(world(&FLOOR)).await;
        let (url, seen) = writing(&w, 409);
        let r = run(&w, &url, &db, |c| plan_update(c, "i-login", &named("Mail 2"))).await;
        assert_eq!(r.err().unwrap().to_string(), "err.changedElsewhere");
        assert_eq!(seen.lock().unwrap().len(), 1);
        let r = run(&w, &url, &db, |c| plan_rename_folder(c, "f1", "Work 2")).await;
        assert_eq!(r.err().unwrap().to_string(), "err.changedElsewhere");
    }

    /// The server takes only access token "a2", trades refresh token "r" for it, and refuses writes with any other.
    fn expired(w: &Arc<World>, always: bool) -> (String, Seen) {
        let seen = Seen::default();
        let log = seen.clone();
        let fresh = Mutex::new(false);
        let key = w.personal_key;
        let (url, _) = serve(Arc::new(move |method, path, body| {
            log.lock().unwrap().push((method.into(), path.into(), body.into()));
            match (method, path) {
                ("POST", "/api/v1/refresh") => {
                    *fresh.lock().unwrap() = true;
                    (200, json!({"access_token": "a2", "token_type": "Bearer", "expires_in": 900, "refresh_token": "r2"}).to_string())
                }
                ("PUT", _) if always || !*fresh.lock().unwrap() => (401, r#"{"error":{"code":"unauthorized","message":"no"}}"#.into()),
                ("PUT", _) => (200, dto("i-login", &key)),
                _ => (404, "{}".into()),
            }
        }));
        (url, seen)
    }

    #[tokio::test]
    async fn an_expired_token_is_refreshed_and_saved_before_the_write_is_repeated_once() {
        let (w, db) = stand(world(&FLOOR)).await;
        let id = format!("kw-write-{}", keyward_kw::client::random_uuid());
        for (always, want_err) in [(false, None), (true, Some("err.sessionEnded"))] {
            let (url, seen) = expired(&w, always);
            let saved = Mutex::new(Vec::new());
            let r = crate::sync::write(&id, &url, || Ok(db.clone()), |s| {
                saved.lock().unwrap().push((s.refresh_token.clone().unwrap(), seen.lock().unwrap().len()));
                Ok(())
            }, |kw| plan_update(&Contents::open(kw, &w.secret).unwrap(), "i-login", &named("x")).map(|(o, _)| (o, ()))).await;
            let sent: Vec<String> = seen.lock().unwrap().iter().map(|(m, p, _)| format!("{m} {p}")).collect();
            // Saved right after the refresh (request 2), before the repeat.
            assert_eq!(*saved.lock().unwrap(), [("r2".to_string(), 2)]);
            assert_eq!(sent, ["PUT /api/v1/items/i-login", "POST /api/v1/refresh", "PUT /api/v1/items/i-login"]);
            assert_eq!(r.err().map(|e| e.to_string()).as_deref(), want_err);
        }
    }

    #[tokio::test]
    async fn trash_restore_purge_and_folders_call_their_routes() {
        let mut served = world(&FLOOR);
        let mut gone = item("v1", &served.personal_key, "i-gone", "login", json!({"name": "g"}));
        gone["deleted_at"] = json!("2026-01-02T00:00:00Z");
        served.sync["items"].as_array_mut().unwrap().push(gone);
        let (w, db) = stand(served).await;
        let (url, seen) = writing(&w, 200);

        run(&w, &url, &db, |c| writable(c, "i-login").map(|_| (Op::Trash("i-login".into()), ()))).await.unwrap();
        run(&w, &url, &db, |c| writable(c, "i-gone").map(|_| (Op::Restore("i-gone".into()), ()))).await.unwrap();
        let ids = ["i-gone".to_string(), "i-gone".to_string()];
        let (_, count) = run(&w, &url, &db, |c| plan_purge(c, &ids)).await.unwrap();
        assert_eq!(count, 1, "the same id twice is one request");
        let (id, _) = run(&w, &url, &db, |c| {
            let (vault, _) = personal(c)?;
            Ok((Op::CreateFolder { vault_id: vault.clone(), name_enc: "n".into() }, ()))
        })
        .await
        .unwrap();
        assert_eq!(id.as_deref(), Some("f-new"));
        run(&w, &url, &db, |c| plan_rename_folder(c, "f1", "  Renamed ")).await.unwrap();
        run(&w, &url, &db, |c| super::super::write::writable_folder(c, "f1").map(|_| (Op::DeleteFolder("f1".into()), ()))).await.unwrap();

        let sent = seen.lock().unwrap().clone();
        let routes: Vec<String> = sent.iter().map(|(m, p, _)| format!("{m} {p}")).collect();
        assert_eq!(
            routes,
            [
                "DELETE /api/v1/items/i-login",
                "POST /api/v1/items/i-gone/restore",
                "DELETE /api/v1/items/i-gone/hard",
                "POST /api/v1/folders",
                "PUT /api/v1/folders/f1",
                "DELETE /api/v1/folders/f1",
            ]
        );
        let rename: Value = serde_json::from_str(&sent[4].2).unwrap();
        assert_eq!(rename["revision_date"], "2026-01-01T00:00:00Z");
        assert_eq!(open(rename["name_enc"].as_str().unwrap(), &w.personal_key, &[]).unwrap(), b"Renamed");
    }

    #[tokio::test]
    async fn purge_takes_only_what_is_in_the_trash_and_a_folder_needs_a_name() {
        let (w, db) = stand(world(&FLOOR)).await;
        let (url, seen) = writing(&w, 200);
        let r = run(&w, &url, &db, |c| plan_purge(c, &["i-login".into()])).await;
        assert_eq!(r.err().unwrap().to_string(), "err.deleteOnlyFromTrash");
        let r = run(&w, &url, &db, |c| plan_purge(c, &["nope".into()])).await;
        assert_eq!(r.err().unwrap().to_string(), "err.itemNotFoundSync");
        let r = run(&w, &url, &db, |c| plan_rename_folder(c, "f1", " ")).await;
        assert_eq!(r.err().unwrap().to_string(), "err.nameEmpty");
        let r = run(&w, &url, &db, |c| plan_rename_folder(c, "nope", "x")).await;
        assert_eq!(r.err().unwrap().to_string(), "err.folderNotFound");
        assert!(seen.lock().unwrap().is_empty());
    }

    /// Against a real keyward-server started by hand, with a fresh account:
    /// `KW_REAL_URL`, `KW_REAL_EMAIL`, `KW_REAL_PASSWORD`. Not run by default.
    #[tokio::test]
    #[ignore]
    async fn kw_real_server_writes() {
        let (url, email, password) = (
            std::env::var("KW_REAL_URL").unwrap(),
            std::env::var("KW_REAL_EMAIL").unwrap(),
            std::env::var("KW_REAL_PASSWORD").unwrap(),
        );
        let api = Api::new(&url).unwrap();
        let (tokens, kw) = login::log_in(&api, &email, &password, &device(), None).await.unwrap();
        let mut db = Session {
            access_token: Some(tokens.access_token),
            refresh_token: Some(tokens.refresh_token),
            keyward: Some(kw),
            ..Session::default()
        };
        sync::run(&url, &mut db, |_| Ok(())).await.unwrap();
        let key = unlock::unlock(&password, db.keyward.as_ref().unwrap()).unwrap();
        let id = format!("kw-live-{}", keyward_kw::client::random_uuid());
        // One write under the lock, then a sync, as `Vault` does.
        macro_rules! go {
            ($plan:expr) => {{
                let seen = db.clone();
                let done = crate::sync::write(&id, &url, || Ok(seen), |_| Ok(()), |kw| {
                    #[allow(clippy::redundant_closure_call)]
                    ($plan)(&Contents::open(kw, &key).unwrap())
                })
                .await;
                done
            }};
        }
        macro_rules! resync {
            () => {
                sync::run(&url, &mut db, |_| Ok(())).await.unwrap()
            };
        }
        let find = |db: &Session, id: &str| read::catalog(db.keyward.as_ref().unwrap(), &key).items.into_iter().find(|i| i.id == id);

        let folder = go!(|c: &Contents| {
            let (vault, place) = personal(c)?;
            let name_enc = keyward_kw::crypto::seal_blob(b"Live folder", &place.key, &[]).unwrap();
            anyhow::Ok((Op::CreateFolder { vault_id: vault.clone(), name_enc }, ()))
        })
        .unwrap()
        .0
        .unwrap();
        resync!();
        go!(|c: &Contents| plan_rename_folder(c, &folder, "Live renamed")).unwrap();
        resync!();
        let names = read::catalog(db.keyward.as_ref().unwrap(), &key).folders;
        assert!(names.iter().any(|f| f.name == "Live renamed"), "{}", names.len());

        let made = ItemEdit {
            name: Some("Live item".into()),
            username: Some("u".into()),
            password: Some(secret("p1")),
            ..Default::default()
        };
        let (_, item_id) = go!(|c: &Contents| plan_create(c, 1, Some(folder.clone()), None, &[], &made)).unwrap();
        resync!();
        assert_eq!(find(&db, &item_id).unwrap().folder_name.as_deref(), Some("Live renamed"));
        let kw = db.keyward.as_ref().unwrap();
        assert_eq!(read::secret(kw, &key, &item_id, &SecretField::Password).unwrap().as_str(), "p1");

        let stale = db.clone();
        let changed = ItemEdit { password: Some(secret("p2")), favorite: Some(true), ..Default::default() };
        go!(|c: &Contents| plan_update(c, &item_id, &changed)).unwrap();
        resync!();
        let it = find(&db, &item_id).unwrap();
        assert!(it.favorite);
        let kw = db.keyward.as_ref().unwrap();
        assert_eq!(read::secret(kw, &key, &item_id, &SecretField::Password).unwrap().as_str(), "p2");
        assert_eq!(read::secret(kw, &key, &item_id, &SecretField::PasswordHistory(0)).unwrap().as_str(), "p1");

        // A write based on the copy from before the edit is refused.
        let mut old = stale;
        let r = crate::sync::write(&id, &url, || Ok(old.clone()), |_| Ok(()), |kw| {
            plan_update(&Contents::open(kw, &key).unwrap(), &item_id, &named("Stale name")).map(|(o, _)| (o, ()))
        })
        .await;
        assert_eq!(r.err().unwrap().to_string(), "err.changedElsewhere");
        old.access_token = None;

        go!(|c: &Contents| writable(c, &item_id).map(|_| (Op::Trash(item_id.clone()), ()))).unwrap();
        resync!();
        assert!(find(&db, &item_id).unwrap().deleted);
        go!(|c: &Contents| writable(c, &item_id).map(|_| (Op::Restore(item_id.clone()), ()))).unwrap();
        resync!();
        assert!(!find(&db, &item_id).unwrap().deleted);
        go!(|c: &Contents| writable(c, &item_id).map(|_| (Op::Trash(item_id.clone()), ()))).unwrap();
        resync!();
        go!(|c: &Contents| plan_purge(c, &[item_id.clone()]).map(|(o, _)| (o, ()))).unwrap();
        resync!();
        assert!(find(&db, &item_id).is_none());
        go!(|c: &Contents| super::super::write::writable_folder(c, &folder).map(|_| (Op::DeleteFolder(folder.clone()), ()))).unwrap();
        resync!();
        assert!(read::catalog(db.keyward.as_ref().unwrap(), &key).folders.iter().all(|f| f.name != "Live renamed"));
        println!("live writes: ok");
    }

    fn edit(f: impl FnOnce(&mut ItemEdit)) -> ItemEdit {
        let mut e = ItemEdit::default();
        f(&mut e);
        e
    }

    fn custom(name: &str, value: &str, kind: u8) -> CustomEdit {
        CustomEdit { name: name.into(), value: secret(value), kind, linked_id: None }
    }

    #[test]
    fn apply_changes_known_members_in_place_and_keeps_the_rest() {
        let listed = json!({"name": "A", "imported": {"x": 1}, "legacy": "L", "fields": [
            {"name": "odd", "value": "v", "type": "future", "extra": 1}, {"name": "b", "value": "1", "type": "text"}]});
        let history5: Vec<Value> = (1..=5).map(|i| json!({"password": format!("h{i}"), "replaced_at": "t"})).collect();
        type Row = (&'static str, ItemKind, Value, ItemEdit, Result<Vec<(&'static str, Option<Value>)>, &'static str>);
        let rows: Vec<Row> = vec![
            ("unknown members survive", ItemKind::Login, listed.clone(), edit(|e| e.name = Some("B".into())),
                Ok(vec![("/name", Some(json!("B"))), ("/imported/x", Some(json!(1))), ("/fields/0/extra", Some(json!(1)))])),
            ("a new password files the old one", ItemKind::Login, json!({"name": "A", "password": "p1"}), edit(|e| e.password = Some(secret("p2"))),
                Ok(vec![("/password", Some(json!("p2"))), ("/password_history/0/password", Some(json!("p1")))])),
            ("the same password files nothing", ItemKind::Login, json!({"name": "A", "password": "p1"}), edit(|e| e.password = Some(secret("p1"))),
                Ok(vec![("/password_history", None)])),
            ("a first password files nothing", ItemKind::Login, json!({"name": "A"}), edit(|e| e.password = Some(secret("p1"))),
                Ok(vec![("/password_history", None), ("/password", Some(json!("p1")))])),
            ("history stops at five, newest first", ItemKind::Login, json!({"password": "p", "password_history": history5}), edit(|e| e.password = Some(secret("q"))),
                Ok(vec![("/password_history/0/password", Some(json!("p"))), ("/password_history/4/password", Some(json!("h4"))), ("/password_history/5", None)])),
            ("an emptied member becomes null", ItemKind::Login, json!({"username": "u"}), edit(|e| e.username = Some(String::new())),
                Ok(vec![("/username", Some(Value::Null))])),
            ("an empty one that was absent stays absent", ItemKind::Login, json!({}), edit(|e| e.username = Some(String::new())),
                Ok(vec![("/username", None)])),
            ("urls: first is url, the rest urls", ItemKind::Login, json!({}), edit(|e| e.uris = Some(vec!["a".into(), " b ".into(), "".into()])),
                Ok(vec![("/url", Some(json!("a"))), ("/urls", Some(json!(["b"])))])),
            ("urls: one address leaves urls alone", ItemKind::Login, json!({}), edit(|e| e.uris = Some(vec!["a".into()])),
                Ok(vec![("/urls", None)])),
            ("urls: emptied", ItemKind::Login, json!({"url": "a", "urls": ["b"]}), edit(|e| e.uris = Some(vec![])),
                Ok(vec![("/url", Some(Value::Null)), ("/urls", Some(json!([])))])),
            ("reprompt off on an item that never had it adds nothing", ItemKind::Login, json!({}), edit(|e| e.reprompt = Some(false)),
                Ok(vec![("/reprompt", None)])),
            ("reprompt on", ItemKind::Login, json!({}), edit(|e| e.reprompt = Some(true)), Ok(vec![("/reprompt", Some(json!(true)))])),
            ("reprompt off", ItemKind::Login, json!({"reprompt": true}), edit(|e| e.reprompt = Some(false)), Ok(vec![("/reprompt", Some(json!(false)))])),
            ("a card's fields", ItemKind::Card, json!({"code": "1"}), edit(|e| e.card = Some(CardEdit { number: Some(secret("4111")), code: Some(secret(" ")), ..Default::default() })),
                Ok(vec![("/number", Some(json!("4111"))), ("/code", Some(Value::Null))])),
            ("login fields are not put in a note", ItemKind::SecureNote, json!({}), edit(|e| e.password = Some(secret("p"))), Ok(vec![("/password", None)])),
            ("a listed field keeps its unknown type and members", ItemKind::Login, listed.clone(), edit(|e| e.custom = vec![custom("odd", "w", 0)]),
                Ok(vec![("/fields/0/value", Some(json!("w"))), ("/fields/0/type", Some(json!("future"))), ("/fields/0/extra", Some(json!(1)))])),
            ("a listed field changes type when asked", ItemKind::Login, listed.clone(), edit(|e| e.custom = vec![custom("B", "1", 2)]),
                Ok(vec![("/fields/1/type", Some(json!("boolean")))])),
            ("a loose hidden field is set in place", ItemKind::Login, listed.clone(), edit(|e| e.custom = vec![custom("legacy", "M", 1)]),
                Ok(vec![("/legacy", Some(json!("M"))), ("/fields/2", None)])),
            ("a loose field made text moves into fields", ItemKind::Login, listed.clone(), edit(|e| e.custom = vec![custom("legacy", "M", 0)]),
                Ok(vec![("/legacy", Some(Value::Null)), ("/fields/2/name", Some(json!("legacy"))), ("/fields/2/type", Some(json!("text")))])),
            ("a linked field is not made", ItemKind::Login, json!({}), edit(|e| e.custom = vec![custom("l", "", 3)]), Err("err.unsupportedByServer")),
            ("a rename of a loose field moves it into fields", ItemKind::Login, listed.clone(), edit(|e| e.rename_custom = vec![CustomRename { from: "legacy".into(), to: "password".into() }]),
                Ok(vec![("/legacy", Some(Value::Null)), ("/password", None), ("/fields/2/name", Some(json!("password"))), ("/fields/2/value", Some(json!("L")))])),
            ("a rename of a listed field", ItemKind::Login, listed.clone(), edit(|e| e.rename_custom = vec![CustomRename { from: "B".into(), to: "c".into() }]),
                Ok(vec![("/fields/1/name", Some(json!("c")))])),
            ("a rename onto another field", ItemKind::Login, listed.clone(), edit(|e| e.rename_custom = vec![CustomRename { from: "b".into(), to: "odd".into() }]), Err("err.customFieldTaken")),
            ("a rename to nothing", ItemKind::Login, listed.clone(), edit(|e| e.rename_custom = vec![CustomRename { from: "b".into(), to: " ".into() }]), Err("err.draftFieldNameEmpty")),
            ("a rename of a missing field", ItemKind::Login, listed.clone(), edit(|e| e.rename_custom = vec![CustomRename { from: "zz".into(), to: "y".into() }]), Err("err.customFieldAbsent")),
            ("a removed listed field", ItemKind::Login, listed.clone(), edit(|e| e.remove_custom = vec![" B ".into()]),
                Ok(vec![("/fields/1", None), ("/fields/0/name", Some(json!("odd")))])),
            ("a removed loose field", ItemKind::Login, listed.clone(), edit(|e| e.remove_custom = vec!["legacy".into()]), Ok(vec![("/legacy", Some(Value::Null))])),
            ("order of fields", ItemKind::Login, listed.clone(), edit(|e| e.order_custom = vec!["b".into()]),
                Ok(vec![("/fields/0/name", Some(json!("b"))), ("/fields/1/name", Some(json!("odd")))])),
            ("a passkey goes by its credential id", ItemKind::Login, json!({"passkeys": [{"credentialId": "c1"}, {"credentialId": "c2"}]}), edit(|e| e.remove_passkeys = vec!["c1".into()]),
                Ok(vec![("/passkeys/0/credentialId", Some(json!("c2"))), ("/passkeys/1", None)])),
            ("a passkey that is gone", ItemKind::Login, json!({"passkeys": [{"credentialId": "c1"}]}), edit(|e| e.remove_passkeys = vec!["c9".into()]), Err("err.passkeyGone")),
            ("history cleared", ItemKind::Login, json!({"password_history": [{"password": "x"}]}), edit(|e| e.clear_password_history = true), Ok(vec![("/password_history", Some(json!([])))])),
            ("history that is empty", ItemKind::Login, json!({}), edit(|e| e.clear_password_history = true), Err("err.passwordHistoryEmpty")),
            ("an empty name", ItemKind::Login, json!({"name": "A"}), edit(|e| e.name = Some(" ".into())), Err("err.itemNeedsName")),
            ("passkeys from a merge", ItemKind::Login, json!({}), edit(|e| e.add_passkeys = vec![json!({})]), Err("err.unsupportedByServer")),
            ("a bad totp seed", ItemKind::Login, json!({}), edit(|e| e.totp = Some(secret("not a seed!"))), Err("err.totpSeedBadAlphabet")),
        ];
        for (label, kind, before, edit, want) in rows {
            let mut p = before;
            let r = apply(&mut p, kind, &edit);
            match want {
                Ok(checks) => {
                    r.unwrap_or_else(|e| panic!("{label}: {e}"));
                    for (ptr, v) in checks {
                        assert_eq!(p.pointer(ptr), v.as_ref(), "{label}: {ptr} in {p}");
                    }
                }
                Err(code) => assert!(r.err().unwrap().to_string().starts_with(code), "{label}"),
            }
        }
    }
}

mod recovery_phrase {
    use super::super::recovery;
    use super::*;
    use ed25519_dalek::{Signer as _, SigningKey};
    use keyward_kw::recovery::{build_recovery_material, derive_recovery_keys, words_from_entropy};
    use sha2::Digest as _;

    const NEW: &str = "a new long password";
    const ENTROPY: [u8; 32] = [0x11; 32];
    const NONCE: [u8; 32] = [0x77; 32];
    const UID: &str = "7b0b6f3e-3c1a-4c3b-9e0a-5d6f7a8b9c0d";

    #[derive(Clone, Copy, PartialEq)]
    enum Finish {
        Answers,
        SavesAndDies,
        SavesBehindAProxy,
        SavesAndGoesDark,
        Dies,
        Refuses,
    }

    struct Server {
        profile: Value,
        row: Value,
        old_hash: String,
        kdf: Value,
        salt: String,
        saved: Option<Value>,
        confirmed: u32,
        created: Vec<Value>,
        finish: Finish,
    }

    fn envelope(user: &str) -> (String, String) {
        let seed = SigningKey::from_bytes(&[0x24; 32]);
        let public = *crypto_box::SecretKey::from([0x42u8; 32]).public_key().as_bytes();
        let sig = seed.sign(&[b"keyward:pubkey:v1", user.as_bytes(), &public].concat());
        let whole = [&[1u8][..], &public, &sig.to_bytes()].concat();
        (b64(&whole), b64(seed.verifying_key().as_bytes()))
    }

    fn row(entropy: &[u8; 32], state: &str) -> Value {
        let m = build_recovery_material(entropy, &[0x42; 32], &[0x24; 32], UID).unwrap();
        let hash: String = derive_recovery_keys(entropy).auth_hash.iter().map(|b| format!("{b:02x}")).collect();
        json!({"id": "row-1", "state": state, "created_at": "", "confirmed_at": null, "auth_hash": hash, "blob": m.blob,
               "recovery_public_key": m.recovery_public_key, "recovery_public_key_sig": m.recovery_public_key_sig})
    }

    fn server(finish: Finish) -> (String, Arc<Mutex<Vec<String>>>, Arc<Mutex<Server>>) {
        let master = MasterKey::derive(PASSWORD, &SALT, &FLOOR).unwrap();
        let mut pair = vec![0x42u8; 32];
        pair.extend_from_slice(&[0x24; 32]);
        let protected = seal_blob(&pair, &master.unlock_key().0, UID.as_bytes()).unwrap();
        let (public_key, identity) = envelope(UID);
        let state = Arc::new(Mutex::new(Server {
            profile: json!({"user_id": UID, "email": EMAIL, "name": null, "public_key": public_key,
                "identity_public_key": identity, "protected_private_key": protected, "security_stamp": "s"}),
            row: row(&ENTROPY, "active"),
            old_hash: b64(&master.auth_hash()),
            kdf: json!({"type": "argon2id", "memory": 65_536, "iters": 3, "parallel": 1}),
            salt: b64(&SALT),
            saved: None,
            confirmed: 0,
            created: vec![],
            finish,
        }));
        let s = state.clone();
        let handler: Handler = Arc::new(move |method, path, body| {
            let mut s = s.lock().unwrap();
            let sent: Value = serde_json::from_str(body).unwrap_or_default();
            let error = |status: u16, code: &str| (status, json!({"error": {"code": code, "message": code}}).to_string());
            match (method, path) {
                ("POST", "/api/v1/prelogin") => (200, json!({"kdf_type": "argon2id", "kdf_memory": s.kdf["memory"],
                    "kdf_iters": s.kdf["iters"], "kdf_parallel": s.kdf["parallel"], "kdf_salt": s.salt}).to_string()),
                ("POST", "/api/v1/login") if s.saved.is_some() && s.finish == Finish::SavesAndGoesDark => (503, String::new()),
                ("POST", "/api/v1/login") => {
                    let good = s.saved.as_ref().map_or(json!(s.old_hash), |b| b["new_auth_hash"].clone());
                    if sent["auth_hash"] != good {
                        return error(401, "invalid_credentials");
                    }
                    (200, json!({"access_token": "a2", "token_type": "Bearer", "expires_in": 1, "refresh_token": "r2",
                        "protected_private_key": s.profile["protected_private_key"], "kdf": s.kdf}).to_string())
                }
                ("GET", "/api/v1/sync") => (200, json!({"profile": s.profile, "orgs": [], "vaults": [], "templates": [],
                    "folders": [], "items": [], "revoked_vaults": [], "revision": 1,
                    "deleted": {"items": [], "folders": [], "templates": [], "vaults": [], "orgs": []}}).to_string()),
                ("POST", "/api/v1/recovery/open") => {
                    if sent["recovery_auth"] != b64(&derive_recovery_keys(&ENTROPY).auth) {
                        return error(404, "recovery_unknown");
                    }
                    let mut out = s.row.clone();
                    for k in ["user_id", "email", "public_key", "identity_public_key"] {
                        out[k] = s.profile[k].clone();
                    }
                    out["nonce"] = json!(b64(&NONCE));
                    (200, out.to_string())
                }
                ("POST", "/api/v1/recovery/finish") => {
                    if s.finish == Finish::Refuses {
                        return error(409, "recovery_nonce_invalid");
                    }
                    if s.finish == Finish::Dies {
                        return (502, "bad gateway".into());
                    }
                    assert_eq!(sent["nonce"], b64(&NONCE));
                    assert!(signed(&sent), "the signature is over the server's nonce and the sent fields");
                    s.kdf = sent["kdf"].clone();
                    s.salt = sent["new_kdf_salt"].as_str().unwrap().into();
                    s.profile["protected_private_key"] = sent["new_protected_private_key"].clone();
                    s.saved = Some(sent);
                    match s.finish {
                        Finish::SavesAndDies | Finish::SavesAndGoesDark => (200, String::new()),
                        Finish::SavesBehindAProxy => (504, "gateway timeout".into()),
                        _ => (200, json!({"access_token": "a", "token_type": "Bearer", "expires_in": 1, "refresh_token": "r"}).to_string()),
                    }
                }
                ("GET", "/api/v1/account/recovery-key") => (200, json!([s.row]).to_string()),
                ("POST", "/api/v1/account/recovery-key/confirm") => {
                    assert_eq!(sent["id"], "row-1");
                    s.confirmed += 1;
                    (204, String::new())
                }
                ("POST", "/api/v1/account/recovery-key") => {
                    if s.row["state"] == "pending" && sent["replace_pending"] != s.row["id"] {
                        let mut e: Value = serde_json::from_str(&error(409, "recovery_pending_exists").1).unwrap();
                        e["pending"] = json!({"id": "row-1", "created_at": "then"});
                        return (409, e.to_string());
                    }
                    s.created.push(sent);
                    (200, json!({"id": "n", "state": "pending", "created_at": "", "confirmed_at": null}).to_string())
                }
                _ => error(404, "not_found"),
            }
        });
        let (url, seen) = serve(handler);
        (url, seen, state)
    }

    fn signed(b: &Value) -> bool {
        let text = |k: &str| b[k].as_str().unwrap().to_string();
        let raw = |k: &str| base64::engine::general_purpose::STANDARD.decode(text(k)).unwrap();
        let n = |k: &str| (b["kdf"][k].as_u64().unwrap() as u32).to_be_bytes().to_vec();
        let mut h = sha2::Sha256::new();
        for f in [raw("new_auth_hash"), text("new_kdf_salt").into_bytes(), b"argon2id".to_vec(), n("memory"), n("iters"),
                  n("parallel"), text("new_protected_private_key").into_bytes(), text("device_id").into_bytes()] {
            h.update((f.len() as u32).to_be_bytes());
            h.update(&f);
        }
        let message = [b"keyward:recovery:finish:v1", UID.as_bytes(), &NONCE, &h.finalize()[..]].concat();
        let sig = ed25519_dalek::Signature::from_slice(&raw("signature")).unwrap();
        SigningKey::from_bytes(&[0x24; 32]).verifying_key().verify_strict(&message, &sig).is_ok()
    }

    /// The outcome, and whether the old password was declared dead.
    async fn recover(url: &str, email: &str, known: Option<&super::super::KwSession>) -> (anyhow::Result<super::super::KwSession>, u32) {
        let mut dead = 0;
        let r = recovery::recover(&Api::new(url).unwrap(), email, known, &ENTROPY, NEW, &device(), || dead += 1).await;
        (r.map(|(_, kw)| kw), dead)
    }

    fn code<T>(r: anyhow::Result<T>) -> String {
        r.err().expect("refused").to_string().split(' ').next().unwrap().to_string()
    }

    #[tokio::test]
    async fn the_new_password_opens_the_same_key_even_when_the_answer_was_lost() {
        for finish in [Finish::Answers, Finish::SavesAndDies, Finish::SavesBehindAProxy] {
            let (url, _, state) = server(finish);
            let (kw, dead) = recover(&url, " ME@example.net", None).await;
            let mut kw = kw.unwrap();
            assert_eq!(dead, 1);
            kw.user_id = UID.into();
            assert_eq!(*unlock::unlock(NEW, &kw).unwrap(), [0x42; 32]);
            assert_eq!(unlock::unlock(PASSWORD, &kw).err().unwrap().to_string(), "err.badPassword");
            assert_eq!(state.lock().unwrap().kdf["parallel"], 4);
        }
    }

    #[tokio::test]
    async fn a_failure_before_saving_keeps_the_old_password_and_its_fingerprint() {
        let (url, seen, _) = server(Finish::Dies);
        let (r, dead) = recover(&url, EMAIL, None).await;
        assert_eq!((code(r).as_str(), dead), ("err.recoveryFailed", 0));
        assert!(seen.lock().unwrap().iter().any(|r| r.ends_with("/login")), "a lost answer is checked by signing in");

        let (url, seen, _) = server(Finish::Refuses);
        let (r, dead) = recover(&url, EMAIL, None).await;
        assert_eq!((code(r).as_str(), dead), ("err.recoveryExpired", 0));
        assert!(!seen.lock().unwrap().iter().any(|r| r.ends_with("/login")), "a refusal is not a lost answer");
    }

    #[tokio::test]
    async fn a_password_that_may_be_saved_is_not_called_unsaved() {
        let (url, _, state) = server(Finish::SavesAndGoesDark);
        let (r, dead) = recover(&url, EMAIL, None).await;
        assert!(state.lock().unwrap().saved.is_some());
        assert_eq!((code(r).as_str(), dead), ("err.recoveryUnsure", 0));
        state.lock().unwrap().finish = Finish::Answers;
        assert!(recover(&url, EMAIL, None).await.0.is_ok(), "the same phrase again");
    }

    #[tokio::test]
    async fn a_recovery_never_weakens_the_derivation_other_devices_remember() {
        let (url, _, state) = server(Finish::Answers);
        state.lock().unwrap().kdf["iters"] = json!(5);
        recover(&url, EMAIL, None).await.0.unwrap();
        assert_eq!(state.lock().unwrap().kdf, json!({"type": "argon2id", "memory": 65_536, "iters": 5, "parallel": 4}));
    }

    #[tokio::test]
    async fn a_phrase_of_another_account_changes_nothing() {
        let (url, _, state) = server(Finish::Answers);
        let (r, dead) = recover(&url, "other@example.net", None).await;
        assert_eq!((code(r).as_str(), dead), ("err.recoveryOtherAccount", 0));
        assert!(state.lock().unwrap().saved.is_none());
    }

    #[tokio::test]
    async fn a_damaged_copy_stops_and_an_altered_recovery_key_does_not() {
        let (url, _, state) = server(Finish::Answers);
        let blob = state.lock().unwrap().row["blob"].clone();
        state.lock().unwrap().row["blob"] = row(&[0x12; 32], "active")["blob"].clone();
        assert_eq!(code(recover(&url, EMAIL, None).await.0), "err.recoveryBlob");
        assert!(state.lock().unwrap().saved.is_none());

        let other = row(&[0x12; 32], "active")["recovery_public_key"].clone();
        {
            let mut s = state.lock().unwrap();
            s.row["blob"] = blob;
            s.row["recovery_public_key"] = other;
        }
        recover(&url, EMAIL, None).await.0.unwrap();
    }

    #[tokio::test]
    async fn only_the_pending_phrase_whose_copy_opens_is_confirmed() {
        let (url, _, state) = server(Finish::Answers);
        let api = Api::new(&url).unwrap();
        let db = session_for(&url, PASSWORD).await.unwrap();
        // Alone and active: confirmed before, and the answer was lost.
        recovery::confirm(&api, &db, &ENTROPY).await.unwrap();
        assert_eq!(state.lock().unwrap().confirmed, 0);
        state.lock().unwrap().row = row(&ENTROPY, "pending");
        assert_eq!(code(recovery::confirm(&api, &db, &[0x12; 32]).await), "err.recoveryMismatch");
        let good = state.lock().unwrap().row.clone();
        for field in ["blob", "recovery_public_key", "recovery_public_key_sig"] {
            state.lock().unwrap().row[field] = row(&[0x12; 32], "pending")[field].clone();
            assert_eq!(code(recovery::confirm(&api, &db, &ENTROPY).await), "err.recoveryBlob", "{field}");
            state.lock().unwrap().row = good.clone();
        }
        assert_eq!(state.lock().unwrap().confirmed, 0);
        recovery::confirm(&api, &db, &ENTROPY).await.unwrap();
        assert_eq!(state.lock().unwrap().confirmed, 1);
    }

    #[tokio::test]
    async fn a_pending_phrase_is_replaced_only_by_its_id_and_a_wrong_password_sends_nothing() {
        let (url, _, state) = server(Finish::Answers);
        let api = Api::new(&url).unwrap();
        let db = session_for(&url, PASSWORD).await.unwrap();
        state.lock().unwrap().row = row(&ENTROPY, "pending");
        let new = [0x13; 32];
        assert_eq!(code(recovery::create(&api, &db, &new, "wrong", None, Some("row-1")).await), "err.badPassword");
        assert_eq!(code(recovery::create(&api, &db, &new, PASSWORD, None, None).await), "err.recoveryPendingExists");
        assert!(state.lock().unwrap().created.is_empty());
        recovery::create(&api, &db, &new, PASSWORD, Some("123456"), Some("row-1")).await.unwrap();
        let s = state.lock().unwrap();
        assert_eq!(s.created[0]["auth_hash"], s.old_hash.as_str());
        assert_eq!(s.created[0]["second_factor_code"], "123456");
    }

    #[test]
    fn typing_mistakes_are_told_apart() {
        let words = words_from_entropy(&ENTROPY).join(" ");
        assert_eq!(*recovery::parse(&format!("  {} ", words.to_uppercase())).unwrap(), ENTROPY);
        assert_eq!(recovery::parse("a b").err().unwrap().to_string(), r#"err.recoveryWordCount {"n":"2"}"#);
        let bad = words.replacen(words.split(' ').next().unwrap(), "zzzz", 1);
        assert!(recovery::parse(&bad).err().unwrap().to_string().starts_with("err.recoveryUnknownWords"));
    }

    /// Against a real keyward-server started by hand, `KW_REAL_URL`: from
    /// registration to a new password, with an item written before it.
    #[tokio::test]
    #[ignore]
    async fn kw_real_server_recovery() {
        let url = std::env::var("KW_REAL_URL").unwrap();
        let api = Api::new(&url).unwrap();
        let uuid = keyward_kw::client::random_uuid;
        let (user, org, vault, email) = (uuid(), uuid(), uuid(), format!("{}@keyward.test", uuid()));
        let secret = rand::random::<[u8; 32]>();
        let seed = SigningKey::from_bytes(&rand::random());
        let public = crypto_box::SecretKey::from(secret).public_key();
        let sig = seed.sign(&[b"keyward:pubkey:v1", user.as_bytes(), public.as_bytes()].concat());
        let master = MasterKey::derive(PASSWORD, &SALT, &recovery_kdf()).unwrap();
        let wrapped = seal_blob(&[secret, seed.to_bytes()].concat(), &master.unlock_key().0, user.as_bytes()).unwrap();
        let (org_key, vault_key) = ([5u8; 32], [6u8; 32]);
        let made = reqwest::Client::new()
            .post(format!("{url}/api/v1/register"))
            .json(&json!({
                "email": email, "name": null, "auth_hash": b64(&master.auth_hash()), "kdf_salt": b64(&SALT),
                "kdf": {"type": "argon2id", "memory": 65_536, "iters": 3, "parallel": 4},
                "public_key": b64(&[&[1u8][..], public.as_bytes(), &sig.to_bytes()].concat()),
                "identity_public_key": b64(seed.verifying_key().as_bytes()), "protected_private_key": wrapped,
                "user_id": user, "org_id": org, "vault_id": vault,
                "org_name_enc": seal_blob(b"Personal", &org_key, &[]).unwrap(),
                "org_key_sealed": seal_to_public_key(&org_key, &public).unwrap(),
                "vault_name_enc": seal_blob(b"Default", &vault_key, &[]).unwrap(),
                "default_vault_key_sealed": seal_to_public_key(&vault_key, &public).unwrap(),
            }))
            .send()
            .await
            .unwrap();
        assert_eq!(made.status(), 201, "{}", made.text().await.unwrap());

        let enter = |password: &'static str| {
            let (api, email) = (&api, email.as_str());
            async move { login::log_in(api, email, password, &device(), None).await }
        };
        let (tokens, kw) = enter(PASSWORD).await.unwrap();
        let mut db = Session { access_token: Some(tokens.access_token), refresh_token: Some(tokens.refresh_token),
                               keyward: Some(kw), ..Session::default() };
        sync::run(&url, &mut db, |_| Ok(())).await.unwrap();
        let state = |db: &Session| db.keyward.as_ref().unwrap().sync.as_ref().unwrap().profile.recovery_key.clone().unwrap();
        assert_eq!(state(&db).state, "missing");

        let id = uuid();
        let data = seal_blob(br#"{"name":"Kept","password":"kept-pw"}"#, &vault_key, &item_aad(&vault, &id, "login")).unwrap();
        api.create_item(db.access_token.as_deref().unwrap(), &json!({"item_id": id, "vault_id": vault, "item_type": "login",
            "data_enc": data, "key_version": 1, "blind_idx": [], "meta": {}, "favorite": false})).await.unwrap();

        let (first, second) = (rand::random::<[u8; 32]>(), rand::random::<[u8; 32]>());
        recovery::create(&api, &db, &first, PASSWORD, None, None).await.unwrap();
        recovery::create(&api, &db, &first, PASSWORD, None, None).await.unwrap();
        assert_eq!(code(recovery::create(&api, &db, &second, PASSWORD, None, None).await), "err.recoveryPendingExists");
        sync::run(&url, &mut db, |_| Ok(())).await.unwrap();
        let pending = state(&db).pending_id.expect("the id of the pending phrase");
        recovery::create(&api, &db, &second, PASSWORD, None, Some(&pending)).await.unwrap();
        assert_eq!(code(recovery::confirm(&api, &db, &first).await), "err.recoveryMismatch");
        recovery::confirm(&api, &db, &second).await.unwrap();
        recovery::confirm(&api, &db, &second).await.unwrap();
        recovery::create(&api, &db, &first, PASSWORD, None, None).await.unwrap();
        assert_eq!(code(recovery::confirm(&api, &db, &second).await), "err.recoveryMismatch");
        recovery::create(&api, &db, &second, PASSWORD, None, None).await.unwrap();
        recovery::confirm(&api, &db, &first).await.unwrap();
        sync::run(&url, &mut db, |_| Ok(())).await.unwrap();
        let pending = state(&db).pending_id;
        assert_eq!(pending, None);
        recovery::create(&api, &db, &second, PASSWORD, None, None).await.unwrap();
        recovery::confirm(&api, &db, &second).await.unwrap();
        sync::run(&url, &mut db, |_| Ok(())).await.unwrap();
        assert_eq!(state(&db).state, "active");

        let go = |entropy: [u8; 32]| {
            let (api, email, known) = (&api, email.as_str(), db.keyward.clone());
            async move { recovery::recover(api, email, known.as_ref(), &entropy, NEW, &device(), || ()).await }
        };
        assert_eq!(code(go(first).await), "err.recoveryUnknown");
        let (tokens, kw) = go(second).await.unwrap();
        assert_eq!(code(enter(PASSWORD).await), "err.badPassword");
        db.access_token = Some(tokens.access_token);
        db.refresh_token = Some(tokens.refresh_token);
        db.keyward = Some(kw);
        sync::run(&url, &mut db, |_| Ok(())).await.unwrap();
        let kw = db.keyward.as_ref().unwrap();
        let key = unlock::unlock(NEW, kw).unwrap();
        assert_eq!(read::secret(kw, &key, &id, &SecretField::Password).unwrap().as_str(), "kept-pw");
        println!("live recovery: ok");
    }

    fn recovery_kdf() -> KdfParams {
        KdfParams { memory: 65_536, iters: 3, parallel: 4 }
    }
}
