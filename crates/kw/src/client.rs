//! HTTP client for keyward-server (/api/v1).
//!
//! Tokens and hashes are never logged.

use std::time::Duration;

use serde_json::Value;
use thiserror::Error;

use crate::model::{
    CreateRecoveryKeyReq, CreateRecoveryKeyResp, FolderDto, ItemDto, LoginResp, PreloginResp,
    RecoveryFinishReq, RecoveryFinishResp, RecoveryKeyDto, RecoveryOpenResp, RefreshResp, SyncResp,
};

const TIMEOUT: Duration = Duration::from_secs(30);

// ── Error ─────────────────────────────────────────────────────────────────────

#[derive(Debug, Error)]
pub enum Error {
    /// Wrong email or password (server: `invalid_credentials`).
    #[error("bad credentials")]
    BadCredentials,
    /// Valid request but the token is missing or expired (`unauthorized`).
    #[error("unauthorized")]
    Unauthorized,
    /// Too many requests (429).
    #[error("rate limited")]
    RateLimited,
    /// Server refused because KDF parameters are too weak.
    #[error("KDF parameters too weak")]
    WeakKdf,
    /// Conflict (409): stale item or other resource conflict.
    #[error("conflict: {0}")]
    Conflict(String),
    /// Network-level failure: server unreachable, TLS error, timeout.
    #[error("server unreachable: {0}")]
    Unreachable(String),
    /// The address is not https: the password proof and tokens would travel in
    /// the clear.
    #[error("the server address is not https")]
    Insecure,
    /// Any other non-success response.
    #[error("server error {status}: {message}")]
    Other { status: u16, message: String },
    /// No recovery key with this recovery_auth (server: `recovery_unknown`).
    #[error("recovery phrase not recognised")]
    RecoveryUnknown,
    /// The recovery row was deleted while the user was working (server: `recovery_key_gone`).
    #[error("recovery key no longer exists")]
    RecoveryKeyGone,
    /// The one-time nonce was spent or expired (server: `recovery_nonce_invalid`).
    #[error("recovery nonce invalid or expired")]
    RecoveryNonceInvalid,
    /// The typed phrase is not the one being confirmed (server: `recovery_mismatch`).
    #[error("not the phrase being confirmed")]
    RecoveryMismatch,
    #[error("second factor required")]
    SecondFactorRequired,
    #[error("second factor invalid")]
    SecondFactorInvalid,
    /// The finish signature did not verify (server: `recovery_signature_invalid`).
    #[error("recovery signature rejected by server")]
    RecoverySigInvalid,
    /// A pending key already exists; the caller must offer to cancel or finish it.
    #[error("a pending recovery key already exists: {id}")]
    RecoveryPendingExists { id: String, created_at: String },
}

// ── Device ────────────────────────────────────────────────────────────────────

/// This device as the server records it.
pub struct Device<'a> {
    /// Stable UUID string identifying this installation.
    pub id: &'a str,
    /// Human-readable name shown in the account's device list.
    pub name: &'a str,
    /// OS platform string: `"macos"`, `"windows"`, or `"linux"`.
    pub platform: &'a str,
}

// ── Api ───────────────────────────────────────────────────────────────────────

/// Stateless HTTP client for one keyward-server base URL.
pub struct Api {
    http: reqwest::Client,
    base: String,
}

impl Api {
    /// Build a client targeting `base_url` (e.g. `"https://keys.example.com"`).
    pub fn new(base_url: &str) -> Result<Self, Error> {
        if !is_secure(base_url) {
            return Err(Error::Insecure);
        }
        // No redirects: a 307 would carry the password proof to another host.
        let http = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .timeout(TIMEOUT)
            .user_agent(concat!("keyward/", env!("CARGO_PKG_VERSION")))
            .build()
            .map_err(|e| Error::Unreachable(e.to_string()))?;
        Ok(Self {
            http,
            base: base_url.trim_end_matches('/').to_owned(),
        })
    }

    fn url(&self, path: &str) -> String {
        format!("{}/api/v1{}", self.base, path)
    }

    /// Fetch the KDF parameters for `email` without sending credentials.
    pub async fn prelogin(&self, email: &str) -> Result<PreloginResp, Error> {
        let res = self
            .http
            .post(self.url("/prelogin"))
            .json(&serde_json::json!({ "email": email }))
            .send()
            .await
            .map_err(|e| Error::Unreachable(e.to_string()))?;
        parse(res).await
    }

