//! DTOs for the keyward-server wire format (§5).
//! All blobs are kept as base64 strings exactly as the server sends them.
//! Unknown fields are ignored; every type derives Serialize so the sync
//! answer can be cached on disk.

use serde::{Deserialize, Serialize};

// ── §5.2 Auth ─────────────────────────────────────────────────────────────────

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PreloginResp {
    pub kdf_type: String,
    pub kdf_memory: u32,
    pub kdf_iters: u32,
    pub kdf_parallel: u32,
    pub kdf_salt: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KdfDto {
    #[serde(rename = "type")]
    pub kdf_type: String,
    pub memory: u32,
    pub iters: u32,
    pub parallel: u32,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct LoginResp {
    pub access_token: String,
    pub token_type: String,
    pub expires_in: i64,
    pub refresh_token: String,
    pub protected_private_key: String,
    pub kdf: KdfDto,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct RefreshResp {
    pub access_token: String,
    pub token_type: String,
    pub expires_in: i64,
    pub refresh_token: String,
}

// Written by hand: the tokens must not reach a log through `{:?}`.
impl std::fmt::Debug for LoginResp {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LoginResp").field("expires_in", &self.expires_in).finish_non_exhaustive()
    }
}

impl std::fmt::Debug for RefreshResp {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RefreshResp").field("expires_in", &self.expires_in).finish_non_exhaustive()
    }
}

// ── §5.4 Sync ─────────────────────────────────────────────────────────────────

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncProfileDto {
    pub user_id: String,
    pub email: String,
    pub name: Option<String>,
    pub public_key: String,
    pub identity_public_key: String,
    pub protected_private_key: String,
    pub security_stamp: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OrgSyncDto {
    pub id: String,
    pub name_enc: String,
    pub role: String,
    pub wrapped_org_key: String,
    pub disabled_builtins: serde_json::Value,
    pub revision_date: String,
    pub revision: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VaultSyncDto {
    pub id: String,
    pub org_id: String,
    pub name_enc: String,
    pub is_default: bool,
    pub role: String,
    pub wrapped_vault_key: String,
    pub key_version: i32,
    pub needs_rotation: bool,
    /// The old key under the new one while a key change is unfinished. Absent from older servers.
    #[serde(default)]
    pub previous_key_enc: Option<String>,
    pub revision_date: String,
    pub revision: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FolderDto {
    pub id: String,
    pub vault_id: String,
    pub name_enc: String,
    pub revision_date: String,
    pub revision: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TemplateDto {
    pub id: String,
    pub org_id: String,
    pub key: String,
    pub def_enc: String,
    pub revision_date: String,
    pub revision: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ItemDto {
    pub id: String,
    pub vault_id: String,
    pub folder_id: Option<String>,
    pub item_type: String,
    pub data_enc: String,
    pub key_version: i32,
    pub meta: serde_json::Value,
    pub favorite: bool,
    pub archived_at: Option<String>,
    pub deleted_at: Option<String>,
    pub blind_idx: serde_json::Value,
    pub revision_date: String,
    pub revision: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeletedDto {
    pub items: Vec<String>,
    pub folders: Vec<String>,
    pub templates: Vec<String>,
    pub vaults: Vec<String>,
    pub orgs: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncResp {
    pub profile: SyncProfileDto,
    pub orgs: Vec<OrgSyncDto>,
    pub vaults: Vec<VaultSyncDto>,
    pub templates: Vec<TemplateDto>,
    pub folders: Vec<FolderDto>,
    pub items: Vec<ItemDto>,
    pub deleted: DeletedDto,
    pub revoked_vaults: Vec<String>,
    pub revision: i64,
}
