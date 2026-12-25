//! The second factor against a real Vaultwarden, on a throwaway account:
//! `KW_LIVE_SERVER=… KW_LIVE_EMAIL=… KW_LIVE_PASSWORD=… cargo test -p keyward-bw --test live_two_factor -- --ignored`

use hmac::{Hmac, Mac};
use keyward_bw::account;
use keyward_bw::crypto::MasterKey;
use keyward_bw::login::{self, Answer, Device};

fn code(key: &str) -> String {
    let (mut secret, mut bits, mut held) = (Vec::new(), 0u32, 0);
    for c in key.bytes() {
        bits = bits << 5 | b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".iter().position(|x| *x == c).unwrap() as u32;
        held += 5;
        if held >= 8 {
            held -= 8;
            secret.push((bits >> held) as u8);
        }
    }
    let step = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() / 30;
    let mut mac = Hmac::<sha1::Sha1>::new_from_slice(&secret).unwrap();
    mac.update(&step.to_be_bytes());
    let h = mac.finalize().into_bytes();
    let at = (h[19] & 15) as usize;
    let n = u32::from_be_bytes([h[at], h[at + 1], h[at + 2], h[at + 3]]) & 0x7fff_ffff;
    format!("{:06}", n % 1_000_000)
}

#[tokio::test]
#[ignore = "needs a server and a throwaway account"]
async fn the_authenticator_goes_on_and_off() {
    let env = |name: &str| std::env::var(name).unwrap();
    let (server, email, password) = (env("KW_LIVE_SERVER"), env("KW_LIVE_EMAIL"), env("KW_LIVE_PASSWORD"));
    let identity = format!("{server}/identity");
    let kdf = login::prelogin(&identity, &email).await.unwrap();
    let hash = MasterKey::derive(&password, &email, kdf).unwrap().password_hash(&password);
    let device = Device { id: "5d1b2c1e-0000-4000-8000-00000000abcd", name: "keyward test", kind: login::DEVICE_KIND };
    let Answer::Done { access_token, .. } = login::login(&identity, &email, &hash, &device, None, None).await.unwrap() else {
        panic!("signed in")
    };
    let token = access_token.as_str();

    let setup = account::authenticator(&server, token, &hash).await.unwrap();
    assert!(!setup.enabled);
    let verification = setup.user_verification_token.as_deref();
    account::enable_authenticator(&server, token, &hash, &setup.key, &code(&setup.key), verification).await.unwrap();
    assert!(account::two_factor(&server, token).await.unwrap().iter().any(|p| p.kind == 0 && p.enabled));
    assert!(account::recovery_code(&server, token, &hash).await.unwrap().is_some());

    account::disable_two_factor(&server, token, &hash, 0).await.unwrap();
    assert!(account::two_factor(&server, token).await.unwrap().iter().all(|p| !p.enabled));
    assert!(!account::email_two_factor(&server, token, &hash).await.unwrap().enabled);
}
