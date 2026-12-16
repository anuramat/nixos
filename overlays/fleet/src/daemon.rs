//! the daemon: holds this host's connection to the hub and a replica of the
//! fleet's state, runs the publishers and the handlers, and serves the local
//! socket

use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, bail};
use serde_json::{Value, json};
use ssh_key::PrivateKey;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpStream, UnixListener, UnixStream};
use tokio::process::Command;
use tokio::sync::{broadcast, mpsc, oneshot, watch};
use tokio::task::JoinSet;

use crate::config::{Config, Tuning};
use crate::glob::matches_opt;
use crate::hub::AbortOnDrop;
use crate::local::{Request, default_ttl};
use crate::proto::{Delivery, Down, Entry, Resume, Up};
use crate::state::{ONLINE, State, active, online_hosts, owns};
use crate::wire::{self, Decoder, Encoder, WriteCmd};
use crate::{auth, now_s, publish, random_hex, sleep};

/// the events of the daemon's state machine
pub enum Ev {
    /// a request on the local socket, and where its answer's lines go
    Request(Request, mpsc::UnboundedSender<String>),
    Publish {
        name: String,
        value: Value,
        urgent: bool,
        cli: bool,
    },
    /// the tick: the batch goes out
    Flush,
    /// the connection asks for the hello's keys and resume point
    Hello(oneshot::Sender<(BTreeMap<String, Value>, Option<Resume>)>),
    Connected {
        conn: u64,
        epoch: String,
        seq: u64,
        state: Option<State>,
        /// what came with the welcome
        rest: Vec<Down>,
        writer: mpsc::UnboundedSender<WriteCmd<Up>>,
    },
    /// what one read from the hub brought
    Received {
        conn: u64,
        msgs: Vec<Down>,
    },
    Disconnected {
        conn: u64,
        error: Option<String>,
    },
    HandlerDone {
        id: String,
        ok: bool,
    },
    /// a suspend starts (or ends); `done` once the bye is out
    Sleep {
        start: bool,
        done: oneshot::Sender<()>,
    },
}

/// the ids of the recent messages, with their handler's result (None while
/// it runs), so that a message delivered again isn't handled again
pub struct Seen {
    cap: usize,
    results: HashMap<String, Option<bool>>,
    order: VecDeque<String>,
}

impl Seen {
    #[must_use]
    pub fn new(cap: usize) -> Self {
        Self {
            cap,
            results: HashMap::new(),
            order: VecDeque::new(),
        }
    }

    #[must_use]
    pub fn get(&self, id: &str) -> Option<Option<bool>> {
        self.results.get(id).copied()
    }

    pub fn insert(&mut self, id: String, result: Option<bool>) {
        if !self.results.contains_key(&id) {
            self.order.push_back(id.clone());
        }
        self.results.insert(id, result);
        while self.order.len() > self.cap {
            if let Some(old) = self.order.pop_front() {
                self.results.remove(&old);
            }
        }
    }
}

/// the emits, sends and acks kept while cut off from the hub
const MAX_PENDING: usize = 4096;

