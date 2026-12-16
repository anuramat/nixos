//! the local socket's protocol: a request per connection, as a JSON line,
//! answered with JSON lines (`{"error": ...}` on failure)

use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Request {
    /// `{KEY: {value, at}}` and `fleet/online`
    Get { pattern: Option<String> },
    /// the same, then `{KEY: {value, at}}` per change
    Watch { pattern: Option<String> },
    /// this host's `HOST/NAME`; null deletes; `now` sends it at once
    Set {
        name: String,
        value: Value,
        now: bool,
    },
    Emit {
        #[serde(rename = "type")]
        kind: String,
        data: Value,
    },
    /// a line per event of a matching type
    Events { pattern: Option<String> },
    /// `{"status": ...}` lines, until a final one
    Send {
        to: String,
        #[serde(rename = "type")]
        kind: String,
        data: Value,
        ttl: Option<u64>,
    },
    /// `{"active": HOST or null}`
    Active,
    /// the connection's state, then, with `debug`, the traffic
    Status { debug: bool },
    /// pretends a suspend (`start`) or a resume, as logind announces them;
    /// for the tests
    Sleep { start: bool },
}

/// the default ttl of a message type, in seconds
#[must_use]
pub fn default_ttl(kind: &str) -> u64 {
    match kind {
        "notification" => 5,
        "agent.message" => 86_400,
        _ => 3600,
    }
}
