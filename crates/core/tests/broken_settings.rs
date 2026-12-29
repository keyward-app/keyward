//! `Settings::load` in a process of its own: the home is an environment
//! variable. The daemon, the sensor and the window all read through it.

use keyward_core::settings::{LockAction, LockTimeout, Settings};

#[test]
fn a_file_that_cannot_be_read_gives_the_strict_settings_and_a_missing_one_the_ordinary() {
    let home = std::env::temp_dir().join(format!("kw-strict-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&home);
    std::fs::create_dir_all(&home).unwrap();
    std::env::set_var("KEYWARD_HOME", &home);
    let file = home.join("settings.json");
    assert_eq!(Settings::load(), Settings::default());
    assert!(Settings::broken().is_none());

    let theirs = r#"{"touch_id_for_secrets": true, "biometric_grace_seconds": 0, "ssh_outlives_lock": false,}"#;
    // Mistyped, cut short, of another shape, and not a file at all.
    for text in [Some(theirs), Some(""), Some("[]"), Some(r#"{"clipboard_clear_seconds": "ten"}"#), None] {
        let _ = std::fs::remove_file(&file);
        match text {
            Some(text) => std::fs::write(&file, text).unwrap(),
            None => std::fs::create_dir(&file).unwrap(),
        }
        let s = Settings::load();
        assert!(Settings::broken().is_some());
        assert!(s.touch_id_for_secrets && s.touch_id_on_launch, "{text:?}: {s:?}");
        assert_eq!((s.biometric_grace_seconds, s.lock_timeout), (0, LockTimeout::Minutes { minutes: 1 }), "{text:?}");
        assert!(!s.ssh_outlives_lock && !s.allow_screen_capture && !s.show_website_icons, "{text:?}");
        assert!((1..Settings::default().clipboard_clear_seconds).contains(&s.clipboard_clear_seconds), "{text:?}");
        // Signing out forgets the accounts, and with them the way to edits
        // that were not sent yet.
        assert_eq!(s.lock_action, LockAction::Lock);
        s.validate().unwrap();
    }
    std::fs::remove_dir(&file).unwrap();

    // The first save keeps the file, and makes nothing softer than it was.
    std::fs::write(&file, theirs).unwrap();
    let strict = Settings::load();
    strict.save().unwrap();
    assert_eq!(Settings::load(), strict);
    assert_eq!(std::fs::read_to_string(home.join("settings.json.broken")).unwrap(), theirs);
    std::fs::remove_dir_all(&home).unwrap();
}