struct Conn {
    id: u64,
    writer: mpsc::UnboundedSender<WriteCmd<Up>>,
    since: u64,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Origin {
    Cli,
    Publisher,
}

type Subscribers = Vec<(Option<String>, mpsc::UnboundedSender<String>)>;

struct Daemon {
    host: String,
    hub: String,
    handlers: BTreeMap<String, String>,
    tuning: Tuning,
    keys_file: PathBuf,
    tx: mpsc::UnboundedSender<Ev>,
    replica: State,
    /// this host's keys, `HOST/NAME`
    own: BTreeMap<String, Value>,
    /// the ones set through the CLI, kept in `keys_file`
    cli_keys: BTreeSet<String>,
    conn: Option<Conn>,
    resume: Option<Resume>,
    pending_sets: BTreeMap<String, Value>,
    pending: VecDeque<Up>,
    watchers: Subscribers,
    events: Subscribers,
    /// message id -> where its statuses go
    waiters: HashMap<String, mpsc::UnboundedSender<String>>,
    seen: Seen,
    handler_tasks: JoinSet<()>,
    error: Option<String>,
    suspended: watch::Sender<bool>,
    debug: broadcast::Sender<String>,
    started: u64,
    disconnected_at: u64,
}

/// runs the daemon until dropped
///
/// # Errors
/// if the key or the socket can't be set up
pub async fn run(config: Config) -> anyhow::Result<()> {
    config.check()?;
    let key = PrivateKey::read_openssh_file(&config.key)
        .with_context(|| format!("reading the key {}", config.key.display()))?;
    let socket = config.socket()?;
    let keys_file = config.keys_file()?;
    let (tx, rx) = mpsc::unbounded_channel();
    let mut tasks = JoinSet::new();
    // a stale one from a previous run
    std::fs::remove_file(&socket).ok();
    let listener =
        UnixListener::bind(&socket).with_context(|| format!("binding {}", socket.display()))?;
    std::fs::set_permissions(&socket, std::fs::Permissions::from_mode(0o600))?;
    tasks.spawn(serve_local(listener, tx.clone()));
    tasks.spawn(publish::run(
        config.publishers.clone(),
        config.tuning,
        tx.clone(),
    ));
    if config.logind {
        tasks.spawn(sleep::watch(tx.clone()));
    }
    let (suspended, suspended_rx) = watch::channel(false);
    let debug = broadcast::channel(4096).0;
    tasks.spawn(connect_loop(
        Arc::new(config.clone()),
        key,
        tx.clone(),
        suspended_rx,
        debug.clone(),
    ));
    let now = now_s();
    let mut daemon = Daemon {
        host: config.host,
        hub: config.hub,
        handlers: config.handlers,
        tuning: config.tuning,
        keys_file,
        tx,
        replica: State::new(),
        own: BTreeMap::new(),
        cli_keys: BTreeSet::new(),
        conn: None,
        resume: None,
        pending_sets: BTreeMap::new(),
        pending: VecDeque::new(),
        watchers: Vec::new(),
        events: Vec::new(),
        waiters: HashMap::new(),
        seen: Seen::new(4096),
        handler_tasks: JoinSet::new(),
        error: None,
        suspended,
        debug,
        started: now,
        disconnected_at: now,
    };
    daemon.load();
    eprintln!("fleet: {} listening on {}", daemon.host, socket.display());
    let mut rx = rx;
    while let Some(ev) = rx.recv().await {
        daemon.handle(ev);
    }
    Ok(())
}

impl Daemon {
    fn handle(&mut self, ev: Ev) {
        match ev {
            Ev::Request(req, out) => self.request(req, out),
            Ev::Publish {
                name,
                value,
                urgent,
                cli,
            } => {
                let origin = if cli { Origin::Cli } else { Origin::Publisher };
                self.set_own(&name, value, urgent, origin);
            }
            Ev::Flush => {
                self.flush();
                while self.handler_tasks.try_join_next().is_some() {}
            }
            Ev::Hello(reply) => {
                // they're all in the hello
                self.pending_sets.clear();
                reply.send((self.own.clone(), self.resume.clone())).ok();
            }
            Ev::Connected {
                conn,
                epoch,
                seq,
                state,
                rest,
                writer,
            } => self.connected(conn, epoch, seq, state, rest, writer),
            Ev::Received { conn, msgs } => {
                if self.conn.as_ref().is_some_and(|c| c.id == conn) {
                    for msg in msgs {
                        self.receive(msg);
                    }
                }
            }
            Ev::Disconnected { conn, error } => self.disconnected(conn, error),
            Ev::HandlerDone { id, ok } => {
                self.seen.insert(id.clone(), Some(ok));
                self.queue(Up::Ack { id, ok });
                self.flush();
            }
            Ev::Sleep { start, done } => self.sleep(start, done),
        }
    }

