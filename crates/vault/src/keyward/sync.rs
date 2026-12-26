//! Syncing a keyward-server account: a full read. Token refresh and
//! incremental sync are a later slice; an expired token ends the session.

use keyward_kw::client::{Api, Error};

use crate::session::Session;

fn failed(e: Error) -> anyhow::Error {
    match e {
        Error::Unauthorized => keyward_core::fault!("err.sessionEnded"),
        e => keyward_core::fault!("err.syncFailed", "reason" => e),
    }
}

pub(crate) async fn run(
    server: &str,
    db: &mut Session,
    mut persist: impl FnMut(&Session) -> anyhow::Result<()>,
) -> anyhow::Result<usize> {
    let token = db.access_token.clone().ok_or_else(|| keyward_core::fault!("err.noTokens"))?;
    let kw = db.keyward.as_mut().ok_or_else(|| keyward_core::fault!("err.noTokens"))?;
    let api = Api::new(server).map_err(failed)?;
    let answer = api.sync(&token, None).await.map_err(failed)?;
    if !kw.user_id.is_empty() && kw.user_id != answer.profile.user_id {
        return Err(keyward_core::fault!("err.syncFailed", "reason" => "the server answered for another account"));
    }
    let mut personal = Vec::new();
    for org in &answer.orgs {
        if api.org_is_personal(&token, &org.id).await.map_err(failed)? {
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
