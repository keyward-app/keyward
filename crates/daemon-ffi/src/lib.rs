//! The Mac app's way to the daemon: a request as bytes, its answer as bytes.
//!
//! The check of the daemon's signature, the handshake and the channel are
//! `keyward_core::client`'s. The request is read where Swift holds it, without
//! a copy, and the answer is copied into a buffer Swift gives: an answer may
//! carry a token an action has just made, and a buffer handed over by UniFFI
//! is freed without being wiped.

use std::sync::Arc;

use keyward_core::client::{self, Failure};
use zeroize::Zeroizing;

uniffi::setup_scaffolding!();

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum DaemonError {
    #[error("the daemon is not running")]
    Absent,
    #[error("the socket is not held by our daemon, or this program is not signed")]
    NotOurs,
    /// `sent`: some of the request may have reached the daemon.
    #[error("the channel to the daemon broke off")]
    Channel { sent: bool },
    #[error("the daemon did not answer in time")]
    Timeout { sent: bool },
    /// The daemon's or the plugin's word, a key of the dictionary.
    #[error("{reason}")]
    Refused { reason: String },
    #[error("the daemon is older than this program")]
    TooOld,
}

impl From<client::CallError> for DaemonError {
    fn from(e: client::CallError) -> Self {
        match e.failure {
            Failure::Absent => Self::Absent,
            Failure::NotOurs => Self::NotOurs,
            Failure::Channel => Self::Channel { sent: e.sent },
            Failure::Timeout => Self::Timeout { sent: e.sent },
            Failure::Refused(reason) => Self::Refused { reason },
            Failure::TooOld => Self::TooOld,
        }
    }
}

/// An answer, held until it is copied out and wiped when it is let go.
#[derive(uniffi::Object)]
pub struct Answer(Zeroizing<Vec<u8>>);

#[uniffi::export]
impl Answer {
    pub fn size(&self) -> u64 {
        self.0.len() as u64
    }
}

/// Copies the answer out. `false` when the buffer is not of its size. Not a
/// method: UniFFI 0.33 writes a Swift protocol the class then does not satisfy.
#[uniffi::export]
pub fn copy_answer(answer: &Answer, into: &mut [u8]) -> bool {
    if into.len() != answer.0.len() {
        return false;
    }
    into.copy_from_slice(&answer.0);
    true
}

/// One request to the daemon. Blocks until its answer, for up to a minute and
/// a half where the daemon waits for a finger.
#[uniffi::export]
pub fn call(request: &[u8]) -> Result<Arc<Answer>, DaemonError> {
    Ok(Arc::new(Answer(client::call_raw(request)?)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_answer_is_copied_only_into_a_buffer_of_its_size() {
        let answer = Answer(Zeroizing::new(b"abc".to_vec()));
        assert_eq!(answer.size(), 3);
        let mut right = [0u8; 3];
        assert!(copy_answer(&answer, &mut right));
        assert_eq!(&right, b"abc");
        assert!(!copy_answer(&answer, &mut [0u8; 2]));
        assert!(!copy_answer(&answer, &mut [0u8; 4]));
    }

    /// The test's own program carries no certificate, so nobody at the socket
    /// can be told for our daemon, and the request does not leave.
    #[test]
    fn nobody_at_the_socket_is_absent_and_an_unsigned_program_sends_nothing() {
        use std::io::Read as _;
        let dir = std::env::temp_dir().join(format!("kwf{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::env::set_var("KEYWARD_HOME", &dir);
        let unlock = br#"{"op":"unlock","password":"hunter2"}"#;
        assert_eq!(call(unlock).err(), Some(DaemonError::Absent));

        let listener = std::os::unix::net::UnixListener::bind(dir.join("d.sock")).unwrap();
        let heard = std::thread::spawn(move || {
            let mut all = Vec::new();
            let _ = listener.accept().unwrap().0.read_to_end(&mut all);
            all
        });
        assert_eq!(call(unlock).err(), Some(DaemonError::NotOurs));
        assert!(heard.join().unwrap().is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
