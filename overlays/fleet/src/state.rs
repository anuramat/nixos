//! the replicated state: retained values under `HOST/NAME` keys, plus the
//! hub's `fleet/online`

use std::collections::{BTreeMap, BTreeSet};

use serde_json::Value;

use crate::proto::Entry;

pub type State = BTreeMap<String, Entry>;

/// `{HOST: {since}}`: the hosts whose connection to the hub is up
pub const ONLINE: &str = "fleet/online";

/// whether `host` may write `key`: only its own, `HOST/NAME`
#[must_use]
pub fn owns(host: &str, key: &str) -> bool {
    host != "fleet"
        && !host.is_empty()
        && key
            .split_once('/')
            .is_some_and(|(h, name)| h == host && !name.is_empty())
}

/// the hosts in a `fleet/online` value
#[must_use]
pub fn online_hosts(online: &Value) -> BTreeSet<String> {
    online
        .as_object()
        .map(|o| o.keys().cloned().collect())
        .unwrap_or_default()
}

/// the host the user is at: among the online hosts whose `presence` is
/// unlocked and not away, an active one over an idle one, then the latest
/// `since` (the name breaks ties, to be the same on every host)
#[must_use]
pub fn active(state: &State, online: &BTreeSet<String>) -> Option<String> {
    online
        .iter()
        .filter_map(|host| {
            let presence = &state.get(&format!("{host}/presence"))?.value;
            let kind = presence.get("state")?.as_str()?;
            let locked = presence
                .get("locked")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            if locked || !matches!(kind, "active" | "idle") {
                return None;
            }
            let since = presence.get("since").and_then(Value::as_u64).unwrap_or(0);
            Some((kind == "active", since, host))
        })
        .max()
        .map(|(_, _, host)| host.clone())
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn state(presences: &[(&str, Value)]) -> State {
        presences
            .iter()
            .map(|(h, p)| {
                (
                    format!("{h}/presence"),
                    Entry {
                        value: p.clone(),
                        at: 0,
                    },
                )
            })
            .collect()
    }

    fn online(hosts: &[&str]) -> BTreeSet<String> {
        hosts.iter().map(ToString::to_string).collect()
    }

    #[test]
    fn active_host() {
        let p = |state: &str, locked: bool, since: u64| json!({"state": state, "locked": locked, "since": since});
        let s = state(&[
            ("a", p("active", false, 10)),
            ("b", p("active", false, 20)),
            ("c", p("idle", false, 30)),
            ("d", p("active", true, 40)),
            ("e", p("away", false, 50)),
            ("f", json!({"state": "active"})),
        ]);
        let cases = [
            // the latest active one
            active(&s, &online(&["a", "b", "c"])),
            // offline ones don't count
            active(&s, &online(&["a", "c"])),
            // active beats a later idle
            active(&s, &online(&["a", "c", "d", "e"])),
            // idle beats locked and away
            active(&s, &online(&["c", "d", "e"])),
            // locked or away: nobody
            active(&s, &online(&["d", "e"])),
            // no presence: nobody
            active(&s, &online(&["x"])),
            // a presence without `locked` and `since` counts as unlocked, since 0
            active(&s, &online(&["f", "c"])),
        ];
        insta::assert_yaml_snapshot!(cases, @r#"
        - b
        - a
        - a
        - c
        - ~
        - ~
        - f
        "#);
    }

    #[test]
    fn ownership() {
        let cases = [
            owns("a", "a/x"),
            owns("a", "a/x/y"),
            owns("a", "b/x"),
            owns("a", "a/"),
            owns("a", "a"),
            owns("fleet", "fleet/online"),
            owns("", "/x"),
        ];
        similar_asserts::assert_eq!(cases, [true, true, false, false, false, false, false]);
    }

    #[test]
    fn online_value() {
        similar_asserts::assert_eq!(
            online_hosts(&json!({"a": {"since": 1}, "b": {"since": 2}})),
            online(&["a", "b"])
        );
        similar_asserts::assert_eq!(online_hosts(&json!(null)), online(&[]));
    }
}