    fn request(&mut self, req: Request, out: mpsc::UnboundedSender<String>) {
        let ok = || json!({"ok": true}).to_string();
        match req {
            Request::Get { pattern } => {
                out.send(self.snapshot(pattern.as_deref()).to_string()).ok();
            }
            Request::Watch { pattern } => {
                if out
                    .send(self.snapshot(pattern.as_deref()).to_string())
                    .is_ok()
                {
                    self.watchers.push((pattern, out));
                }
            }
            Request::Set { name, value, now } => {
                if name.is_empty() {
                    out.send(json!({"error": "an empty name"}).to_string()).ok();
                } else {
                    self.set_own(&name, value, now, Origin::Cli);
                    out.send(ok()).ok();
                }
            }
            Request::Emit { kind, data } => {
                self.queue(Up::Emit { kind, data });
                out.send(ok()).ok();
            }
            Request::Events { pattern } => self.events.push((pattern, out)),
            Request::Send {
                to,
                kind,
                data,
                ttl,
            } => {
                let id = format!("{}-{}", self.host, random_hex(8));
                let ttl = ttl.unwrap_or_else(|| default_ttl(&kind));
                let status = if self.conn.is_some() {
                    Delivery::Pending
                } else {
                    Delivery::Queued
                };
                out.send(json!({ "status": status }).to_string()).ok();
                self.waiters.insert(id.clone(), out);
                self.queue(Up::Send {
                    id,
                    to,
                    kind,
                    data,
                    ttl,
                });
                self.flush();
            }
            Request::Active => {
                let online = online_hosts(&self.view_online().value);
                out.send(json!({"active": active(&self.replica, &online)}).to_string())
                    .ok();
            }
            Request::Status { debug } => {
                out.send(self.status().to_string()).ok();
                if debug {
                    let mut rx = self.debug.subscribe();
                    tokio::spawn(async move {
                        loop {
                            match rx.recv().await {
                                Ok(line) => {
                                    if out.send(line).is_err() {
                                        break;
                                    }
                                }
                                Err(broadcast::error::RecvError::Lagged(_)) => {}
                                Err(broadcast::error::RecvError::Closed) => break,
                            }
                        }
                    });
                }
            }
            Request::Sleep { start } => {
                self.sleep(start, oneshot::channel().0);
                out.send(ok()).ok();
            }
        }
    }

    fn status(&self) -> Value {
        json!({
            "host": self.host,
            "hub": self.hub,
            "connected": self.conn.is_some(),
            "since": self.conn.as_ref().map(|c| c.since),
            "seq": self.resume.as_ref().map_or(0, |r| r.seq),
            "error": self.error,
        })
    }

    /// `fleet/online` as this host sees it: the hub's, or, cut off from the
    /// hub, only this host
    fn view_online(&self) -> Entry {
        let hub = self.replica.get(ONLINE);
        if self.conn.is_some() {
            return hub.cloned().unwrap_or_else(|| Entry {
                value: json!({}),
                at: self.started,
            });
        }
        let since = hub
            .and_then(|e| e.value.get(&self.host)?.get("since")?.as_u64())
            .unwrap_or(self.started);
        Entry {
            value: json!({ self.host.clone(): {"since": since} }),
            at: self.disconnected_at,
        }
    }

    fn snapshot(&self, pattern: Option<&str>) -> Value {
        let mut map: serde_json::Map<String, Value> = self
            .replica
            .iter()
            .filter(|(k, _)| k.as_str() != ONLINE && matches_opt(pattern, k))
            .map(|(k, e)| {
                (
                    k.clone(),
                    serde_json::to_value(e).expect("entries serialize"),
                )
            })
            .collect();
        map.insert(
            ONLINE.into(),
            serde_json::to_value(self.view_online()).expect("entries serialize"),
        );
        Value::Object(map)
    }

    /// tells the watchers of `key` its value
    fn notify(&mut self, key: &str) {
        if self.watchers.is_empty() {
            return;
        }
        let entry = if key == ONLINE {
            Some(self.view_online())
        } else {
            self.replica.get(key).cloned()
        }
        .unwrap_or_else(|| Entry {
            value: Value::Null,
            at: now_s(),
        });
        let line = json!({ key: entry }).to_string();
        self.watchers.retain(|(pattern, out)| {
            (key != ONLINE && !matches_opt(pattern.as_deref(), key))
                || out.send(line.clone()).is_ok()
        });
    }

