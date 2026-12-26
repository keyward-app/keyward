//! Our own keyward-server client: transport and end-to-end cryptography.
//! Storage and locking live in `keyward-vault`.

pub mod client;
pub mod crypto;
pub mod model;
pub mod recovery;
