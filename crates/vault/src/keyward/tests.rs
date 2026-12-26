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
    assert_eq!(*unlock::unlock(PASSWORD, db.keyward.as_ref().unwrap()).unwrap(), w.secret);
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
