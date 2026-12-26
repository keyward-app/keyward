//! `{REF:<wanted>@I:<uuid>}` references in standard fields. Only lookup by id is supported.

use keepass::db::{Database, EntryId};
use uuid::Uuid;

const MAX_DEPTH: usize = 8;
/// Lookups per field: fields that each refer to the next many times over would otherwise multiply.
const MAX_LOOKUPS: usize = 64;
const OPEN: &str = "{REF:";

/// The field's text with references expanded; `None` when the entry has no such field.
/// A reference whose target is missing, malformed, or already being expanded stays as written.
pub fn resolve(db: &Database, entry: Uuid, field: &'static str) -> Option<String> {
    let raw = raw(db, entry, field)?;
    let mut left = MAX_LOOKUPS;
    Some(expand(db, &raw, 0, &mut vec![(entry, field)], &mut left))
}

fn raw(db: &Database, entry: Uuid, field: &str) -> Option<String> {
    Some(db.entry(EntryId::from_uuid(entry))?.fields.get(field)?.get().clone())
}

fn wanted(letter: u8) -> Option<&'static str> {
    Some(match letter.to_ascii_uppercase() {
        b'T' => "Title",
        b'U' => "UserName",
        b'P' => "Password",
        b'A' => "URL",
        b'N' => "Notes",
        _ => return None,
    })
}

fn expand(db: &Database, text: &str, depth: usize, seen: &mut Vec<(Uuid, &'static str)>, left: &mut usize) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(start) = rest.find(OPEN) {
        out.push_str(&rest[..start]);
        let tail = &rest[start..];
        let Some(end) = tail.find('}') else {
            rest = tail;
            break;
        };
        let reference = &tail[..=end];
        match lookup(db, &reference[OPEN.len()..end], depth, seen, left) {
            Some(value) => out.push_str(&value),
            None => out.push_str(reference),
        }
        rest = &tail[end + 1..];
    }
    out.push_str(rest);
    out
}

fn lookup(db: &Database, inner: &str, depth: usize, seen: &mut Vec<(Uuid, &'static str)>, left: &mut usize) -> Option<String> {
    let (head, target) = inner.split_once(':')?;
    let head = head.as_bytes();
    if depth >= MAX_DEPTH || head.len() != 3 || head[1] != b'@' || !head[2].eq_ignore_ascii_case(&b'I') {
        return None;
    }
    let field = wanted(head[0])?;
    let target = Uuid::parse_str(target).ok()?;
    if seen.contains(&(target, field)) {
        return None;
    }
    *left = left.checked_sub(1)?;
    let value = raw(db, target, field)?;
    seen.push((target, field));
    let value = expand(db, &value, depth + 1, seen, left);
    seen.pop();
    Some(value)
}
