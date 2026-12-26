//! Walk a keepass group tree to build group paths and detect recycle-bin membership.

use keepass::db::{Database, EntryRef, GroupId};
use uuid::Uuid;

/// Returns `(group_path, in_recycle_bin)` for the entry identified by its parent group.
pub fn entry_location(
    db: &Database,
    start: GroupId,
    recycle_bin: Option<Uuid>,
) -> (Vec<String>, bool) {
    let path = ancestors(db, start);
    let in_recycle_bin = recycle_bin.is_some_and(|rb_uuid| {
        path.iter().any(|(_, id)| *id == rb_uuid)
    });
    let names: Vec<String> = path.into_iter().map(|(name, _)| name).collect();
    (names, in_recycle_bin)
}

/// Walks from `start` up to root, returning (name, uuid) pairs from root to leaf.
fn ancestors(db: &Database, start: GroupId) -> Vec<(String, Uuid)> {
    let mut chain: Vec<(String, Uuid)> = Vec::new();
    let mut current_id = Some(start);
    while let Some(id) = current_id {
        let Some(g) = db.group(id) else { break };
        chain.push((g.name.clone(), g.id().uuid()));
        // .parent() returns GroupRef<'_> tied to g; .map(|p| p.id()) extracts the value.
        current_id = g.parent().map(|p| p.id());
    }
    chain.reverse();
    chain
}

/// Collects all entries from the database with their group paths and recycle-bin flags.
pub fn all_entries<'a>(
    db: &'a Database,
    recycle_bin: Option<Uuid>,
) -> impl Iterator<Item = (EntryRef<'a>, Vec<String>, bool)> {
    db.iter_all_entries().map(move |entry| {
        let parent_id = entry.parent().id();
        let (path, in_rb) = entry_location(db, parent_id, recycle_bin);
        (entry, path, in_rb)
    })
}