    fn set_own(&mut self, name: &str, value: Value, urgent: bool, origin: Origin) {
        let key = format!("{}/{name}", self.host);
        let mut persist = origin == Origin::Cli
            && if value.is_null() {
                self.cli_keys.remove(&key)
            } else {
                self.cli_keys.insert(key.clone())
            };
        let changed = if value.is_null() {
            self.own.remove(&key).is_some()
        } else if self.own.get(&key) == Some(&value) {
            false
        } else {
            self.own.insert(key.clone(), value.clone());
            true
        };
        persist |= changed && self.cli_keys.contains(&key);
        if persist {
            self.persist();
        }
        if !changed {
            return;
        }
        if value.is_null() {
            self.replica.remove(&key);
        } else {
            self.replica.insert(
                key.clone(),
                Entry {
                    value: value.clone(),
                    at: now_s(),
                },
            );
        }
        self.notify(&key);
        self.pending_sets.insert(key, value);
        if urgent {
            self.flush();
        }
    }

    fn persist(&self) {
        let keys: BTreeMap<&String, &Value> = self
            .cli_keys
            .iter()
            .filter_map(|k| Some((k, self.own.get(k)?)))
            .collect();
        let tmp = self.keys_file.with_extension("tmp");
        let result = std::fs::write(&tmp, serde_json::to_vec(&keys).expect("values serialize"))
            .and_then(|()| std::fs::rename(&tmp, &self.keys_file));
        if let Err(e) = result {
            eprintln!("fleet: saving {}: {e}", self.keys_file.display());
        }
    }

    fn load(&mut self) {
        let Ok(text) = std::fs::read_to_string(&self.keys_file) else {
            return;
        };
        let keys: BTreeMap<String, Value> = match serde_json::from_str(&text) {
            Ok(keys) => keys,
            Err(e) => {
                eprintln!("fleet: {}: {e}", self.keys_file.display());
                return;
            }
        };
        for (key, value) in keys {
            if owns(&self.host, &key) && !value.is_null() {
                self.replica.insert(
                    key.clone(),
                    Entry {
                        value: value.clone(),
                        at: now_s(),
                    },
                );
                self.own.insert(key.clone(), value);
                self.cli_keys.insert(key);
            }
        }
    }

    fn queue(&mut self, msg: Up) {
        self.pending.push_back(msg);
        while self.pending.len() > MAX_PENDING {
            self.pending.pop_front();
        }
    }

    /// sends the batch, if connected
    fn flush(&mut self) {
        let Some(conn) = &self.conn else {
            return;
        };
        if self.pending_sets.is_empty() && self.pending.is_empty() {
            return;
        }
        let mut msgs: Vec<Up> = std::mem::take(&mut self.pending_sets)
            .into_iter()
            .map(|(key, value)| Up::Set { key, value })
            .collect();
        msgs.extend(self.pending.drain(..));
        if let Err(mpsc::error::SendError(cmd)) = conn.writer.send(WriteCmd::of(msgs)) {
            // the connection is going: the sets go with the next hello, the
            // rest after it
            self.pending.extend(
                cmd.msgs
                    .into_iter()
                    .filter(|m| !matches!(m, Up::Set { .. })),
            );
        }
    }

    fn connected(
        &mut self,
        conn: u64,
        epoch: String,
        seq: u64,
        state: Option<State>,
        rest: Vec<Down>,
        writer: mpsc::UnboundedSender<WriteCmd<Up>>,
    ) {
        if *self.suspended.borrow() {
            writer
                .send(WriteCmd {
                    msgs: vec![Up::Bye],
                    done: None,
                    close: true,
                })
                .ok();
            return;
        }
        if let Some(mut state) = state {
            // this host's keys are its own
            state.retain(|k, _| !owns(&self.host, k));
            for (key, value) in &self.own {
                let at = self.replica.get(key).map_or_else(now_s, |e| e.at);
                state.insert(
                    key.clone(),
                    Entry {
                        value: value.clone(),
                        at,
                    },
                );
            }
            let old = std::mem::replace(&mut self.replica, state);
            let keys: BTreeSet<String> = old.keys().chain(self.replica.keys()).cloned().collect();
            for key in keys {
                if key != ONLINE && old.get(&key) != self.replica.get(&key) {
                    self.notify(&key);
                }
            }
        }
        self.resume = Some(Resume { epoch, seq });
        self.conn = Some(Conn {
            id: conn,
            writer,
            since: now_s(),
        });
        self.error = None;
        eprintln!("fleet: connected to the hub {}", self.hub);
        for msg in rest {
            self.receive(msg);
        }
        self.notify(ONLINE);
        self.flush();
    }