    /// Exchange credentials for tokens.
    ///
    /// `auth_hash_b64` is the base64-encoded password hash the caller derived.
    pub async fn login(
        &self,
        email: &str,
        auth_hash_b64: &str,
        device: &Device<'_>,
    ) -> Result<LoginResp, Error> {
        let body = serde_json::json!({
            "email": email,
            "auth_hash": auth_hash_b64,
            "device_id": device.id,
            "device_name": device.name,
            "platform": device.platform,
        });
        let res = self
            .http
            .post(self.url("/login"))
            .json(&body)
            .send()
            .await
            .map_err(|e| Error::Unreachable(e.to_string()))?;
        parse(res).await
    }

    /// Rotate tokens using a refresh token.
    pub async fn refresh(&self, refresh_token: &str, device_id: &str) -> Result<RefreshResp, Error> {
        let body = serde_json::json!({
            "refresh_token": refresh_token,
            "device_id": device_id,
        });
        let res = self
            .http
            .post(self.url("/refresh"))
            .json(&body)
            .send()
            .await
            .map_err(|e| Error::Unreachable(e.to_string()))?;
        parse(res).await
    }

    /// Invalidate the current session on the server.
    pub async fn logout(&self, access_token: &str) -> Result<(), Error> {
        let res = self
            .http
            .post(self.url("/logout"))
            .bearer_auth(access_token)
            .send()
            .await
            .map_err(|e| Error::Unreachable(e.to_string()))?;
        let status = res.status().as_u16();
        if status == 204 || status == 200 {
            return Ok(());
        }
        let body = res.text().await.unwrap_or_default();
        Err(classify(status, &body))
    }

    /// Download all data changed since `since` (Unix ms). `None` = full sync.
    pub async fn sync(
        &self,
        access_token: &str,
        since: Option<i64>,
    ) -> Result<SyncResp, Error> {
        let mut req = self.http.get(self.url("/sync")).bearer_auth(access_token);
        if let Some(ts) = since {
            req = req.query(&[("since", ts)]);
        }
        let res = req.send().await.map_err(|e| Error::Unreachable(e.to_string()))?;
        parse(res).await
    }

    /// Whether the organisation is the account's personal one (a sync does
    /// not say).
    pub async fn org_is_personal(&self, access_token: &str, org_id: &str) -> Result<bool, Error> {
        let res = self
            .http
            .get(self.url(&format!("/orgs/{org_id}")))
            .bearer_auth(access_token)
            .send()
            .await
            .map_err(|e| Error::Unreachable(e.to_string()))?;
        let org: Value = parse(res).await?;
        org.get("is_personal")
            .and_then(Value::as_bool)
            .ok_or_else(|| Error::Other { status: 200, message: "the organisation has no is_personal".into() })
    }

    /// One authenticated call. A body goes as JSON.
    async fn authed(
        &self,
        method: reqwest::Method,
        path: &str,
        access_token: &str,
        body: Option<&Value>,
    ) -> Result<reqwest::Response, Error> {
        let mut req = self.http.request(method, self.url(path)).bearer_auth(access_token);
        if let Some(body) = body {
            req = req.json(body);
        }
        req.send().await.map_err(|e| Error::Unreachable(e.to_string()))
    }

    /// A call whose answer is a status and nothing else (200, 204).
    async fn authed_empty(
        &self,
        method: reqwest::Method,
        path: &str,
        access_token: &str,
    ) -> Result<(), Error> {
        let res = self.authed(method, path, access_token, None).await?;
        let status = res.status().as_u16();
        if (200..300).contains(&status) {
            return Ok(());
        }
        Err(classify(status, &res.text().await.unwrap_or_default()))
    }

    /// Creates an item; `body` is what the server's `POST /items` takes.
    pub async fn create_item(&self, access_token: &str, body: &Value) -> Result<ItemDto, Error> {
        parse(self.authed(reqwest::Method::POST, "/items", access_token, Some(body)).await?).await
    }

