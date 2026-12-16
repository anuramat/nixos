//! fleet: the state, event and message core that the hosts share; see
//! README.md. SLOP: AI-owned.

pub mod auth;
pub mod cli;
pub mod config;
pub mod daemon;
pub mod glob;
pub mod hub;
pub mod local;
pub mod proto;
pub mod publish;
pub mod sleep;
pub mod state;
pub mod wire;

/// seconds since the epoch
#[must_use]
pub fn now_s() -> u64 {
    now_ms() / 1000
}

/// milliseconds since the epoch
#[must_use]
pub fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX))
}

/// `bytes` random bytes, as hex
///
/// # Panics
/// if the OS has no randomness to give
#[must_use]
pub fn random_hex(bytes: usize) -> String {
    use std::fmt::Write;
    let mut buf = vec![0; bytes];
    getrandom::fill(&mut buf).expect("the OS has randomness");
    buf.iter().fold(String::new(), |mut s, b| {
        write!(s, "{b:02x}").expect("writes to a string");
        s
    })
}
