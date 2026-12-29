//! A blocking client for the control socket. Synchronous on purpose: the CLI
//! uses it, so do the Tauri commands and the `resolve` helper that ssh calls on
//! every connection — dragging a runtime in there would buy nothing.

use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::time::Duration;

use zeroize::Zeroizing;

use crate::proto::{Request, Response};

/// For a caller that is itself being waited on. `keyward resolve` stands in the
/// way of every ssh connection, and a stalled daemon must not become a stalled
/// ssh; the caller says so with [`call_with_timeout`], because the core has no
/// business knowing which plugin is in a hurry.
pub const IMPATIENT: Duration = Duration::from_secs(5);

/// The rest are in no hurry: sync, login and edits go over the network, and
/// the first request after a start warms the cache as well. Five seconds gave
/// them "Resource temporarily unavailable" where waiting was all that was
/// needed.
const TIMEOUT: Duration = Duration::from_secs(30);

/// Requests on which the daemon waits for a finger. The sensor gives a person
/// a minute, and giving up sooner means showing "the daemon is not answering"
/// to someone who simply had not got their finger there yet.
const BIOMETRIC_TIMEOUT: Duration = Duration::from_secs(90);

fn timeout_for(req: &Request) -> Duration {
    match req {
        Request::RevealSecret { .. }
        | Request::CopySecret { .. }
        | Request::ExportVault { .. }
        | Request::BiometricUnlock
        | Request::BiometricRemember { .. }
        | Request::PluginWithFields { .. }
        | Request::PasskeySignIn { .. }
        | Request::PasskeyRegister { .. }
        | Request::PasskeyBridge { .. }
        | Request::ExtensionPair { .. } => BIOMETRIC_TIMEOUT,
        _ => TIMEOUT,
    }
}

pub fn call(req: &Request) -> anyhow::Result<Response> {
    call_with_timeout(req, timeout_for(req))
}

/// The same, with the wait chosen by the caller: whoever is being waited on
/// themselves knows how long they can afford, and a plugin's name says nothing
/// about it.
///
/// Before a byte of the request leaves, the client makes sure it is talking
/// to our daemon: the process at the other end of the socket must carry our
/// signature, and the handshake must complete with the key the daemon
/// published. The request and the answer then travel sealed; their plaintext
/// lives only in buffers wiped on drop.
pub fn call_with_timeout(req: &Request, timeout: Duration) -> anyhow::Result<Response> {
    let body = Zeroizing::new(serde_json::to_vec(req)?);
    let answer = exchange(&body, timeout, Signature::IfWeHaveOne).map_err(|e| e.source)?;
    drop(body);
    Ok(serde_json::from_slice(&answer)?)
}

/// Why a call came to nothing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Failure {
    /// Nobody holds the socket.
    Absent,
    /// Whoever holds it is not our daemon, or our own signature is not one a
    /// daemon gives a role to (none, another identifier, `get-task-allow`).
    NotOurs,
    /// The channel was not opened or broke off.
    Channel,
    Timeout,
    /// The daemon's own word: a key of the dictionary, with its values.
    Refused(String),
    /// Our daemon, but one that does not know this program or this request.
    TooOld,
}

#[derive(Debug)]
pub struct CallError {
    pub failure: Failure,
    /// Whether any of the request may have reached the daemon. While it is
    /// false the request surely was not carried out.
    pub sent: bool,
    source: anyhow::Error,
}

impl std::fmt::Display for CallError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        self.source.fmt(f)
    }
}

impl std::error::Error for CallError {}

/// What the daemon says to a program whose signature it does not know. From a
/// daemon that carries our own signature it means the daemon is older than
/// the program.
const NOT_KNOWN: &str = "err.peerNotKeyward";

