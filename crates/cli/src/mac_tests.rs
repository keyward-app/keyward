//! What the Mac app may change with a finger: a request goes the whole way to
//! the disk of a home of the tests' own.

use super::*;
use crate::peer::Peer;
use crate::plugins::{package, registry};
use keyward_core::proto::Rule;
use keyward_core::settings::LockTimeout;
use std::path::{Path, PathBuf};
use std::sync::Mutex as Std;

/// The card that waits and the register of plugins are the process's own.
static ALONE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

fn home() -> PathBuf {
    static HOME: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();
    HOME.get_or_init(|| {
        let dir = std::env::temp_dir().join(format!("kw-mac-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("home")).unwrap();
        std::env::set_var("KEYWARD_HOME", &dir);
        std::env::set_var("HOME", dir.join("home"));
        dir
    })
    .clone()
}

fn shared() -> Shared {
    home();
    Arc::new(Mutex::new(State::new(Source::File)))
}

/// A finger that touches, and what it was shown.
async fn with_finger(shared: &Shared, req: Request, meanwhile: impl FnOnce()) -> (Response, Vec<String>) {
    let shown = Std::new(Vec::new());
    let peer = Peer::Socket { pid: 47, path: None, trust: crate::peer::Trust::Mac };
    let answer = match admit(&peer, &req) {
        Admit::ConfirmThis(why) => {
            confirmed(shared, req, why, |prompt| {
                shown.lock().unwrap().push(prompt);
                meanwhile();
                async { Ok(()) }
            })
            .await
        }
        other => panic!("{other:?}"),
    };
    (answer, shown.into_inner().unwrap())
}

fn refusal(answer: &Response) -> &str {
    match answer {
        Response::Error { message } => message.split(['\u{1f}', '\n', ' ', '|']).next().unwrap_or_default(),
        other => panic!("not refused: {other:?}"),
    }
}

/// A plugin's folder that a person may pick.
fn folder(name: &str, id: &str, version: &str, says: &str) -> PathBuf {
    let dir = home().join("given").join(name);
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let manifest = serde_json::json!({
        "id": id, "title": "Probe", "icon": "note", "version": version, "description": "d", "section": false,
        "needs_unlocked": false, "exec": "run.sh", "protocol": 2, "permissions": ["entries"],
    });
    std::fs::write(dir.join("plugin.json"), manifest.to_string()).unwrap();
    std::fs::write(dir.join("run.sh"), says).unwrap();
    dir
}

async fn card(from: &Path) -> serde_json::Value {
    match crate::plugins::look(&from.to_string_lossy()).await {
        Response::Plugin { payload } => payload,
        other => panic!("{other:?}"),
    }
}

fn put(card: &serde_json::Value) -> Request {
    Request::PluginPut { seen: card["seen"].as_str().unwrap().into() }
}

#[tokio::test]
async fn what_was_shown_is_what_is_installed_whatever_became_of_the_file() {
    let _alone = ALONE.lock().await;
    let shared = shared();
    let given = folder("a", "mac-a", "1.0.0", "shown");
    let card = card(&given).await;
    assert_eq!((card["id"].as_str(), card["unverified"].as_bool()), (Some("mac-a"), Some(true)));
    assert!(!package::root().join("mac-a").exists(), "looking installs nothing");

    let (answer, prompts) = with_finger(&shared, put(&card), || std::fs::write(given.join("run.sh"), "swapped").unwrap()).await;
    assert!(matches!(answer, Response::Plugin { .. }), "{answer:?}");
    assert_eq!(prompts.len(), 1);
    assert!(prompts[0].contains("mac-a") && prompts[0].contains("1.0.0"), "{prompts:?}");
    assert_eq!(std::fs::read_to_string(package::root().join("mac-a/run.sh")).unwrap(), "shown");
    assert!(!registry::is_enabled("mac-a"), "its rights are agreed to apart");

    // The same mark twice, and an unsigned package over an installed one.
    assert_eq!(refusal(&crate::plugins::put(card["seen"].as_str().unwrap()).await), "err.packageNotAsShown");
    assert_eq!(refusal(&crate::plugins::look(&given.to_string_lossy()).await), "err.pluginAlreadyInstalled");

    let (answer, prompts) = with_finger(&shared, Request::PluginRemove { id: "mac-a".into() }, || {}).await;
    assert!(matches!(answer, Response::Plugins { .. }), "{answer:?}");
    assert!(prompts[0].contains("mac-a"), "{prompts:?}");
    assert!(!package::root().join("mac-a").exists());
}

#[tokio::test]
async fn a_card_replaced_while_the_finger_was_awaited_is_not_installed() {
    let _alone = ALONE.lock().await;
    let shared = shared();
    let first = card(&folder("b", "mac-b", "1.0.0", "b")).await;
    let other = folder("c", "mac-c", "1.0.0", "c");
    let second = card(&other).await;
    // The first one's place is taken: the prompt would name another plugin.
    let (answer, prompts) = with_finger(&shared, put(&first), || {}).await;
    assert_eq!(refusal(&answer), "err.packageNotAsShown");
    assert!(prompts.is_empty(), "nobody is asked for nothing");

    // Taken in anew during the prompt, from the same place with other bytes.
    let runtime = tokio::runtime::Handle::current();
    let (answer, _) = with_finger(&shared, put(&second), || {
        std::fs::write(other.join("run.sh"), "swapped").unwrap();
        let from = other.to_string_lossy().into_owned();
        std::thread::spawn(move || runtime.block_on(crate::plugins::look(&from))).join().unwrap();
    })
    .await;
    assert_eq!(refusal(&answer), "err.packageNotAsShown");
    assert!(!package::root().join("mac-b").exists() && !package::root().join("mac-c").exists());
}

#[tokio::test]
async fn a_finger_that_says_no_changes_nothing() {
    let _alone = ALONE.lock().await;
    let shared = shared();
    let card = card(&folder("d", "mac-d", "1.0.0", "d")).await;
    let answer = confirmed(&shared, put(&card), "touch.macPluginPut", |_| async { Err(anyhow::anyhow!("no")) }).await;
    assert_eq!(refusal(&answer), "no");
    assert!(!package::root().join("mac-d").exists());
}

#[tokio::test]
async fn a_link_out_of_a_package_is_left_behind() {
    let _alone = ALONE.lock().await;
    home();
    let given = folder("e", "mac-e", "1.0.0", "e");
    std::os::unix::fs::symlink("/etc/hosts", given.join("hosts")).unwrap();
    let shared = shared();
    let (answer, _) = with_finger(&shared, put(&card(&given).await), || {}).await;
    assert!(matches!(answer, Response::Plugin { .. }), "{answer:?}");
    let dir = package::root().join("mac-e");
    assert!(dir.join("run.sh").exists() && std::fs::symlink_metadata(dir.join("hosts")).is_err());
    crate::plugins::remove("mac-e").await;
    assert_eq!(refusal(&crate::plugins::look("given/e").await), "err.pathMissing", "a path has to say from where");
}

/// A showcase and a package behind it, signed with the tests' own key.
struct Shelf(std::collections::BTreeMap<String, Vec<u8>>);

#[async_trait::async_trait]
impl crate::plugins::net::Fetch for Shelf {
    async fn get(&self, url: &str, _cap: usize, _t: std::time::Duration) -> anyhow::Result<Vec<u8>> {
        self.0.get(url).cloned().ok_or_else(|| anyhow::anyhow!("nothing at {url}"))
    }
}

const URL: &str = "https://shelf.test/mac-s.tar.gz";

fn shelf(version: &str, says: &str) -> Shelf {
    use base64::Engine as _;
    use ed25519_dalek::Signer as _;
    folder("s", "mac-s", version, says);
    let file = home().join("given/s.tar.gz");
    let tar = std::process::Command::new("/usr/bin/tar").arg("-czf").arg(&file).arg("-C").arg(home().join("given")).arg("s").status();
    assert!(tar.unwrap().success());
    let body = std::fs::read(&file).unwrap();
    let b64 = |b: &[u8]| base64::engine::general_purpose::STANDARD.encode(b);
    let key = ed25519_dalek::SigningKey::from_bytes(&[7; 32]);
    let _ = crate::plugins::publishers::add(&package::root(), "shelf-pub", &b64(&key.verifying_key().to_bytes()));
    let index = serde_json::json!({ "version": 1, "plugins": [{ "id": "mac-s", "title": "S", "versions": [{
        "version": version, "platform": "any", "url": URL, "sha256": crate::plugins::remote::digest(&body), "publisher": "shelf-pub",
        "signature": b64(&key.sign(&body).to_bytes()), "permissions": ["entries"], "size": body.len(),
    }] }] });
    Shelf([(URL.to_string(), body), (crate::plugins::sources::list()[0].clone(), index.to_string().into_bytes())].into())
}

#[tokio::test]
async fn a_package_of_the_showcase_goes_in_goes_up_and_never_down() {
    let _alone = ALONE.lock().await;
    let shared = shared();
    // The showcase is cached: each step starts from an empty one.
    let look = |shelf: Shelf| async move {
        for file in std::fs::read_dir(package::root()).unwrap().flatten() {
            if file.file_name().to_string_lossy().contains("catalog") {
                std::fs::remove_file(file.path()).unwrap();
            }
        }
        crate::plugins::look_with(URL, &shelf).await
    };
    std::fs::create_dir_all(package::root()).unwrap();

    let card = look(shelf("1.1.0", "first")).await.unwrap();
    assert_eq!((card["publisher"].as_str(), card["unverified"].as_bool()), (Some("shelf-pub"), Some(false)));
    assert_eq!(card["fingerprint"].as_array().map(Vec::len), Some(5));
    let (answer, prompts) = with_finger(&shared, put(&card), || {}).await;
    assert!(matches!(answer, Response::Plugin { .. }), "{answer:?}");
    assert!(prompts[0].contains("shelf-pub"), "{prompts:?}");

    let old = look(shelf("1.0.0", "old")).await.unwrap_err().to_string();
    assert!(old.starts_with("err.packageOlder"), "{old}");

    // The publisher loses its trust while the finger is awaited.
    let card = look(shelf("1.2.0", "second")).await.unwrap();
    assert_eq!(card["installed_version"], "1.1.0");
    let (answer, _) = with_finger(&shared, put(&card), || crate::plugins::publishers::remove(&package::root(), "shelf-pub").unwrap()).await;
    assert_eq!(refusal(&answer), "err.publisherUnknown");
    assert_eq!(std::fs::read_to_string(package::root().join("mac-s/run.sh")).unwrap(), "first");

    let card = look(shelf("1.2.0", "second")).await.unwrap();
    let (answer, _) = with_finger(&shared, put(&card), || {}).await;
    assert!(matches!(answer, Response::Plugin { .. }), "{answer:?}");
    assert_eq!(std::fs::read_to_string(package::root().join("mac-s/run.sh")).unwrap(), "second");
    crate::plugins::remove("mac-s").await;
}

#[tokio::test]
async fn sources_change_by_one_named_address_and_only_from_the_list_that_was_shown() {
    let _alone = ALONE.lock().await;
    let shared = shared();
    let was = crate::plugins::sources::list();
    let with = |url: &str| was.iter().cloned().chain([url.to_string()]).collect::<Vec<_>>();
    let ask = |set: Vec<String>, was: &[String]| Request::PluginSources { set: Some(set), was: Some(was.to_vec()) };

    let one = with("https://pkg.example.net/index.json");
    let (answer, prompts) = with_finger(&shared, ask(one.clone(), &was), || {}).await;
    assert!(matches!(&answer, Response::PluginSources { sources } if *sources == one), "{answer:?}");
    assert!(prompts[0].contains("https://pkg.example.net/index.json"), "{prompts:?}");

    // From the old list, two at once, none left, and an address that reads as
    // another: refused before anybody is asked.
    let mut two = one.clone();
    two.extend(["https://a.test/i".to_string(), "https://b.test/i".to_string()]);
    let bad = |url: &str| one.iter().cloned().chain([url.to_string()]).collect::<Vec<_>>();
    for (set, was) in [
        (with("https://c.test/i"), &was),
        (two, &one),
        (vec![], &one),
        (one.clone(), &one),
        (bad("https://github.com@evil.test/i"), &one),
        (bad("https://еxample.net/i"), &one),
        (bad("http://plain.test/i"), &one),
    ] {
        let (answer, prompts) = with_finger(&shared, ask(set.clone(), was), || {}).await;
        assert!(matches!(answer, Response::Error { .. }), "{set:?}");
        assert!(prompts.is_empty(), "{set:?}");
    }

    let (answer, _) = with_finger(&shared, ask(was.clone(), &one), || {}).await;
    assert!(matches!(&answer, Response::PluginSources { sources } if *sources == was), "{answer:?}");
}

#[tokio::test]
async fn a_publisher_is_trusted_by_the_words_that_were_compared() {
    let _alone = ALONE.lock().await;
    let shared = shared();
    let words = vec!["not".to_string(), "its".into(), "words".into()];
    let (answer, prompts) = with_finger(&shared, Request::PluginTrust { publisher: "nobody".into(), trust: true, words: Some(words) }, || {}).await;
    assert_eq!(refusal(&answer), "err.changedMeanwhile");
    assert!(prompts.is_empty());
    let mac = Peer::Socket { pid: 47, path: None, trust: crate::peer::Trust::Mac };
    let ask = |publisher: &str, words: Option<Vec<String>>| admit(&mac, &Request::PluginTrust { publisher: publisher.into(), trust: true, words });
    assert_eq!(ask("nobody", None), Admit::No(REFUSED_MAC), "without the words");
    assert_eq!(ask("nobody, who is fine", Some(vec![])), Admit::No(REFUSED_MAC), "a sentence is no name");
}

#[test]
fn only_a_rule_that_holds_less_asks_for_a_finger() {
    let now = Settings { ssh_outlives_lock: false, lock_timeout: LockTimeout::Minutes { minutes: 15 }, clipboard_clear_seconds: 30, ..Default::default() };
    let asks = |rule| loosens(&now, rule).map(|(key, _)| key);
    assert_eq!(asks(Rule::SshOutlivesLock(true)), Some("touch.macSshOutlives"));
    assert_eq!(asks(Rule::SshOutlivesLock(false)), None);
    assert_eq!(asks(Rule::LockTimeout(LockTimeout::Minutes { minutes: 60 })), Some("touch.macLockAfter"));
    assert_eq!(asks(Rule::LockTimeout(LockTimeout::Minutes { minutes: 5 })), None);
    assert_eq!(asks(Rule::LockTimeout(LockTimeout::Never)), Some("touch.macLockNever"));
    assert_eq!(asks(Rule::LockTimeout(LockTimeout::OnRestart)), Some("touch.macLockNever"));
    assert_eq!(asks(Rule::ClipboardClear(10)), None);
    assert_eq!(asks(Rule::ClipboardClear(60)), Some("touch.macClipboardAfter"));
    assert_eq!(asks(Rule::ClipboardClear(0)), Some("touch.macClipboardNever"));
}

#[tokio::test]
async fn a_rule_changes_itself_and_leaves_the_rest() {
    let _alone = ALONE.lock().await;
    let shared = shared();
    let before = shared.lock().await.settings.clone();
    let (answer, prompts) = with_finger(&shared, Request::SetRule { rule: Rule::SshOutlivesLock(true) }, || {}).await;
    let Response::Settings { settings } = answer else { panic!("{answer:?}") };
    assert_eq!(prompts.len(), usize::from(!before.ssh_outlives_lock));
    assert_eq!(settings, Settings { ssh_outlives_lock: true, ..before });
    let (answer, prompts) = with_finger(&shared, Request::SetRule { rule: Rule::SshOutlivesLock(false) }, || {}).await;
    assert!(matches!(answer, Response::Settings { settings } if !settings.ssh_outlives_lock));
    assert!(prompts.is_empty(), "stricter needs nobody's leave");
    let (answer, _) = with_finger(&shared, Request::SetRule { rule: Rule::LockTimeout(LockTimeout::Minutes { minutes: 0 }) }, || {}).await;
    assert_eq!(refusal(&answer), "err.lockTimeoutZero");
}