    fn disconnected(&mut self, conn: u64, error: Option<String>) {
        if self.conn.as_ref().is_some_and(|c| c.id == conn) {
            self.conn = None;
            self.disconnected_at = now_s();
            // the hub sends their messages again, and they're acked again
            self.pending
                .retain(|m| !matches!(m, Up::Ack { .. } | Up::Pong));
            self.notify(ONLINE);
            eprintln!("fleet: disconnected from the hub");
        }
        if error.is_some() {
            self.error = error;
        }
    }

    fn sleep(&mut self, start: bool, done: oneshot::Sender<()>) {
        self.suspended.send_replace(start);
        if !start {
            eprintln!("fleet: resumed");
            return;
        }
        eprintln!("fleet: suspending, going offline");
        let Some(conn) = self.conn.take() else {
            done.send(()).ok();
            return;
        };
        let mut msgs: Vec<Up> = std::mem::take(&mut self.pending_sets)
            .into_iter()
            .map(|(key, value)| Up::Set { key, value })
            .collect();
        msgs.extend(
            self.pending
                .drain(..)
                .filter(|m| !matches!(m, Up::Ack { .. } | Up::Pong)),
        );
        msgs.push(Up::Bye);
        conn.writer
            .send(WriteCmd {
                msgs,
                done: Some(done),
                close: true,
            })
            .ok();
        self.disconnected_at = now_s();
        self.notify(ONLINE);
    }

    fn receive(&mut self, msg: Down) {
        match msg {
            Down::Set {
                seq,
                key,
                value,
                at,
            } => {
                self.bump(seq);
                if owns(&self.host, &key) {
                    return;
                }
                if value.is_null() {
                    if self.replica.remove(&key).is_none() {
                        return;
                    }
                } else {
                    self.replica.insert(key.clone(), Entry { value, at });
                }
                self.notify(&key);
            }
            Down::Event(event) => {
                self.bump(event.seq);
                let line = serde_json::to_string(&event).expect("events serialize");
                self.events.retain(|(pattern, out)| {
                    !matches_opt(pattern.as_deref(), &event.kind) || out.send(line.clone()).is_ok()
                });
            }
            Down::Message {
                id,
                from,
                kind,
                data,
            } => self.message(id, from, kind, data),
            Down::Status { id, status } => {
                if let Some(out) = self.waiters.get(&id) {
                    let sent = out.send(json!({ "status": status }).to_string()).is_ok();
                    if status.is_final() || !sent {
                        self.waiters.remove(&id);
                    }
                }
            }
            // the hub pings only when it has had nothing to say for a while,
            // and the pong can wait for the next batch: a busy daemon's ticks
            // carry it
            Down::Ping => self.queue(Up::Pong),
            Down::Challenge { .. } | Down::Welcome { .. } | Down::Pong => {}
        }
    }

    fn bump(&mut self, seq: u64) {
        if let Some(r) = &mut self.resume {
            r.seq = r.seq.max(seq);
        }
    }

