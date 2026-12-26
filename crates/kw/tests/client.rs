//! Integration tests for keyward_kw::client::Api.
//!
//! All tests run against a loopback TCP stub that speaks HTTP/1.1.
//! No real server or network access is needed.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use keyward_kw::client::{Api, Device, Error};

// ── Minimal loopback stub ─────────────────────────────────────────────────────

type Handler = Arc<dyn Fn(&str, &str, &str, &str) -> (u16, &'static str) + Send + Sync>;

/// Bind a loopback TCP socket, spawn a task that serves one HTTP/1.1 exchange
/// per connection, and return the base URL.
async fn serve(handler: Handler) -> String {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else { break };
            let handler = handler.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = stream.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);

                // Parse request line.
                let mut lines = raw.lines();
                let req_line = lines.next().unwrap_or("");
                let mut parts = req_line.split_whitespace();
                let method = parts.next().unwrap_or("");
                let path_full = parts.next().unwrap_or("");
                // Separate path from query.
                let (path, query) = path_full.split_once('?').unwrap_or((path_full, ""));

                // Find body (after blank line).
                let body = raw.split("\r\n\r\n").nth(1).unwrap_or("");

                let (status, body_out) = handler(method, path, query, body);
                let response = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body_out}",
                    body_out.len()
                );
                let _ = stream.write_all(response.as_bytes()).await;
            });
        }
    });
    format!("http://127.0.0.1:{}", addr.port())
}

// ── Shared fixture responses ──────────────────────────────────────────────────

const PRELOGIN_OK: &str = r#"{"kdf_type":"argon2id","kdf_memory":64,"kdf_iters":3,"kdf_parallel":4,"kdf_salt":"c2FsdA=="}"#;

const LOGIN_OK: &str = r#"{
    "access_token": "tok.access",
    "token_type": "Bearer",
    "expires_in": 3600,
    "refresh_token": "tok.refresh",
    "protected_private_key": "2.enc|iv|mac",
    "kdf": {"type":"argon2id","memory":64,"iters":3,"parallel":4}
}"#;

const REFRESH_OK: &str = r#"{
    "access_token": "tok.access2",
    "token_type": "Bearer",
    "expires_in": 3600,
    "refresh_token": "tok.refresh2"
}"#;

const SYNC_FULL: &str = r#"{
    "profile": {
        "user_id": "u1",
        "email": "me@example.com",
        "name": null,
        "public_key": "pub",
        "identity_public_key": "idpub",
        "protected_private_key": "ppk",
        "security_stamp": "ss"
    },
    "orgs": [{"id":"org1","name_enc":"Org","role":"admin","wrapped_org_key":"wok","disabled_builtins":[],"revision_date":"2024-01-01","revision":1}],
    "vaults": [{"id":"v1","org_id":"org1","name_enc":"Vault","is_default":true,"role":"owner","wrapped_vault_key":"wvk","key_version":1,"needs_rotation":false,"revision_date":"2024-01-01","revision":2}],
    "templates": [{"id":"t1","org_id":"org1","key":"login","def_enc":"def","revision_date":"2024-01-01","revision":3}],
    "folders": [{"id":"f1","vault_id":"v1","name_enc":"Folder","revision_date":"2024-01-01","revision":4}],
    "items": [{"id":"i1","vault_id":"v1","folder_id":"f1","item_type":"login","data_enc":"data","key_version":1,"meta":{},"favorite":false,"archived_at":null,"deleted_at":null,"blind_idx":[],"revision_date":"2024-01-01","revision":5}],
    "deleted": {"items":["di1"],"folders":["df1"],"templates":[],"vaults":[],"orgs":[]},
    "revoked_vaults": ["rv1"],
    "revision": 99,
    "unknown_future_field": "ignored"
}"#;

