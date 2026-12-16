//! the daemon's configuration, and the tunables shared with the hub

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::time::Duration;

use anyhow::{Context, bail};
use serde::Deserialize;

#[derive(Deserialize, Debug, Clone)]
#[serde(deny_unknown_fields)]
pub struct Config {
    /// this host's name
    pub host: String,
    /// the hub's HOST:PORT
    pub hub: String,
    /// an unencrypted OpenSSH ed25519 private key
    pub key: PathBuf,
    #[serde(default)]
    pub publishers: BTreeMap<String, Publisher>,
    /// message type -> command
    #[serde(default)]
    pub handlers: BTreeMap<String, String>,
    /// the local socket, by default `socket_path()`
    #[serde(default)]
    pub socket: Option<PathBuf>,
    /// where the keys set through the CLI are kept across restarts, by
    /// default `$XDG_RUNTIME_DIR/fleet.keys.json`
    #[serde(default)]
    pub keys_file: Option<PathBuf>,
    /// whether to go offline before a suspend, with a logind inhibitor
    #[serde(default = "yes")]
    pub logind: bool,
    #[serde(default)]
    pub tuning: Tuning,
}

const fn yes() -> bool {
    true
}

#[derive(Deserialize, Debug, Clone)]
#[serde(deny_unknown_fields)]
pub struct Publisher {
    pub command: String,
    /// seconds, a multiple of 5: the whole output every INTERVAL seconds;
    /// without one, a long-running command, each line a new value
    #[serde(default)]
    pub interval: Option<u64>,
    /// sends the changes at once instead of on the next tick
    #[serde(default)]
    pub urgent: bool,
}

/// the timings and limits; the defaults are the real ones, the tests shrink
/// them
#[derive(Deserialize, Debug, Clone, Copy)]
#[serde(default, deny_unknown_fields)]
pub struct Tuning {
    /// the shared tick of the publishers and the batches
    pub tick_ms: u64,
    /// a daemon that has written nothing for this long pings (the hub, after
    /// half as long again, so that the daemon's ping comes first)
    pub ping_ms: u64,
    /// a connection that has read nothing for this long is dropped
    pub drop_ms: u64,
    pub backoff_min_ms: u64,
    pub backoff_max_ms: u64,
    pub handler_timeout_ms: u64,
    /// the hub's ring buffer of sets and events, for resuming
    pub ring: usize,
    /// the messages the hub queues per host
    pub queue: usize,
}

impl Default for Tuning {
    fn default() -> Self {
        Self {
            tick_ms: 5000,
            ping_ms: 20_000,
            drop_ms: 60_000,
            backoff_min_ms: 1000,
            backoff_max_ms: 30_000,
            handler_timeout_ms: 60_000,
            ring: 1024,
            queue: 256,
        }
    }
}

impl Tuning {
    #[must_use]
    pub const fn tick(&self) -> Duration {
        Duration::from_millis(self.tick_ms)
    }
    #[must_use]
    pub const fn ping(&self) -> Duration {
        Duration::from_millis(self.ping_ms)
    }
    #[must_use]
    pub const fn hub_ping(&self) -> Duration {
        Duration::from_millis(self.ping_ms * 3 / 2)
    }
    #[must_use]
    pub const fn drop_after(&self) -> Duration {
        Duration::from_millis(self.drop_ms)
    }
}

/// the seconds of a tick, which publishers' intervals are multiples of
pub const TICK_S: u64 = 5;

impl Config {
    /// reads and checks it
    ///
    /// # Errors
    /// if it can't be read, or is invalid
    pub fn load(path: &std::path::Path) -> anyhow::Result<Self> {
        let text =
            std::fs::read_to_string(path).with_context(|| format!("reading {}", path.display()))?;
        let config: Self =
            serde_json::from_str(&text).with_context(|| format!("parsing {}", path.display()))?;
        config.check()?;
        Ok(config)
    }

    /// # Errors
    /// if it's invalid
    pub fn check(&self) -> anyhow::Result<()> {
        if self.host.is_empty() || self.host.contains('/') || self.host == "fleet" {
            bail!("bad host name: {:?}", self.host);
        }
        for (name, p) in &self.publishers {
            if name.is_empty() {
                bail!("a publisher without a name");
            }
            if let Some(i) = p.interval
                && (i == 0 || i % TICK_S != 0)
            {
                bail!("publisher {name}: the interval, {i}, isn't a multiple of {TICK_S}");
            }
        }
        Ok(())
    }

    /// # Errors
    /// without `XDG_RUNTIME_DIR`
    pub fn socket(&self) -> anyhow::Result<PathBuf> {
        self.socket.clone().map_or_else(socket_path, Ok)
    }

    /// # Errors
    /// without `XDG_RUNTIME_DIR`
    pub fn keys_file(&self) -> anyhow::Result<PathBuf> {
        self.keys_file
            .clone()
            .map_or_else(|| Ok(runtime_dir()?.join("fleet.keys.json")), Ok)
    }
}

fn runtime_dir() -> anyhow::Result<PathBuf> {
    std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .context("XDG_RUNTIME_DIR isn't set")
}

/// the daemon's local socket: `$FLEET_SOCKET`, else
/// `$XDG_RUNTIME_DIR/fleet.sock`
///
/// # Errors
/// with neither set
pub fn socket_path() -> anyhow::Result<PathBuf> {
    std::env::var_os("FLEET_SOCKET").map_or_else(
        || Ok(runtime_dir()?.join("fleet.sock")),
        |s| Ok(PathBuf::from(s)),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(json: &str) -> anyhow::Result<Config> {
        let c: Config = serde_json::from_str(json)?;
        c.check()?;
        Ok(c)
    }

    #[test]
    fn checks() {
        let ok = parse(
            r#"{"host": "a", "hub": "h:1", "key": "/k",
                "publishers": {"p": {"command": "x", "interval": 10, "urgent": true}, "q": {"command": "y", "interval": null}},
                "handlers": {"notification": "z"}}"#,
        );
        assert!(ok.is_ok(), "{ok:?}");
        let errors: Vec<String> = [
            r#"{"host": "a", "hub": "h:1", "key": "/k", "publishers": {"p": {"command": "x", "interval": 7}}}"#,
            r#"{"host": "a", "hub": "h:1", "key": "/k", "publishers": {"p": {"command": "x", "interval": 0}}}"#,
            r#"{"host": "a/b", "hub": "h:1", "key": "/k"}"#,
            r#"{"host": "a", "hub": "h:1", "key": "/k", "typo": 1}"#,
        ]
        .iter()
        .map(|j| format!("{:#}", parse(j).unwrap_err()))
        .collect();
        insta::assert_yaml_snapshot!(errors, @r#"
        - "publisher p: the interval, 7, isn't a multiple of 5"
        - "publisher p: the interval, 0, isn't a multiple of 5"
        - "bad host name: \"a/b\""
        - "unknown field `typo`, expected one of `host`, `hub`, `key`, `publishers`, `handlers`, `socket`, `keys_file`, `logind`, `tuning` at line 1 column 47"
        "#);
    }
}