/// A request as bytes, its answer as bytes, for a program that holds the
/// master password itself (the Mac app): what went wrong is told apart, and
/// there is no going on without a signature — an unsigned build has nothing to
/// check the daemon with, so it is told `NotOurs`.
pub fn call_raw(body: &[u8]) -> Result<Zeroizing<Vec<u8>>, CallError> {
    let answer = exchange(body, raw_timeout(body), Signature::Required)?;
    match refusal(&answer) {
        Some(mut failure) => {
            // Refused as a stranger, and rightly: this build has no role.
            if failure == Failure::TooOld && crate::peer::own_role() == crate::peer::Trust::Alien {
                failure = Failure::NotOurs;
            }
            let source = match &failure {
                Failure::Refused(message) => anyhow::anyhow!("{message}"),
                _ => crate::fault!(NOT_KNOWN),
            };
            Err(CallError { failure, sent: true, source })
        }
        None => Ok(answer),
    }
}

/// The daemon's refusal, if this is one.
fn refusal(answer: &[u8]) -> Option<Failure> {
    #[derive(serde::Deserialize)]
    struct Head {
        result: String,
        #[serde(default)]
        message: Option<String>,
    }
    let head: Head = serde_json::from_slice(answer).ok()?;
    if head.result != "error" {
        return None;
    }
    let message = head.message.unwrap_or_default();
    let code = message.split(' ').next().unwrap_or_default();
    Some(if code == NOT_KNOWN || code == "err.unrecognisedRequest" { Failure::TooOld } else { Failure::Refused(message) })
}

/// A plugin is given its thirty seconds of silence by the daemon; the client
/// waits longer, so that the daemon is the one to say so.
const PLUGIN_TIMEOUT: Duration = Duration::from_secs(60);

fn raw_timeout(body: &[u8]) -> Duration {
    #[derive(serde::Deserialize)]
    struct Op {
        op: String,
    }
    match serde_json::from_slice::<Op>(body).map(|o| o.op).as_deref() {
        // The finger.
        Ok(
            "biometric_unlock" | "plugin_with_fields" | "plugin_enable" | "plugin_put" | "plugin_remove" | "plugin_trust"
            | "plugin_sources" | "set_rule" | "extension_pair",
        ) => BIOMETRIC_TIMEOUT,
        // The network: every source in turn, or a whole package.
        Ok("plugin_look" | "plugin_catalog") => BIOMETRIC_TIMEOUT,
        Ok("plugin") => PLUGIN_TIMEOUT,
        _ => TIMEOUT,
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Signature {
    /// A build run from the tree has nothing to compare with and goes on; the
    /// handshake still has to pass.
    IfWeHaveOne,
    Required,
}

/// A stream that remembers whether it ran out of time: the channel's own
/// errors do not say.
struct Timed {
    stream: UnixStream,
    out: bool,
}

impl Timed {
    fn note<T>(&mut self, r: std::io::Result<T>) -> std::io::Result<T> {
        if let Err(e) = &r {
            self.out |= matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut);
        }
        r
    }
}

impl Read for Timed {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let r = self.stream.read(buf);
        self.note(r)
    }
}

impl Write for Timed {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        let r = self.stream.write(buf);
        self.note(r)
    }
    fn flush(&mut self) -> std::io::Result<()> {
        self.stream.flush()
    }
}

fn exchange(body: &[u8], timeout: Duration, signature: Signature) -> Result<Zeroizing<Vec<u8>>, CallError> {
    let before = |failure| move |source: anyhow::Error| CallError { failure, sent: false, source };
    let path = crate::paths::control_socket();
    let stream = UnixStream::connect(&path).map_err(|e| {
        before(Failure::Absent)(anyhow::anyhow!("the daemon is not answering on {}: {e}. Run `keyward daemon`", path.display()))
    })?;
    stream.set_read_timeout(Some(timeout)).map_err(|e| before(Failure::Channel)(e.into()))?;
    stream.set_write_timeout(Some(timeout)).map_err(|e| before(Failure::Channel)(e.into()))?;

    check_daemon(&stream, signature).map_err(before(Failure::NotOurs))?;
    // Ours and with no key published: it speaks the old, plaintext protocol.
    let key = crate::channel::daemon_public_key().map_err(before(Failure::TooOld))?;
    let mut stream = Timed { stream, out: false };
    let mut ch = match crate::channel::connect(&mut stream, &key) {
        Ok(ch) => ch,
        Err(source) => {
            let failure = if stream.out { Failure::Timeout } else { Failure::Channel };
            return Err(CallError { failure, sent: false, source });
        }
    };

    let answer = ch.send(&mut stream, body).and_then(|()| ch.recv(&mut stream, crate::channel::MAX_RESPONSE));
    answer.map_err(|source| CallError {
        failure: if stream.out { Failure::Timeout } else { Failure::Channel },
        sent: true,
        source,
    })
}