    /// Replaces an item; `body` carries the `revision_date` it was based on,
    /// and a stale one is a [`Error::Conflict`].
    pub async fn update_item(&self, access_token: &str, id: &str, body: &Value) -> Result<ItemDto, Error> {
        parse(self.authed(reqwest::Method::PUT, &format!("/items/{id}"), access_token, Some(body)).await?).await
    }

    pub async fn trash_item(&self, access_token: &str, id: &str) -> Result<(), Error> {
        self.authed_empty(reqwest::Method::DELETE, &format!("/items/{id}"), access_token).await
    }

    pub async fn restore_item(&self, access_token: &str, id: &str) -> Result<(), Error> {
        self.authed_empty(reqwest::Method::POST, &format!("/items/{id}/restore"), access_token).await
    }

    pub async fn delete_item_forever(&self, access_token: &str, id: &str) -> Result<(), Error> {
        self.authed_empty(reqwest::Method::DELETE, &format!("/items/{id}/hard"), access_token).await
    }

    pub async fn create_folder(&self, access_token: &str, vault_id: &str, name_enc: &str) -> Result<FolderDto, Error> {
        let body = serde_json::json!({ "vault_id": vault_id, "name_enc": name_enc });
        parse(self.authed(reqwest::Method::POST, "/folders", access_token, Some(&body)).await?).await
    }

    pub async fn rename_folder(
        &self,
        access_token: &str,
        id: &str,
        name_enc: &str,
        revision_date: &str,
    ) -> Result<FolderDto, Error> {
        let body = serde_json::json!({ "name_enc": name_enc, "revision_date": revision_date });
        parse(self.authed(reqwest::Method::PUT, &format!("/folders/{id}"), access_token, Some(&body)).await?).await
    }

    pub async fn delete_folder(&self, access_token: &str, id: &str) -> Result<(), Error> {
        self.authed_empty(reqwest::Method::DELETE, &format!("/folders/{id}"), access_token).await
    }

    // ── Recovery ───────────────────────────────────────────────────────────────────

    /// POST /account/recovery-key (session required).
    pub async fn create_recovery_key(
        &self,
        access_token: &str,
        req: &CreateRecoveryKeyReq,
    ) -> Result<CreateRecoveryKeyResp, Error> {
        let body = serde_json::to_value(req).map_err(|e| Error::Other { status: 0, message: e.to_string() })?;
        parse(self.authed(reqwest::Method::POST, "/account/recovery-key", access_token, Some(&body)).await?).await
    }

    /// GET /account/recovery-key (session required).
    pub async fn list_recovery_keys(&self, access_token: &str) -> Result<Vec<RecoveryKeyDto>, Error> {
        parse(self.authed(reqwest::Method::GET, "/account/recovery-key", access_token, None).await?).await
    }

    /// POST /account/recovery-key/confirm (session required).
    pub async fn confirm_recovery_key(
        &self,
        access_token: &str,
        id: &str,
        recovery_auth: &str,
    ) -> Result<(), Error> {
        let body = serde_json::json!({ "id": id, "recovery_auth": recovery_auth });
        self.authed_empty_body(reqwest::Method::POST, "/account/recovery-key/confirm", access_token, &body).await
    }

    /// POST /recovery/open — no session required, finds the account by recovery_auth.
    pub async fn recovery_open(&self, recovery_auth_b64: &str) -> Result<RecoveryOpenResp, Error> {
        let body = serde_json::json!({ "recovery_auth": recovery_auth_b64 });
        let res = self
            .http
            .post(self.url("/recovery/open"))
            .json(&body)
            .send()
            .await
            .map_err(|e| Error::Unreachable(e.to_string()))?;
        parse(res).await
    }

    /// POST /recovery/finish — no session required.
    pub async fn recovery_finish(&self, req: &RecoveryFinishReq) -> Result<RecoveryFinishResp, Error> {
        let body = serde_json::to_value(req).map_err(|e| Error::Other { status: 0, message: e.to_string() })?;
        let res = self
            .http
            .post(self.url("/recovery/finish"))
            .json(&body)
            .send()
            .await
            .map_err(|e| Error::Unreachable(e.to_string()))?;
        parse(res).await
    }

    async fn authed_empty_body(
        &self,
        method: reqwest::Method,
        path: &str,
        access_token: &str,
        body: &serde_json::Value,
    ) -> Result<(), Error> {
        let res = self.authed(method, path, access_token, Some(body)).await?;
        let status = res.status().as_u16();
        if (200..300).contains(&status) {
            return Ok(());
        }
        Err(classify(status, &res.text().await.unwrap_or_default()))
    }

