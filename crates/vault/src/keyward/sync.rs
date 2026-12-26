//! Syncing a keyward-server account: always a full read. The server's `?since=`
//! leaves out the older items of a vault granted meanwhile, and a personal
//! vault is small enough to read whole.

use keyward_kw::client::{Api, Error};

use crate::session::Session;

pub(super) fn failed(e: Error) -> anyhow::Error {
    match e {
        Error::Unauthorized => keyward_core::fault!("err.sessionEnded"),
        Error::Insecure => keyward_core::fault!("err.serverNeedsHttps"),
        e => keyward_core::fault!("err.syncFailed", "reason" => e),
    }
}

/// Trades the refresh token for a new pair and saves it before anything else is
/// asked: the server takes the old one back as theft and ends the session.
pub(super) async fn refresh(
    api: &Api,
    db: &mut Session,
    persist: &mut impl FnMut(&Session) -> anyhow::Result<()>,
) -> anyhow::Result<String> {
    let old = db.refresh_token.clone().ok_or_else(|| keyward_core::fault!("err.noTokens"))?;
    let device = db.keyward.as_ref().map(|k| k.device_id.clone()).unwrap_or_default();
    match api.refresh(&old, &device).await {
        Ok(new) => {
            db.access_token = Some(new.access_token.clone());
            db.refresh_token = Some(new.refresh_token.clone());
            persist(db)?;
            Ok(new.access_token.clone())
        }
        Err(Error::BadCredentials | Error::Unauthorized) => {
            db.access_token = None;
            db.refresh_token = None;
            persist(db)?;
            Err(keyward_core::fault!("err.sessionEnded"))
        }
        Err(e) => Err(failed(e)),
    }
}

pub(crate) async fn run(
    server: &str,
    db: &mut Session,
    mut persist: impl FnMut(&Session) -> anyhow::Result<()>,
) -> anyhow::Result<usize> {
    let mut token = db.access_token.clone().ok_or_else(|| keyward_core::fault!("err.noTokens"))?;
    let api = Api::new(server).map_err(failed)?;
    let answer = match api.sync(&token, None).await {
        Err(Error::Unauthorized) => {
            token = refresh(&api, db, &mut persist).await?;
            api.sync(&token, None).await
        }
        answer => answer,
    }
    .map_err(failed)?;
    let kw = db.keyward.as_mut().ok_or_else(|| keyward_core::fault!("err.noTokens"))?;
    if !kw.user_id.is_empty() && kw.user_id != answer.profile.user_id {
        return Err(keyward_core::fault!("err.syncFailed", "reason" => "the server answered for another account"));
    }
    // Whether an organisation is personal never changes: only new ones are asked about.
    let known: Vec<&str> = kw.sync.iter().flat_map(|s| &s.orgs).map(|o| o.id.as_str()).collect();
    let mut personal = Vec::new();
    for org in &answer.orgs {
        let is_personal = if known.contains(&org.id.as_str()) {
            kw.personal_orgs.contains(&org.id)
        } else {
            api.org_is_personal(&token, &org.id).await.map_err(failed)?
        };
        if is_personal {
            personal.push(org.id.clone());
        }
    }
    let count = answer.items.len();
    kw.user_id = answer.profile.user_id.clone();
    // `protected_private_key` stays the one the login brought: it opens with the
    // KDF parameters stored beside it, and after a password change elsewhere the
    // new one would refuse the right password.
    kw.personal_orgs = personal;
    kw.sync = Some(answer);
    persist(db)?;
    Ok(count)
}