    fn message(&mut self, id: String, from: String, kind: String, data: Value) {
        match self.seen.get(&id) {
            Some(Some(ok)) => {
                self.queue(Up::Ack { id, ok });
                self.flush();
            }
            // its handler is still running
            Some(None) => {}
            None => {
                let Some(command) = self.handlers.get(&kind).cloned() else {
                    eprintln!("fleet: no handler for {kind}, refusing {id} from {from}");
                    self.seen.insert(id.clone(), Some(false));
                    self.queue(Up::Ack { id, ok: false });
                    self.flush();
                    return;
                };
                self.seen.insert(id.clone(), None);
                let tx = self.tx.clone();
                let timeout = Duration::from_millis(self.tuning.handler_timeout_ms);
                self.handler_tasks.spawn(async move {
                    let ok = handle_message(&command, &from, &kind, &data, timeout).await;
                    tx.send(Ev::HandlerDone { id, ok }).ok();
                });
            }
        }
    }
}

/// runs the handler: `data` on its stdin, `FLEET_FROM` and `FLEET_TYPE` in its
/// environment; whether it succeeded in time
async fn handle_message(
    command: &str,
    from: &str,
    kind: &str,
    data: &Value,
    timeout: Duration,
) -> bool {
    let child = Command::new("sh")
        .arg("-c")
        .arg(command)
        .env("FLEET_FROM", from)
        .env("FLEET_TYPE", kind)
        .stdin(Stdio::piped())
        .kill_on_drop(true)
        .spawn();
    let mut child = match child {
        Ok(child) => child,
        Err(e) => {
            eprintln!("fleet: handler of {kind}: {e}");
            return false;
        }
    };
    let mut stdin = child.stdin.take().expect("piped");
    let input = data.to_string();
    let feed = async move {
        // a handler that doesn't read it is fine
        stdin.write_all(input.as_bytes()).await.ok();
    };
    match tokio::time::timeout(timeout, async { tokio::join!(feed, child.wait()).1 }).await {
        Ok(Ok(status)) if status.success() => true,
        Ok(Ok(status)) => {
            eprintln!("fleet: handler of {kind} from {from}: {status}");
            false
        }
        Ok(Err(e)) => {
            eprintln!("fleet: handler of {kind}: {e}");
            false
        }
        Err(_) => {
            eprintln!("fleet: handler of {kind} from {from} timed out");
            false
        }
    }
}

async fn serve_local(listener: UnixListener, tx: mpsc::UnboundedSender<Ev>) {
    let mut clients = JoinSet::new();
    loop {
        tokio::select! {
            accepted = listener.accept() => match accepted {
                Ok((stream, _)) => {
                    clients.spawn(client(stream, tx.clone()));
                }
                Err(e) => eprintln!("fleet: accepting a local client: {e}"),
            },
            Some(_) = clients.join_next() => {}
        }
    }
}

/// a local client: its request, then the answer's lines until the answer
/// ends or the client hangs up
async fn client(stream: UnixStream, tx: mpsc::UnboundedSender<Ev>) {
    let (r, mut w) = stream.into_split();
    let mut lines = BufReader::new(r).lines();
    let Ok(Some(line)) = lines.next_line().await else {
        return;
    };
    let (out, mut answer) = mpsc::unbounded_channel::<String>();
    match serde_json::from_str::<Request>(&line) {
        Ok(req) => {
            if tx.send(Ev::Request(req, out)).is_err() {
                return;
            }
        }
        Err(e) => {
            out.send(json!({"error": format!("bad request: {e}")}).to_string())
                .ok();
        }
    }
    loop {
        tokio::select! {
            line = answer.recv() => match line {
                Some(line) => {
                    if w.write_all(format!("{line}\n").as_bytes()).await.is_err() {
                        return;
                    }
                }
                None => return,
            },
            more = lines.next_line() => {
                if !matches!(more, Ok(Some(_))) {
                    return;
                }
            }
        }
    }
}

/// connects to the hub, again and again, with backoff, but not while
/// suspended
async fn connect_loop(
    config: Arc<Config>,
    key: PrivateKey,
    tx: mpsc::UnboundedSender<Ev>,
    mut suspended: watch::Receiver<bool>,
    debug: broadcast::Sender<String>,
) {
    let min = Duration::from_millis(config.tuning.backoff_min_ms);
    let max = Duration::from_millis(config.tuning.backoff_max_ms);
    let mut backoff = min;
    for conn in 1u64.. {
        while *suspended.borrow_and_update() {
            if suspended.changed().await.is_err() {
                return;
            }
        }
        let mut welcomed = false;
        let error = session(&config, &key, &tx, conn, &debug, &mut welcomed)
            .await
            .err()
            // a suspend's bye closes it on purpose
            .filter(|_| !*suspended.borrow())
            .map(|e| format!("{e:#}"));
        if let Some(e) = &error {
            eprintln!("fleet: hub {}: {e}", config.hub);
        }
        if tx.send(Ev::Disconnected { conn, error }).is_err() {
            return;
        }
        if welcomed {
            backoff = min;
        }
        if *suspended.borrow() {
            continue;
        }
        tokio::select! {
            () = tokio::time::sleep(backoff) => {}
            _ = suspended.changed() => {}
        }
        backoff = (backoff * 2).min(max);
    }
}

async fn read_hub(
    r: &mut (impl tokio::io::AsyncRead + Unpin),
    dec: &mut Decoder,
    tuning: &Tuning,
    debug: &broadcast::Sender<String>,
) -> anyhow::Result<Option<Vec<String>>> {
    let lines = tokio::time::timeout(tuning.drop_after(), wire::read_lines(r, dec))
        .await
        .context("no word from the hub for too long")??;
    if let Some(lines) = &lines
        && debug.receiver_count() > 0
    {
        for line in lines {
            debug.send(format!("< {line}")).ok();
        }
    }
    Ok(lines)
}

fn parse_all(lines: &[String]) -> anyhow::Result<VecDeque<Down>> {
    Ok(lines
        .iter()
        .map(|l| wire::parse(l))
        .collect::<Result<_, _>>()?)
}

async fn session(
    config: &Config,
    key: &PrivateKey,
    tx: &mpsc::UnboundedSender<Ev>,
    conn: u64,
    debug: &broadcast::Sender<String>,
    welcomed: &mut bool,
) -> anyhow::Result<()> {
    let tuning = config.tuning;
    let stream = tokio::time::timeout(Duration::from_secs(10), TcpStream::connect(&config.hub))
        .await
        .context("connecting timed out")??;
    stream.set_nodelay(true)?;
    let (mut r, mut w) = stream.into_split();
    let (mut enc, mut dec) = (Encoder::default(), Decoder::default());
    let mut msgs = parse_all(
        &read_hub(&mut r, &mut dec, &tuning, debug)
            .await?
            .context("closed before the challenge")?,
    )?;
    let Some(Down::Challenge { nonce }) = msgs.pop_front() else {
        bail!("expected a challenge");
    };
    let (reply, keys) = oneshot::channel();
    tx.send(Ev::Hello(reply))?;
    let (keys, resume) = keys.await?;
    let hello = serde_json::to_string(&Up::Hello {
        host: config.host.clone(),
        signature: auth::sign(key, &config.host, &nonce)?,
        resume,
        keys,
    })?;
    if debug.receiver_count() > 0 {
        debug.send(format!("> {hello}")).ok();
    }
    w.write_all(&enc.encode(&[hello])).await?;
    while msgs.is_empty() {
        msgs = parse_all(
            &read_hub(&mut r, &mut dec, &tuning, debug)
                .await?
                .context("closed before the welcome: is this host's key known to the hub?")?,
        )?;
    }
    let Some(Down::Welcome { epoch, seq, state }) = msgs.pop_front() else {
        bail!("expected a welcome");
    };
    *welcomed = true;
    let (wtx, wrx) = mpsc::unbounded_channel();
    let _writer = AbortOnDrop(tokio::spawn(wire::writer(
        w,
        enc,
        wrx,
        tuning.ping(),
        || Up::Ping,
        Some(debug.clone()),
    )));
    tx.send(Ev::Connected {
        conn,
        epoch,
        seq,
        state,
        rest: msgs.into(),
        writer: wtx,
    })?;
    loop {
        let Some(lines) = read_hub(&mut r, &mut dec, &tuning, debug).await? else {
            bail!("the hub closed the connection");
        };
        let mut batch = Vec::new();
        for msg in parse_all(&lines)? {
            if msg != Down::Pong {
                batch.push(msg);
            }
        }
        if !batch.is_empty() {
            tx.send(Ev::Received { conn, msgs: batch })?;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::Seen;

    #[test]
    fn dedupe() {
        let mut seen = Seen::new(2);
        seen.insert("a".into(), None);
        let running = seen.get("a");
        seen.insert("a".into(), Some(true));
        let done = seen.get("a");
        seen.insert("b".into(), Some(false));
        seen.insert("c".into(), Some(true));
        // a fell out
        similar_asserts::assert_eq!(
            (
                running,
                done,
                seen.get("a"),
                seen.get("b"),
                seen.get("c"),
                seen.get("x")
            ),
            (
                Some(None),
                Some(Some(true)),
                None,
                Some(Some(false)),
                Some(Some(true)),
                None
            )
        );
    }
}