    /// The platform string for the current build target.
    pub fn platform() -> &'static str {
        #[cfg(target_os = "macos")]
        return "macos";
        #[cfg(target_os = "windows")]
        return "windows";
        #[cfg(not(any(target_os = "macos", target_os = "windows")))]
        return "linux";
    }
}

/// Whether the address keeps the traffic from being read on the way: https, or
/// this computer itself.
pub fn is_secure(base_url: &str) -> bool {
    let Ok(url) = reqwest::Url::parse(base_url) else { return false };
    match url.scheme() {
        "https" => url.host_str().is_some(),
        "http" => matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]")),
        _ => false,
    }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

async fn parse<T: serde::de::DeserializeOwned>(res: reqwest::Response) -> Result<T, Error> {
    let status = res.status().as_u16();
    let body = res.text().await.unwrap_or_default();
    if (200..300).contains(&status) {
        return serde_json::from_str(&body)
            .map_err(|e| Error::Other { status, message: format!("parse error: {e}") });
    }
    Err(classify(status, &body))
}

fn classify(status: u16, body: &str) -> Error {
    let code = error_code(body);
    match (status, code.as_deref()) {
        (401, Some("invalid_credentials")) => Error::BadCredentials,
        (401, Some("recovery_signature_invalid")) => Error::RecoverySigInvalid,
        (401, Some("second_factor_required")) => Error::SecondFactorRequired,
        (401, Some("second_factor_invalid")) => Error::SecondFactorInvalid,
        (401, _) => Error::Unauthorized,
        (_, Some("recovery_mismatch")) => Error::RecoveryMismatch,
        (404, Some("recovery_unknown")) => Error::RecoveryUnknown,
        (404, Some("recovery_key_gone")) => Error::RecoveryKeyGone,
        (409, Some("recovery_nonce_invalid")) => Error::RecoveryNonceInvalid,
        (409, Some("recovery_pending_exists")) => {
            let v: serde_json::Value = serde_json::from_str(body).unwrap_or_default();
            let id = v.pointer("/pending/id").and_then(|v| v.as_str()).unwrap_or("").to_owned();
            let created_at = v.pointer("/pending/created_at").and_then(|v| v.as_str()).unwrap_or("").to_owned();
            Error::RecoveryPendingExists { id, created_at }
        }
        (429, _) => Error::RateLimited,
        (422, Some("kdf_too_weak")) => Error::WeakKdf,
        (409, _) => Error::Conflict(error_message(body).unwrap_or_else(|| "conflict".into())),
        _ => Error::Other { status, message: error_message(body).unwrap_or_else(|| body.to_owned()) },
    }
}

fn error_code(body: &str) -> Option<String> {
    let v: Value = serde_json::from_str(body).ok()?;
    v.get("error")?.get("code")?.as_str().map(str::to_owned)
}

fn error_message(body: &str) -> Option<String> {
    let v: Value = serde_json::from_str(body).ok()?;
    v.get("error")?.get("message")?.as_str().map(str::to_owned)
}

/// The server wants `8-4-4-4-12` hex digits for a device id.
pub fn is_uuid(s: &str) -> bool {
    let groups: Vec<&str> = s.split('-').collect();
    groups.len() == 5
        && groups.iter().zip([8, 4, 4, 4, 12]).all(|(g, n)| g.len() == n && g.bytes().all(|b| b.is_ascii_hexdigit()))
}

/// Generate a random UUID v4 string without pulling in the `uuid` crate.
pub fn random_uuid() -> String {
    use rand::RngCore as _;
    let mut b = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut b);
    // Set version 4 and variant bits.
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    format!(
        "{:08x}-{:04x}-{:04x}-{:04x}-{:012x}",
        u32::from_be_bytes([b[0], b[1], b[2], b[3]]),
        u16::from_be_bytes([b[4], b[5]]),
        u16::from_be_bytes([b[6], b[7]]),
        u16::from_be_bytes([b[8], b[9]]),
        u64::from_be_bytes([0, 0, b[10], b[11], b[12], b[13], b[14], b[15]]),
    )
}
