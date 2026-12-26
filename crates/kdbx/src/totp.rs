//! TOTP out of an entry's fields, as a URI the Swift `TOTP` type reads: `otpauth://` or `steam://`.
//! Messages never contain the secret.

use std::collections::HashMap;

use keepass::db::Value;

type Fields = HashMap<String, Value<String>>;

const OTP: &str = "otp";
const SEED: &str = "TOTP Seed";
const SETTINGS: &str = "TOTP Settings";

pub const FIELDS: [&str; 3] = [OTP, SEED, SETTINGS];

fn text<'a>(fields: &'a Fields, name: &str) -> Option<&'a str> {
    let v = fields.get(name)?.get().trim();
    (!v.is_empty()).then_some(v)
}

pub fn present(fields: &Fields) -> bool {
    text(fields, OTP).is_some() || text(fields, SEED).is_some()
}

/// `Ok(None)`: the entry has no TOTP. `Err`: it has one that cannot be read.
pub fn uri(fields: &Fields) -> Result<Option<String>, String> {
    if let Some(otp) = text(fields, OTP) {
        return from_otp(otp).map(Some);
    }
    let Some(seed) = text(fields, SEED) else { return Ok(None) };
    from_legacy(seed, text(fields, SETTINGS)).map(Some)
}

/// Upper-case base32 without separators and padding; `None` when empty or not base32.
fn secret(s: &str) -> Option<String> {
    let s: String = s
        .chars()
        .filter(|c| !c.is_whitespace() && !matches!(c, '-' | '='))
        .map(|c| c.to_ascii_uppercase())
        .collect();
    (!s.is_empty() && s.chars().all(|c| matches!(c, 'A'..='Z' | '2'..='7'))).then_some(s)
}

fn from_otp(v: &str) -> Result<String, String> {
    if v.get(..8).is_some_and(|p| p.eq_ignore_ascii_case("steam://")) {
        return secret(&v[8..]).map(|s| format!("steam://{s}")).ok_or_else(|| "TOTP secret is not base32".into());
    }
    if !v.get(..10).is_some_and(|p| p.eq_ignore_ascii_case("otpauth://")) {
        return secret(v).map(|s| format!("otpauth://totp/keyward?secret={s}")).ok_or_else(|| "TOTP value is neither otpauth:// nor a base32 secret".into());
    }
    let (head, query) = v.split_once('?').ok_or("otpauth:// address has no parameters")?;
    if !head.to_ascii_lowercase().starts_with("otpauth://totp") {
        return Err("only time-based otpauth:// addresses are supported".into());
    }
    let param = |name: &str| {
        query
            .split('&')
            .filter_map(|kv| kv.split_once('='))
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v)
    };
    let key = secret(param("secret").unwrap_or("")).ok_or("TOTP secret is missing or not base32")?;
    if param("encoder").is_some_and(|e| e.eq_ignore_ascii_case("steam")) {
        return Ok(format!("steam://{key}"));
    }
    if let Some(a) = param("algorithm") {
        if !matches!(a.to_ascii_uppercase().replace('-', "").as_str(), "SHA1" | "SHA256" | "SHA512") {
            return Err("unknown TOTP algorithm".into());
        }
    }
    check_range(param("digits"), 5..=10, "digits")?;
    check_range(param("period"), 1..=3600, "period")?;
    Ok(v.to_owned())
}

fn check_range(value: Option<&str>, range: std::ops::RangeInclusive<u32>, what: &str) -> Result<(), String> {
    let Some(value) = value else { return Ok(()) };
    match value.parse::<u32>() {
        Ok(n) if range.contains(&n) => Ok(()),
        _ => Err(format!("TOTP {what} out of range")),
    }
}