/// Whether the process holding the socket is our daemon.
///
/// The daemon is the CLI's binary (`keyward daemon`): our signature with any
/// other role at the socket is not the daemon.
fn check_daemon(stream: &UnixStream, signature: Signature) -> anyhow::Result<()> {
    if is_daemon(crate::peer::trust_of(stream), signature) {
        Ok(())
    } else {
        Err(crate::fault!("err.daemonNotOurs"))
    }
}

fn is_daemon(trust: crate::peer::Trust, signature: Signature) -> bool {
    match trust {
        crate::peer::Trust::Cli => true,
        crate::peer::Trust::Unknown => signature == Signature::IfWeHaveOne,
        _ => false,
    }
}

/// Is the daemon alive?
pub fn is_running() -> bool {
    matches!(call(&Request::Ping), Ok(Response::Pong))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::peer::Trust;

    #[test]
    fn only_the_daemon_s_own_signature_is_the_daemon() {
        for signature in [Signature::IfWeHaveOne, Signature::Required] {
            assert!(is_daemon(Trust::Cli, signature));
            for other in [Trust::App, Trust::Mac, Trust::Bridge, Trust::Alien] {
                assert!(!is_daemon(other, signature), "{other:?}");
            }
        }
        // With no signature of one's own there is nothing to check with: the
        // CLI from the tree goes on, the Mac app does not.
        assert!(is_daemon(Trust::Unknown, Signature::IfWeHaveOne));
        assert!(!is_daemon(Trust::Unknown, Signature::Required));
    }

    #[test]
    fn a_refusal_is_told_from_an_answer_and_from_an_old_daemon() {
        let error = |message: &str| serde_json::to_vec(&Response::error(message)).unwrap();
        assert_eq!(refusal(&serde_json::to_vec(&Response::Pong).unwrap()), None);
        // A plugin's payload is not the daemon's word, whatever it says.
        let payload = serde_json::json!({"result": "error", "message": "x"});
        assert_eq!(refusal(&serde_json::to_vec(&Response::Plugin { payload }).unwrap()), None);
        assert_eq!(refusal(&error("err.badPassword")), Some(Failure::Refused("err.badPassword".into())));
        assert_eq!(refusal(&error("err.peerNotKeyward")), Some(Failure::TooOld));
        assert_eq!(refusal(&error("err.unrecognisedRequest {\"reason\":\"x\"}")), Some(Failure::TooOld));
    }

    #[test]
    fn whoever_waits_for_a_finger_or_a_plugin_waits_longer() {
        let of = |req: &Request| raw_timeout(&serde_json::to_vec(req).unwrap());
        assert_eq!(of(&Request::Status), TIMEOUT);
        assert_eq!(of(&Request::BiometricUnlock), BIOMETRIC_TIMEOUT);
        assert_eq!(of(&Request::PluginEnable { id: "ssh".into(), on: true, agreed: None }), BIOMETRIC_TIMEOUT);
        assert_eq!(of(&Request::Plugin { plugin: "ssh".into(), action: "ui".into(), payload: serde_json::Value::Null }), PLUGIN_TIMEOUT);
    }

    #[test]
    fn running_out_of_time_is_noticed_under_the_channel_s_own_error() {
        let (client, _server) = UnixStream::pair().unwrap();
        client.set_read_timeout(Some(Duration::from_millis(20))).unwrap();
        let mut timed = Timed { stream: client, out: false };
        assert!(crate::channel::read_frame(&mut timed).is_err());
        assert!(timed.out);
        let (client, server) = UnixStream::pair().unwrap();
        drop(server);
        let mut gone = Timed { stream: client, out: false };
        assert!(crate::channel::read_frame(&mut gone).is_err());
        assert!(!gone.out);
    }
}
