//! the messages between the daemons and the hub, a JSON object per line,
//! tagged by `t`

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::Value;

/// a retained value, with the time of its last change, in seconds since the
/// epoch
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub value: Value,
    pub at: u64,
}

/// where a daemon left off: the hub's epoch (a random id of the hub's run)
/// and the last seq that it saw
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct Resume {
    pub epoch: String,
    pub seq: u64,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct Event {
    pub seq: u64,
    pub at: u64,
    pub from: String,
    #[serde(rename = "type")]
    pub kind: String,
    pub data: Value,
}

/// what became of a message, as its sender learns it
///
/// `pending` (sent to an online host, not acked yet) and `queued` (the host
/// is offline, or the sender is cut off from the hub) are on the way; the
/// rest are final.
#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Delivery {
    Pending,
    Queued,
    Delivered,
    Expired,
    Refused,
}

impl Delivery {
    #[must_use]
    pub const fn is_final(self) -> bool {
        matches!(self, Self::Delivered | Self::Expired | Self::Refused)
    }
}

/// daemon -> hub
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
#[serde(tag = "t", rename_all = "snake_case")]
pub enum Up {
    /// the answer to the challenge: `keys` are all of the host's own keys
    /// (`HOST/NAME`), which replace what the hub has of them
    Hello {
        host: String,
        signature: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        resume: Option<Resume>,
        keys: BTreeMap<String, Value>,
    },
    /// null deletes
    Set {
        key: String,
        value: Value,
    },
    Emit {
        #[serde(rename = "type")]
        kind: String,
        data: Value,
    },
    /// `ttl` in seconds
    Send {
        id: String,
        to: String,
        #[serde(rename = "type")]
        kind: String,
        data: Value,
        ttl: u64,
    },
    /// `ok` is false when the message was refused: no handler, or a failed one
    Ack {
        id: String,
        ok: bool,
    },
    Ping,
    Pong,
    /// going offline on purpose (suspend)
    Bye,
}

/// hub -> daemon
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
#[serde(tag = "t", rename_all = "snake_case")]
pub enum Down {
    Challenge {
        nonce: String,
    },
    /// with the full state, or without it, when the sets and the events since
    /// the daemon's `resume` follow
    Welcome {
        epoch: String,
        seq: u64,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        state: Option<BTreeMap<String, Entry>>,
    },
    Set {
        seq: u64,
        key: String,
        value: Value,
        at: u64,
    },
    Event(Event),
    Message {
        id: String,
        from: String,
        #[serde(rename = "type")]
        kind: String,
        data: Value,
    },
    Status {
        id: String,
        status: Delivery,
    },
    Ping,
    Pong,
}

impl Down {
    /// the seq of a set or an event
    #[must_use]
    pub const fn seq(&self) -> Option<u64> {
        match self {
            Self::Set { seq, .. } | Self::Event(Event { seq, .. }) => Some(*seq),
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn wire_format() {
        let lines: Vec<String> = [
            serde_json::to_string(&Up::Set {
                key: "h/k".into(),
                value: json!({"a": 1}),
            }),
            serde_json::to_string(&Up::Ping),
            serde_json::to_string(&Down::Event(Event {
                seq: 3,
                at: 4,
                from: "h".into(),
                kind: "job.finished".into(),
                data: json!(null),
            })),
            serde_json::to_string(&Down::Welcome {
                epoch: "e".into(),
                seq: 1,
                state: None,
            }),
            serde_json::to_string(&Down::Status {
                id: "i".into(),
                status: Delivery::Delivered,
            }),
        ]
        .into_iter()
        .map(Result::unwrap)
        .collect();
        insta::assert_yaml_snapshot!(lines, @r#"
        - "{\"t\":\"set\",\"key\":\"h/k\",\"value\":{\"a\":1}}"
        - "{\"t\":\"ping\"}"
        - "{\"t\":\"event\",\"seq\":3,\"at\":4,\"from\":\"h\",\"type\":\"job.finished\",\"data\":null}"
        - "{\"t\":\"welcome\",\"epoch\":\"e\",\"seq\":1}"
        - "{\"t\":\"status\",\"id\":\"i\",\"status\":\"delivered\"}"
        "#);
        let back: Down = serde_json::from_str(&lines[2]).unwrap();
        assert_eq!(back.seq(), Some(3));
    }
}