/// KeeTrayTOTP: seed plus settings "period;digits" or "period;S" (Steam). No settings means "30;6".
fn from_legacy(seed: &str, settings: Option<&str>) -> Result<String, String> {
    let key = secret(seed).ok_or("TOTP Seed is not base32")?;
    let mut parts = settings.unwrap_or("30;6").split(';').map(str::trim);
    let period = parts.next().filter(|p| !p.is_empty()).unwrap_or("30");
    let digits = parts.next().filter(|p| !p.is_empty()).unwrap_or("6");
    check_range(Some(period), 1..=3600, "period")?;
    if digits.eq_ignore_ascii_case("s") {
        return Ok(format!("steam://{key}"));
    }
    check_range(Some(digits), 5..=10, "digits")?;
    Ok(format!("otpauth://totp/keyward?secret={key}&period={period}&digits={digits}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fields(pairs: &[(&str, &str)]) -> Fields {
        pairs.iter().map(|(k, v)| (k.to_string(), Value::unprotected(v.to_string()))).collect()
    }

    #[test]
    fn uri_table() {
        let s = "JBSWY3DPEHPK3PXP";
        let base = format!("otpauth://totp/a?secret={s}");
        type Case = (&'static str, Vec<(&'static str, String)>, Result<Option<String>, ()>);
        let cases: Vec<Case> = vec![
            ("nothing", vec![], Ok(None)),
            ("blank otp", vec![("otp", "  ".into())], Ok(None)),
            ("bare otp seed, spaced and lower", vec![("otp", "jbsw y3dp-ehpk3pxp".into())], Ok(Some(format!("otpauth://totp/keyward?secret={s}")))),
            ("steam scheme", vec![("otp", format!("steam://{s}"))], Ok(Some(format!("steam://{s}")))),
            ("steam encoder", vec![("otp", format!("{base}&encoder=steam"))], Ok(Some(format!("steam://{s}")))),
            ("digits 5", vec![("otp", format!("{base}&digits=5"))], Ok(Some(format!("{base}&digits=5")))),
            ("digits 4", vec![("otp", format!("{base}&digits=4"))], Err(())),
            ("digits 10", vec![("otp", format!("{base}&digits=10"))], Ok(Some(format!("{base}&digits=10")))),
            ("digits 11", vec![("otp", format!("{base}&digits=11"))], Err(())),
            ("period 0", vec![("otp", format!("{base}&period=0"))], Err(())),
            ("period 3600", vec![("otp", format!("{base}&period=3600"))], Ok(Some(format!("{base}&period=3600")))),
            ("period 3601", vec![("otp", format!("{base}&period=3601"))], Err(())),
            ("algorithm SHA-256", vec![("otp", format!("{base}&algorithm=SHA-256"))], Ok(Some(format!("{base}&algorithm=SHA-256")))),
            ("algorithm md5", vec![("otp", format!("{base}&algorithm=MD5"))], Err(())),
            ("hotp", vec![("otp", format!("otpauth://hotp/a?secret={s}"))], Err(())),
            ("no secret", vec![("otp", "otpauth://totp/a?issuer=x".into())], Err(())),
            ("no query", vec![("otp", "otpauth://totp/a".into())], Err(())),
            ("not base32", vec![("otp", "otpauth://totp/a?secret=1890".into())], Err(())),
            ("multibyte at the prefix boundary", vec![("otp", "otpauth:/ж/a".into())], Err(())),
            ("legacy default settings", vec![("TOTP Seed", s.into())], Ok(Some(format!("otpauth://totp/keyward?secret={s}&period=30&digits=6")))),
            ("legacy 60;8", vec![("TOTP Seed", s.into()), ("TOTP Settings", "60;8".into())], Ok(Some(format!("otpauth://totp/keyward?secret={s}&period=60&digits=8")))),
            ("legacy steam lower s", vec![("TOTP Seed", s.into()), ("TOTP Settings", "30;s".into())], Ok(Some(format!("steam://{s}")))),
            ("legacy digits 4", vec![("TOTP Seed", s.into()), ("TOTP Settings", "30;4".into())], Err(())),
            ("legacy period 0", vec![("TOTP Seed", s.into()), ("TOTP Settings", "0;6".into())], Err(())),
            ("legacy junk settings", vec![("TOTP Seed", s.into()), ("TOTP Settings", "x;y".into())], Err(())),
            ("legacy bad seed", vec![("TOTP Seed", "0189".into())], Err(())),
            ("otp wins over legacy", vec![("otp", format!("steam://{s}")), ("TOTP Seed", s.into())], Ok(Some(format!("steam://{s}")))),
        ];
        for (name, pairs, want) in cases {
            let pairs: Vec<(&str, &str)> = pairs.iter().map(|(k, v)| (*k, v.as_str())).collect();
            let got = uri(&fields(&pairs));
            match want {
                Ok(w) => assert_eq!(got, Ok(w), "{name}"),
                Err(()) => assert!(got.is_err(), "{name}: {got:?}"),
            }
        }
    }

    #[test]
    fn error_text_never_holds_the_secret() {
        let e = uri(&fields(&[("TOTP Seed", "SECRET1SECRET1")])).unwrap_err();
        assert!(!e.contains("SECRET1"));
    }
}