fn err_body(code: &'static str, msg: &'static str) -> String {
    format!(r#"{{"error":{{"code":"{code}","message":"{msg}"}}}}"#)
}

// ── Tests ─────────────────────────────────────────────────────────────────────

/// login sends device_name and platform in the JSON body.
#[tokio::test]
async fn login_sends_device_name_and_platform() {
    let captured: Arc<Mutex<HashMap<String, String>>> = Default::default();
    let cap = captured.clone();
    let base = serve(Arc::new(move |method, path, _q, body| {
        if method == "POST" && path == "/api/v1/login" {
            let v: serde_json::Value = serde_json::from_str(body).unwrap_or_default();
            let mut m = cap.lock().unwrap();
            if let Some(s) = v.get("device_name").and_then(|x| x.as_str()) {
                m.insert("device_name".into(), s.to_owned());
            }
            if let Some(s) = v.get("platform").and_then(|x| x.as_str()) {
                m.insert("platform".into(), s.to_owned());
            }
            (200, LOGIN_OK)
        } else {
            (404, r#"{"error":{"code":"not_found","message":"not found"}}"#)
        }
    }))
    .await;

    let api = Api::new(&base).unwrap();
    let device = Device { id: "dev-id", name: "My Mac", platform: "macos" };
    api.login("user@example.com", "hash123", &device).await.unwrap();

    let m = captured.lock().unwrap();
    assert_eq!(m.get("device_name").map(String::as_str), Some("My Mac"));
    assert_eq!(m.get("platform").map(String::as_str), Some("macos"));
}

/// 401 with code=invalid_credentials is Error::BadCredentials.
#[tokio::test]
async fn login_401_invalid_credentials_is_bad_credentials() {
    let bad: &'static str = Box::leak(err_body("invalid_credentials", "invalid credentials").into_boxed_str());
    let base = serve(Arc::new(move |_, _, _, _| (401, bad))).await;
    let api = Api::new(&base).unwrap();
    let device = Device { id: "d", name: "n", platform: "macos" };
    let err = api.login("x@y.com", "h", &device).await.unwrap_err();
    assert!(matches!(err, Error::BadCredentials), "got: {err:?}");
}

/// 401 with code=unauthorized (expired token) is Error::Unauthorized.
#[tokio::test]
async fn sync_401_unauthorized_is_unauthorized() {
    let unauth: &'static str = Box::leak(err_body("unauthorized", "authentication required").into_boxed_str());
    let base = serve(Arc::new(move |_, _, _, _| (401, unauth))).await;
    let api = Api::new(&base).unwrap();
    let err = api.sync("expired.token", None).await.unwrap_err();
    assert!(matches!(err, Error::Unauthorized), "got: {err:?}");
}

/// 429 → Error::RateLimited.
#[tokio::test]
async fn login_429_is_rate_limited() {
    let rl: &'static str = Box::leak(err_body("rate_limited", "too many requests").into_boxed_str());
    let base = serve(Arc::new(move |_, _, _, _| (429, rl))).await;
    let api = Api::new(&base).unwrap();
    let device = Device { id: "d", name: "n", platform: "macos" };
    let err = api.login("x@y.com", "h", &device).await.unwrap_err();
    assert!(matches!(err, Error::RateLimited), "got: {err:?}");
}

/// sync parses a full answer including orgs, vaults, items, folders, deleted,
/// revoked_vaults; unknown fields are ignored.
#[tokio::test]
async fn sync_parses_full_answer() {
    let base = serve(Arc::new(|_, path, _, _| {
        if path == "/api/v1/sync" { (200, SYNC_FULL) } else { (404, "{}") }
    }))
    .await;
    let api = Api::new(&base).unwrap();
    let resp = api.sync("tok", None).await.unwrap();

    assert_eq!(resp.orgs.len(), 1);
    assert_eq!(resp.orgs[0].id, "org1");

    assert_eq!(resp.vaults.len(), 1);
    assert_eq!(resp.vaults[0].id, "v1");

    assert_eq!(resp.items.len(), 1);
    assert_eq!(resp.items[0].id, "i1");

    assert_eq!(resp.folders.len(), 1);
    assert_eq!(resp.folders[0].id, "f1");

    assert_eq!(resp.deleted.items, vec!["di1"]);
    assert_eq!(resp.deleted.folders, vec!["df1"]);

    assert_eq!(resp.revoked_vaults, vec!["rv1"]);
    assert_eq!(resp.revision, 99);
}

/// sync passes the `since` query parameter when provided.
#[tokio::test]
async fn sync_passes_since_query_param() {
    let captured: Arc<Mutex<Option<String>>> = Default::default();
    let cap = captured.clone();
    let base = serve(Arc::new(move |_, path, query, _| {
        if path == "/api/v1/sync" {
            *cap.lock().unwrap() = Some(query.to_owned());
            (200, SYNC_FULL)
        } else {
            (404, "{}")
        }
    }))
    .await;

    let api = Api::new(&base).unwrap();
    api.sync("tok", Some(1_700_000_000_000)).await.unwrap();

    let q = captured.lock().unwrap().clone().unwrap_or_default();
    assert!(q.contains("since=1700000000000"), "query was: {q:?}");
}

/// sync without since sends no since parameter.
#[tokio::test]
async fn sync_without_since_omits_query_param() {
    let captured: Arc<Mutex<Option<String>>> = Default::default();
    let cap = captured.clone();
    let base = serve(Arc::new(move |_, path, query, _| {
        if path == "/api/v1/sync" {
            *cap.lock().unwrap() = Some(query.to_owned());
            (200, SYNC_FULL)
        } else {
            (404, "{}")
        }
    }))
    .await;

    let api = Api::new(&base).unwrap();
    api.sync("tok", None).await.unwrap();

    let q = captured.lock().unwrap().clone().unwrap_or_default();
    assert!(!q.contains("since"), "unexpected query: {q:?}");
}

/// An unreachable server produces Error::Unreachable.
#[tokio::test]
async fn unreachable_server_is_unreachable_error() {
    // Port 1 is effectively always closed.
    let api = Api::new("http://127.0.0.1:1").unwrap();
    let err = api.prelogin("x@y.com").await.unwrap_err();
    assert!(matches!(err, Error::Unreachable(_)), "got: {err:?}");
}

/// platform() returns the right string for the current build OS.
#[test]
fn platform_returns_known_os_string() {
    let p = Api::platform();
    assert!(["macos", "windows", "linux"].contains(&p), "unexpected: {p}");
}

/// refresh sends the refresh token and a UUID device id, and returns the rotated pair.
#[tokio::test]
async fn refresh_sends_token_and_uuid_device_and_returns_rotated_pair() {
    let captured: Arc<Mutex<serde_json::Value>> = Default::default();
    let cap = captured.clone();
    let base = serve(Arc::new(move |_m, path, _q, body| {
        if path != "/api/v1/refresh" {
            return (404, "{}");
        }
        *cap.lock().unwrap() = serde_json::from_str(body).unwrap_or_default();
        (200, REFRESH_OK)
    }))
    .await;

    let r = Api::new(&base).unwrap().refresh("tok.refresh", "0b0b6f3e-3c1a-4c3b-9e0a-5d6f7a8b9c0d").await.unwrap();
    assert_eq!((r.access_token.as_str(), r.refresh_token.as_str()), ("tok.access2", "tok.refresh2"));
    let sent = captured.lock().unwrap().clone();
    assert_eq!(sent["refresh_token"], "tok.refresh");
    assert!(keyward_kw::client::is_uuid(sent["device_id"].as_str().unwrap()));
}

/// is_uuid takes 8-4-4-4-12 hex and nothing else.
#[test]
fn is_uuid_checks_the_format() {
    for (s, ok) in [
        ("0b0b6f3e-3c1a-4c3b-9e0a-5d6f7a8b9c0d", true),
        ("0B0B6F3E-3C1A-4C3B-9E0A-5D6F7A8B9C0D", true),
        ("", false),
        ("0b0b6f3e3c1a4c3b9e0a5d6f7a8b9c0d", false),
        ("0b0b6f3e-3c1a-4c3b-9e0a-5d6f7a8b9c0", false),
        ("0b0b6f3e-3c1a-4c3b-9e0a-5d6f7a8b9c0g", false),
    ] {
        assert_eq!(keyward_kw::client::is_uuid(s), ok, "{s:?}");
    }
}

/// prelogin posts the email and reads the KDF parameters and salt.
#[tokio::test]
async fn prelogin_reads_kdf_parameters_and_salt() {
    let base = serve(Arc::new(|method, path, _q, body| {
        let sent: serde_json::Value = serde_json::from_str(body).unwrap_or_default();
        if method == "POST" && path == "/api/v1/prelogin" && sent["email"] == "me@example.com" {
            (200, PRELOGIN_OK)
        } else {
            (404, "{}")
        }
    }))
    .await;
    let p = Api::new(&base).unwrap().prelogin("me@example.com").await.unwrap();
    assert_eq!((p.kdf_type.as_str(), p.kdf_memory, p.kdf_iters, p.kdf_parallel, p.kdf_salt.as_str()), ("argon2id", 64, 3, 4, "c2FsdA=="));
}

#[test]
fn only_https_or_this_computer() {
    use keyward_kw::client::is_secure;
    for ok in ["https://keys.example.com", "http://127.0.0.1:3000", "http://localhost:3000", "http://[::1]:3000"] {
        assert!(is_secure(ok), "{ok}");
    }
    for bad in ["http://keys.example.com", "http://127.0.0.1.evil.com", "http://localhost@evil.com", "httpfoo", ""] {
        assert!(!is_secure(bad), "{bad}");
        assert!(Api::new(bad).is_err(), "{bad}");
    }
}

#[test]
fn tokens_stay_out_of_debug() {
    let r: keyward_kw::model::RefreshResp = serde_json::from_str(
        r#"{"access_token":"acc-secret","token_type":"Bearer","expires_in":1,"refresh_token":"ref-secret"}"#,
    )
    .unwrap();
    assert!(!format!("{r:?}").contains("secret"));
}

#[tokio::test]
async fn a_redirect_does_not_carry_the_password_proof_away() {
    use std::io::{Read, Write};
    let other = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    other.set_nonblocking(true).unwrap();
    let target = other.local_addr().unwrap();
    let first = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", first.local_addr().unwrap());
    std::thread::spawn(move || {
        let (mut s, _) = first.accept().unwrap();
        let _ = s.read(&mut [0; 4096]);
        let _ = write!(s, "HTTP/1.1 307 X\r\nLocation: http://{target}/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
    });
    let device = Device { id: "0b0b6f3e-3c1a-4c3b-9e0a-5d6f7a8b9c0d", name: "t", platform: "linux" };
    assert!(Api::new(&base).unwrap().login("me@example.com", "proof", &device).await.is_err());
    assert!(other.accept().is_err(), "the redirect was followed");
}

// ── Writes ────────────────────────────────────────────────────────────────────

const ITEM: &str = r#"{"id":"i1","vault_id":"v1","folder_id":null,"item_type":"login","data_enc":"d","key_version":1,"meta":{},"favorite":false,"archived_at":null,"deleted_at":null,"blind_idx":[],"revision_date":"2024-01-02","revision":6}"#;
const FOLDER: &str = r#"{"id":"f9","vault_id":"v1","name_enc":"n","revision_date":"2024-01-02","revision":6}"#;

/// Every write call goes to the method and path the server routes, with its body as given.
#[tokio::test]
async fn writes_hit_the_right_method_and_path_with_their_body() {
    let seen: Arc<Mutex<Vec<String>>> = Default::default();
    let log = seen.clone();
    let base = serve(Arc::new(move |method, path, _, body| {
        log.lock().unwrap().push(format!("{method} {path} {body}"));
        match (method, path) {
            ("POST", "/api/v1/items") => (201, ITEM),
            ("PUT", "/api/v1/items/i1") => (200, ITEM),
            ("POST", "/api/v1/folders") => (201, FOLDER),
            ("PUT", "/api/v1/folders/f9") => (200, FOLDER),
            ("DELETE", "/api/v1/items/i1/hard" | "/api/v1/folders/f9") => (204, ""),
            ("DELETE", "/api/v1/items/i1") | ("POST", "/api/v1/items/i1/restore") => (200, ""),
            _ => (404, "{}"),
        }
    }))
    .await;
    let api = Api::new(&base).unwrap();
    let body = serde_json::json!({"item_id": "i1", "revision_date": "2024-01-01"});

    assert_eq!(api.create_item("t", &body).await.unwrap().revision_date, "2024-01-02");
    api.update_item("t", "i1", &body).await.unwrap();
    api.trash_item("t", "i1").await.unwrap();
    api.restore_item("t", "i1").await.unwrap();
    api.delete_item_forever("t", "i1").await.unwrap();
    assert_eq!(api.create_folder("t", "v1", "n").await.unwrap().id, "f9");
    api.rename_folder("t", "f9", "n2", "2024-01-01").await.unwrap();
    api.delete_folder("t", "f9").await.unwrap();

    let b = body.to_string();
    assert_eq!(
        *seen.lock().unwrap(),
        [
            format!("POST /api/v1/items {b}"),
            format!("PUT /api/v1/items/i1 {b}"),
            "DELETE /api/v1/items/i1 ".to_string(),
            "POST /api/v1/items/i1/restore ".to_string(),
            "DELETE /api/v1/items/i1/hard ".to_string(),
            r#"POST /api/v1/folders {"name_enc":"n","vault_id":"v1"}"#.to_string(),
            r#"PUT /api/v1/folders/f9 {"name_enc":"n2","revision_date":"2024-01-01"}"#.to_string(),
            "DELETE /api/v1/folders/f9 ".to_string(),
        ]
    );
}

/// What the server refuses with comes back as the error of its kind.
#[tokio::test]
async fn write_errors_are_classified() {
    for (status, reply, want) in [
        (409, r#"{"error":{"code":"conflict","message":"stale"}}"#, "conflict: stale"),
        (401, r#"{"error":{"code":"unauthorized","message":"x"}}"#, "unauthorized"),
        (403, r#"{"error":{"code":"forbidden","message":"read only"}}"#, "server error 403: read only"),
    ] {
        let base = serve(Arc::new(move |_, _, _, _| (status, reply))).await;
        let api = Api::new(&base).unwrap();
        let body = serde_json::json!({});
        assert_eq!(api.update_item("t", "i1", &body).await.unwrap_err().to_string(), want);
        assert_eq!(api.trash_item("t", "i1").await.unwrap_err().to_string(), want);
        assert_eq!(api.delete_folder("t", "f9").await.unwrap_err().to_string(), want);
    }
}
