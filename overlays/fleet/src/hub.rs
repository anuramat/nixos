//! the hub, which every daemon connects to
//!
//! It holds the state, a ring buffer of the recent sets and events, and the
//! messages to deliver, in memory only, and forwards each daemon's write to
//! the others as one write.

use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, bail};
use serde_json::{Value, json};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc;
use tokio::task::JoinSet;

use crate::auth::{self, Keys};
use crate::config::Tuning;
use crate::proto::{Delivery, Down, Entry, Event, Resume, Up};
use crate::state::{ONLINE, State, owns};
use crate::wire::{self, Decoder, Encoder, WriteCmd};
use crate::{now_ms, now_s, random_hex};

/// host -> what to write to it, one write each
pub type Outbox = BTreeMap<String, Vec<Down>>;

fn push(out: &mut Outbox, host: &str, msg: Down) {
    out.entry(host.to_owned()).or_default().push(msg);
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Queued {
    id: String,
    from: String,
    kind: String,
    data: Value,
    /// ms since the epoch
    expires: u64,
}

impl Queued {
    fn message(&self) -> Down {
        Down::Message {
            id: self.id.clone(),
            from: self.from.clone(),
            kind: self.kind.clone(),
            data: self.data.clone(),
        }
    }
}

/// the hub's logic, without the I/O: each call returns, or adds to, the
/// writes it makes
pub struct HubCore {
    epoch: String,
    seq: u64,
    state: State,
    ring: VecDeque<Down>,
    ring_cap: usize,
    queue_cap: usize,
    hosts: BTreeSet<String>,
    /// host -> since
    online: BTreeMap<String, u64>,
    /// host -> the messages to it that it hasn't acked
    queues: BTreeMap<String, VecDeque<Queued>>,
}

impl HubCore {
    #[must_use]
    pub fn new(epoch: String, hosts: impl IntoIterator<Item = String>, tuning: &Tuning) -> Self {
        Self {
            epoch,
            seq: 0,
            state: State::new(),
            ring: VecDeque::new(),
            ring_cap: tuning.ring,
            queue_cap: tuning.queue,
            hosts: hosts.into_iter().collect(),
            online: BTreeMap::new(),
            queues: BTreeMap::new(),
        }
    }

    #[must_use]
    pub const fn state(&self) -> &State {
        &self.state
    }

    fn record(&mut self, msg: Down) {
        self.ring.push_back(msg);
        while self.ring.len() > self.ring_cap {
            self.ring.pop_front();
        }
    }

    /// to every online host but `except`
    fn broadcast(&self, msg: &Down, except: Option<&str>, out: &mut Outbox) {
        for host in self.online.keys().filter(|h| Some(h.as_str()) != except) {
            push(out, host, msg.clone());
        }
    }

    /// sets `key`, if that changes it, and tells every online host but
    /// `except`
    fn set(&mut self, key: &str, value: Value, except: Option<&str>, out: &mut Outbox) {
        let changed = if value.is_null() {
            self.state.remove(key).is_some()
        } else if self.state.get(key).is_some_and(|e| e.value == value) {
            false
        } else {
            self.state.insert(
                key.to_owned(),
                Entry {
                    value: value.clone(),
                    at: now_s(),
                },
            );
            true
        };
        if changed {
            self.seq += 1;
            let msg = Down::Set {
                seq: self.seq,
                key: key.to_owned(),
                value,
                at: now_s(),
            };
            self.broadcast(&msg, except, out);
            self.record(msg);
        }
    }

    fn set_online(&mut self, except: Option<&str>, out: &mut Outbox) {
        let value: serde_json::Map<String, Value> = self
            .online
            .iter()
            .map(|(h, since)| (h.clone(), json!({ "since": since })))
            .collect();
        let value = if value.is_empty() {
            Value::Null
        } else {
            Value::Object(value)
        };
        self.set(ONLINE, value, except, out);
    }

    /// a host connected: its `keys` replace what the hub has of its own, it
    /// gets the welcome, then whatever was queued for it
    pub fn connect(
        &mut self,
        host: &str,
        resume: Option<&Resume>,
        keys: BTreeMap<String, Value>,
        now: u64,
    ) -> Outbox {
        let mut out = Outbox::new();
        let gone: Vec<String> = self
            .state
            .keys()
            .filter(|k| owns(host, k) && !keys.contains_key(*k))
            .cloned()
            .collect();
        for key in gone {
            self.set(&key, Value::Null, Some(host), &mut out);
        }
        for (key, value) in keys {
            if owns(host, &key) {
                self.set(&key, value, Some(host), &mut out);
            }
        }
        if !self.online.contains_key(host) {
            self.online.insert(host.to_owned(), now / 1000);
            self.set_online(Some(host), &mut out);
        }
        // the ring has every seq after the one before its first
        let first = self
            .ring
            .front()
            .and_then(Down::seq)
            .unwrap_or(self.seq + 1);
        let welcome = match resume {
            Some(r) if r.epoch == self.epoch && r.seq + 1 >= first && r.seq <= self.seq => {
                let mut msgs = vec![Down::Welcome {
                    epoch: self.epoch.clone(),
                    seq: self.seq,
                    state: None,
                }];
                msgs.extend(
                    self.ring
                        .iter()
                        .filter(|m| m.seq().is_some_and(|s| s > r.seq))
                        .cloned(),
                );
                msgs
            }
            _ => vec![Down::Welcome {
                epoch: self.epoch.clone(),
                seq: self.seq,
                state: Some(self.state.clone()),
            }],
        };
        let mine = out.entry(host.to_owned()).or_default();
        *mine = welcome;
        mine.extend(
            self.queues
                .get(host)
                .into_iter()
                .flatten()
                .map(Queued::message),
        );
        out
    }

    /// a host's connection is gone: it goes offline, and keeps its keys
    pub fn disconnect(&mut self, host: &str) -> Outbox {
        let mut out = Outbox::new();
        if self.online.remove(host).is_some() {
            self.set_online(None, &mut out);
        }
        out
    }

    /// a message from `host`
    pub fn handle(&mut self, host: &str, msg: Up, now: u64, out: &mut Outbox) {
        match msg {
            Up::Set { key, value } => {
                if owns(host, &key) {
                    self.set(&key, value, Some(host), out);
                } else {
                    eprintln!("fleet hub: {host} may not set {key}");
                }
            }
            Up::Emit { kind, data } => {
                self.seq += 1;
                let msg = Down::Event(Event {
                    seq: self.seq,
                    at: now / 1000,
                    from: host.to_owned(),
                    kind,
                    data,
                });
                self.broadcast(&msg, None, out);
                self.record(msg);
            }
            Up::Send {
                id,
                to,
                kind,
                data,
                ttl,
            } => self.send(host, id, &to, kind, data, now + ttl * 1000, out),
            Up::Ack { id, ok } => {
                let queue = self.queues.entry(host.to_owned()).or_default();
                if let Some(q) = queue
                    .iter()
                    .position(|q| q.id == id)
                    .and_then(|i| queue.remove(i))
                {
                    let status = if ok {
                        Delivery::Delivered
                    } else {
                        Delivery::Refused
                    };
                    self.status(&q.from, id, status, out);
                }
            }
            Up::Hello { .. } | Up::Ping | Up::Pong | Up::Bye => {}
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn send(
        &mut self,
        from: &str,
        id: String,
        to: &str,
        kind: String,
        data: Value,
        expires: u64,
        out: &mut Outbox,
    ) {
        if !self.hosts.contains(to) {
            return self.status(from, id, Delivery::Refused, out);
        }
        let queue = self.queues.entry(to.to_owned()).or_default();
        if queue.iter().any(|q| q.id == id) {
            // sent again after a reconnect
            return;
        }
        if queue.len() >= self.queue_cap {
            eprintln!("fleet hub: the queue of {to} is full, refusing {id}");
            return self.status(from, id, Delivery::Refused, out);
        }
        let q = Queued {
            id: id.clone(),
            from: from.to_owned(),
            kind,
            data,
            expires,
        };
        if self.online.contains_key(to) {
            push(out, to, q.message());
            queue.push_back(q);
        } else {
            queue.push_back(q);
            self.status(from, id, Delivery::Queued, out);
        }
    }

    fn status(&self, to: &str, id: String, status: Delivery, out: &mut Outbox) {
        if self.online.contains_key(to) {
            push(out, to, Down::Status { id, status });
        }
    }

    /// drops the messages whose ttl has passed, telling their senders
    pub fn expire(&mut self, now: u64) -> Outbox {
        let mut out = Outbox::new();
        let mut expired = Vec::new();
        for queue in self.queues.values_mut() {
            queue.retain(|q| {
                let keep = q.expires > now;
                if !keep {
                    expired.push((q.from.clone(), q.id.clone()));
                }
                keep
            });
        }
        for (from, id) in expired {
            self.status(&from, id, Delivery::Expired, &mut out);
        }
        out
    }
}

enum HubEv {
    Hello {
        host: String,
        conn: u64,
        resume: Option<Resume>,
        keys: BTreeMap<String, Value>,
        writer: mpsc::UnboundedSender<WriteCmd<Down>>,
    },
    /// what one read from a daemon brought
    Batch {
        host: String,
        conn: u64,
        msgs: Vec<Up>,
    },
    Gone {
        host: String,
        conn: u64,
    },
}

/// serves the daemons on `listener` until dropped
///
/// # Errors
/// if accepting fails
pub async fn run(listener: TcpListener, keys: Keys, tuning: Tuning) -> anyhow::Result<()> {
    let (tx, mut rx) = mpsc::unbounded_channel();
    let mut tasks = JoinSet::new();
    let mut core = HubCore::new(random_hex(8), keys.keys().cloned(), &tuning);
    let keys = Arc::new(keys);
    let mut conns: HashMap<String, (u64, mpsc::UnboundedSender<WriteCmd<Down>>)> = HashMap::new();
    let mut next = 0;
    let mut expiry = tokio::time::interval(Duration::from_millis(tuning.tick_ms.min(1000)));
    let deliver = |out: Outbox, conns: &HashMap<String, (u64, _)>| {
        for (host, msgs) in out {
            if let Some((_, w)) = conns.get(&host) {
                let w: &mpsc::UnboundedSender<WriteCmd<Down>> = w;
                w.send(WriteCmd::of(msgs)).ok();
            }
        }
    };
    loop {
        tokio::select! {
            accepted = listener.accept() => {
                let (stream, addr) = accepted?;
                next += 1;
                tasks.spawn(connection(stream, addr, next, keys.clone(), tx.clone(), tuning));
            }
            Some(ev) = rx.recv() => match ev {
                HubEv::Hello { host, conn, resume, keys, writer } => {
                    if let Some((_, old)) = conns.insert(host.clone(), (conn, writer)) {
                        eprintln!("fleet hub: {host} connected again, dropping its old connection");
                        old.send(WriteCmd { msgs: vec![], done: None, close: true }).ok();
                    }
                    deliver(core.connect(&host, resume.as_ref(), keys, now_ms()), &conns);
                }
                HubEv::Batch { host, conn, msgs } => {
                    if conns.get(&host).is_some_and(|(c, _)| *c == conn) {
                        let mut out = Outbox::new();
                        for msg in msgs {
                            core.handle(&host, msg, now_ms(), &mut out);
                        }
                        deliver(out, &conns);
                    }
                }
                HubEv::Gone { host, conn } => {
                    if conns.get(&host).is_some_and(|(c, _)| *c == conn) {
                        conns.remove(&host);
                        eprintln!("fleet hub: {host} is offline");
                        deliver(core.disconnect(&host), &conns);
                    }
                }
            },
            _ = expiry.tick() => deliver(core.expire(now_ms()), &conns),
            Some(_) = tasks.join_next() => {}
        }
    }
}

async fn connection(
    stream: TcpStream,
    addr: SocketAddr,
    conn: u64,
    keys: Arc<Keys>,
    tx: mpsc::UnboundedSender<HubEv>,
    tuning: Tuning,
) {
    if let Err(e) = serve(stream, conn, &keys, &tx, tuning).await {
        eprintln!("fleet hub: {addr}: {e:#}");
    }
}

async fn serve(
    stream: TcpStream,
    conn: u64,
    keys: &Keys,
    tx: &mpsc::UnboundedSender<HubEv>,
    tuning: Tuning,
) -> anyhow::Result<()> {
    stream.set_nodelay(true)?;
    let (mut r, mut w) = stream.into_split();
    let (mut enc, mut dec) = (Encoder::default(), Decoder::default());
    let nonce = random_hex(32);
    let challenge = serde_json::to_string(&Down::Challenge {
        nonce: nonce.clone(),
    })?;
    tokio::io::AsyncWriteExt::write_all(&mut w, &enc.encode(&[challenge])).await?;
    let lines = tokio::time::timeout(Duration::from_secs(10), wire::read_lines(&mut r, &mut dec))
        .await
        .context("no hello")??
        .context("closed before the hello")?;
    let mut msgs = lines
        .iter()
        .map(|l| wire::parse::<Up>(l))
        .collect::<Result<VecDeque<_>, _>>()?;
    let Some(Up::Hello {
        host,
        signature,
        resume,
        keys: own,
    }) = msgs.pop_front()
    else {
        bail!("expected a hello");
    };
    let Some(public) = keys.get(&host) else {
        bail!("unknown host {host}");
    };
    if !auth::verify(public, &host, &nonce, &signature) {
        bail!("{host}: bad signature");
    }
    eprintln!("fleet hub: {host} is online");
    let (wtx, wrx) = mpsc::unbounded_channel();
    let writer = tokio::spawn(wire::writer(
        w,
        enc,
        wrx,
        tuning.hub_ping(),
        || Down::Ping,
        None,
    ));
    // the writer goes with the connection
    let _writer = AbortOnDrop(writer);
    tx.send(HubEv::Hello {
        host: host.clone(),
        conn,
        resume,
        keys: own,
        writer: wtx.clone(),
    })?;
    let result = read(&mut r, &mut dec, msgs, &host, conn, tx, &wtx, tuning).await;
    tx.send(HubEv::Gone { host, conn })?;
    result
}

#[allow(clippy::too_many_arguments)]
async fn read(
    r: &mut (impl tokio::io::AsyncRead + Unpin),
    dec: &mut Decoder,
    mut first: VecDeque<Up>,
    host: &str,
    conn: u64,
    tx: &mpsc::UnboundedSender<HubEv>,
    wtx: &mpsc::UnboundedSender<WriteCmd<Down>>,
    tuning: Tuning,
) -> anyhow::Result<()> {
    loop {
        let msgs: Vec<Up> = if first.is_empty() {
            let Some(lines) = tokio::time::timeout(tuning.drop_after(), wire::read_lines(r, dec))
                .await
                .context("silent for too long")??
            else {
                return Ok(());
            };
            lines
                .iter()
                .map(|l| wire::parse(l))
                .collect::<Result<_, _>>()?
        } else {
            std::mem::take(&mut first).into()
        };
        let mut batch = Vec::new();
        let mut bye = false;
        for msg in msgs {
            match msg {
                Up::Ping => {
                    wtx.send(WriteCmd::of(vec![Down::Pong])).ok();
                }
                Up::Pong => {}
                Up::Bye => bye = true,
                msg => batch.push(msg),
            }
        }
        if !batch.is_empty() {
            tx.send(HubEv::Batch {
                host: host.to_owned(),
                conn,
                msgs: batch,
            })?;
        }
        if bye {
            return Ok(());
        }
    }
}

/// aborts the task when dropped
pub struct AbortOnDrop<T>(pub tokio::task::JoinHandle<T>);

impl<T> Drop for AbortOnDrop<T> {
    fn drop(&mut self) {
        self.0.abort();
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn core(ring: usize, queue: usize) -> HubCore {
        let tuning = Tuning {
            ring,
            queue,
            ..Tuning::default()
        };
        HubCore::new("E".into(), ["a", "b", "c"].map(String::from), &tuning)
    }

    fn keys(pairs: &[(&str, Value)]) -> BTreeMap<String, Value> {
        pairs
            .iter()
            .map(|(k, v)| ((*k).to_owned(), v.clone()))
            .collect()
    }

    /// the outbox, with the times redacted
    fn show(out: &impl serde::Serialize) -> Value {
        let mut v = serde_json::to_value(out).unwrap();
        redact(&mut v);
        v
    }

    fn redact(v: &mut Value) {
        match v {
            Value::Object(o) => {
                for (k, v) in o.iter_mut() {
                    if k == "at" || k == "since" {
                        *v = json!("<time>");
                    } else {
                        redact(v);
                    }
                }
            }
            Value::Array(a) => a.iter_mut().for_each(redact),
            _ => {}
        }
    }

    fn set(core: &mut HubCore, host: &str, key: &str, value: Value) -> Outbox {
        let mut out = Outbox::new();
        core.handle(
            host,
            Up::Set {
                key: key.into(),
                value,
            },
            0,
            &mut out,
        );
        out
    }

    #[test]
    fn connect_and_replicate() {
        let mut c = core(16, 4);
        let a = c.connect(
            "a",
            None,
            keys(&[("a/x", json!(1)), ("b/x", json!("not a's"))]),
            1000,
        );
        let b = c.connect("b", None, keys(&[]), 2000);
        // a's sets go to b only; equal ones and others' keys are dropped
        let sets = [
            set(&mut c, "a", "a/x", json!(2)),
            set(&mut c, "a", "a/x", json!(2)),
            set(&mut c, "a", "b/x", json!(3)),
            set(&mut c, "a", "a/x", Value::Null),
        ];
        insta::assert_yaml_snapshot!((show(&a), show(&b), sets.iter().map(show).collect::<Vec<_>>()), @r#"
        - a:
            - epoch: E
              seq: 2
              state:
                a/x:
                  at: "<time>"
                  value: 1
                fleet/online:
                  at: "<time>"
                  value:
                    a:
                      since: "<time>"
              t: welcome
        - a:
            - at: "<time>"
              key: fleet/online
              seq: 3
              t: set
              value:
                a:
                  since: "<time>"
                b:
                  since: "<time>"
          b:
            - epoch: E
              seq: 3
              state:
                a/x:
                  at: "<time>"
                  value: 1
                fleet/online:
                  at: "<time>"
                  value:
                    a:
                      since: "<time>"
                    b:
                      since: "<time>"
              t: welcome
        - - b:
              - at: "<time>"
                key: a/x
                seq: 4
                t: set
                value: 2
          - {}
          - {}
          - b:
              - at: "<time>"
                key: a/x
                seq: 5
                t: set
                value: ~
        "#);
    }

    #[test]
    fn keys_survive_a_disconnect_and_hello_is_authoritative() {
        let mut c = core(16, 4);
        c.connect("a", None, keys(&[("a/x", json!(1)), ("a/y", json!(1))]), 0);
        c.connect("b", None, keys(&[]), 0);
        let gone = c.disconnect("a");
        assert!(c.state().contains_key("a/x"));
        // a comes back without y, and with z
        let back = c.connect("a", None, keys(&[("a/x", json!(1)), ("a/z", json!(2))]), 0);
        insta::assert_yaml_snapshot!((show(&gone), show(&back["b"])), @r#"
        - b:
            - at: "<time>"
              key: fleet/online
              seq: 5
              t: set
              value:
                b:
                  since: "<time>"
        - - at: "<time>"
            key: a/y
            seq: 6
            t: set
            value: ~
          - at: "<time>"
            key: a/z
            seq: 7
            t: set
            value: 2
          - at: "<time>"
            key: fleet/online
            seq: 8
            t: set
            value:
              a:
                since: "<time>"
              b:
                since: "<time>"
        "#);
    }

    #[test]
    fn resume_or_full_state() {
        let mut c = core(3, 4);
        c.connect("a", None, keys(&[]), 0);
        let Some(Down::Welcome { epoch, seq, .. }) =
            c.connect("b", None, keys(&[]), 0)["b"].first().cloned()
        else {
            panic!("no welcome")
        };
        c.disconnect("b");
        set(&mut c, "a", "a/x", json!(1));
        // within the ring: the sets since
        let resume = Resume { epoch, seq };
        let resumed = c.connect("b", Some(&resume), keys(&[]), 0);
        c.disconnect("b");
        for i in 0..5 {
            set(&mut c, "a", "a/x", json!(i + 10));
        }
        // past the ring: the full state
        let full = c.connect("b", Some(&resume), keys(&[]), 0);
        // another epoch: the full state
        let other = c.connect(
            "c",
            Some(&Resume {
                epoch: "F".into(),
                seq: 100,
            }),
            keys(&[]),
            0,
        );
        let kinds = |out: &Outbox, host: &str| -> Vec<String> {
            out[host]
                .iter()
                .map(|m| match m {
                    Down::Welcome { state, .. } => format!("welcome, full: {}", state.is_some()),
                    Down::Set { key, seq, .. } => format!("set {key} {seq}"),
                    m => format!("{m:?}"),
                })
                .collect()
        };
        insta::assert_yaml_snapshot!((kinds(&resumed, "b"), kinds(&full, "b"), kinds(&other, "c")), @r#"
        - - "welcome, full: false"
          - set fleet/online 3
          - set a/x 4
          - set fleet/online 5
        - - "welcome, full: true"
        - - "welcome, full: true"
        "#);
    }

    fn send(c: &mut HubCore, from: &str, id: &str, to: &str, ttl: u64, now: u64) -> Outbox {
        let mut out = Outbox::new();
        c.handle(
            from,
            Up::Send {
                id: id.into(),
                to: to.into(),
                kind: "k".into(),
                data: json!(id),
                ttl,
            },
            now,
            &mut out,
        );
        out
    }

    fn ack(c: &mut HubCore, host: &str, id: &str, ok: bool) -> Outbox {
        let mut out = Outbox::new();
        c.handle(host, Up::Ack { id: id.into(), ok }, 0, &mut out);
        out
    }

    #[test]
    fn messages() {
        let mut c = core(16, 2);
        c.connect("a", None, keys(&[]), 0);
        c.connect("b", None, keys(&[]), 0);
        let steps = [
            // online: straight to b, a hears nothing yet
            send(&mut c, "a", "1", "b", 10, 0),
            ack(&mut c, "b", "1", true),
            send(&mut c, "a", "2", "b", 10, 0),
            ack(&mut c, "b", "2", false),
            // an ack of nothing
            ack(&mut c, "b", "2", true),
            // unknown host
            send(&mut c, "a", "3", "x", 10, 0),
            // offline: queued, at most 2
            send(&mut c, "a", "4", "c", 1, 0),
            send(&mut c, "a", "5", "c", 10, 0),
            send(&mut c, "a", "6", "c", 10, 0),
            // a repeat of a queued one, after a reconnect, is ignored
            send(&mut c, "a", "5", "c", 10, 0),
            // 4 expires
            c.expire(1500),
            // c comes online: 5, then acks it
            c.connect("c", None, keys(&[]), 2000),
            ack(&mut c, "c", "5", true),
        ];
        let shown: Vec<Value> = steps
            .iter()
            .map(|out| {
                let mut v = show(out);
                // just the messages, not c's welcome
                if let Some(c) = v.get_mut("c").and_then(Value::as_array_mut) {
                    c.retain(|m| m["t"] == "message");
                }
                if let Some(a) = v.get_mut("a").and_then(Value::as_array_mut) {
                    a.retain(|m| m["t"] != "set");
                }
                v.as_object_mut()
                    .unwrap()
                    .retain(|_, m| m.as_array().is_none_or(|a| !a.is_empty()));
                v
            })
            .collect();
        insta::assert_yaml_snapshot!(shown, @r#"
        - b:
            - data: "1"
              from: a
              id: "1"
              t: message
              type: k
        - a:
            - id: "1"
              status: delivered
              t: status
        - b:
            - data: "2"
              from: a
              id: "2"
              t: message
              type: k
        - a:
            - id: "2"
              status: refused
              t: status
        - {}
        - a:
            - id: "3"
              status: refused
              t: status
        - a:
            - id: "4"
              status: queued
              t: status
        - a:
            - id: "5"
              status: queued
              t: status
        - a:
            - id: "6"
              status: refused
              t: status
        - {}
        - a:
            - id: "4"
              status: expired
              t: status
        - b:
            - at: "<time>"
              key: fleet/online
              seq: 3
              t: set
              value:
                a:
                  since: "<time>"
                b:
                  since: "<time>"
                c:
                  since: "<time>"
          c:
            - data: "5"
              from: a
              id: "5"
              t: message
              type: k
        - a:
            - id: "5"
              status: delivered
              t: status
        "#);
    }

    #[test]
    fn unacked_messages_are_sent_again_on_reconnect() {
        let mut c = core(16, 4);
        c.connect("a", None, keys(&[]), 0);
        c.connect("b", None, keys(&[]), 0);
        send(&mut c, "a", "1", "b", 10, 0);
        c.disconnect("b");
        let again = c.connect("b", None, keys(&[]), 0);
        assert!(
            again["b"]
                .iter()
                .any(|m| matches!(m, Down::Message { id, .. } if id == "1"))
        );
    }

    #[test]
    fn events_go_to_everyone() {
        let mut c = core(16, 4);
        c.connect("a", None, keys(&[]), 0);
        c.connect("b", None, keys(&[]), 0);
        let mut out = Outbox::new();
        c.handle(
            "a",
            Up::Emit {
                kind: "job.finished".into(),
                data: json!({"name": "x"}),
            },
            5000,
            &mut out,
        );
        insta::assert_yaml_snapshot!(show(&out), @r#"
        a:
          - at: "<time>"
            data:
              name: x
            from: a
            seq: 3
            t: event
            type: job.finished
        b:
          - at: "<time>"
            data:
              name: x
            from: a
            seq: 3
            t: event
            type: job.finished
        "#);
    }
}
