//! a hub and several daemons in-process, over localhost, driven through the
//! `fleet` binary; with the timings shrunk, so that a tick is 100 ms; the
//! suspend's daemon runs in a process of its own, with a mock logind on a bus
//! of its own (dbus-daemon)

use std::collections::BTreeMap;
use std::future::Future;
use std::io::Read;
use std::net::SocketAddr;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use fleet::config::{Config, Tuning};
use fleet::hub::AbortOnDrop;
use serde_json::{Value, json};
use ssh_key::rand_core::OsRng;
use ssh_key::{Algorithm, LineEnding, PrivateKey};
use tempfile::TempDir;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::process::Command;
use tokio::time::{Instant, sleep};

const TICK: Duration = Duration::from_millis(100);
const PING: Duration = Duration::from_millis(300);
const DROP: Duration = Duration::from_millis(1000);

fn tuning() -> Tuning {
    Tuning {
        tick_ms: 100,
        ping_ms: 300,
        drop_ms: 1000,
        backoff_min_ms: 50,
        backoff_max_ms: 200,
        handler_timeout_ms: 3000,
        ..Tuning::default()
    }
}

/// the hosts' keys, and a directory per host
struct Fleet {
    dir: TempDir,
    keys: BTreeMap<String, PathBuf>,
    keys_file: PathBuf,
}

impl Fleet {
    fn new(hosts: &[&str]) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let mut keys = BTreeMap::new();
        let mut public = BTreeMap::new();
        for host in hosts {
            let key = PrivateKey::random(&mut OsRng, Algorithm::Ed25519).unwrap();
            std::fs::create_dir(dir.path().join(host)).unwrap();
            let path = dir.path().join(host).join("id_ed25519");
            key.write_openssh_file(&path, LineEnding::LF).unwrap();
            public.insert(
                (*host).to_owned(),
                vec![key.public_key().to_openssh().unwrap()],
            );
            keys.insert((*host).to_owned(), path);
        }
        let keys_file = dir.path().join("keys.json");
        std::fs::write(&keys_file, serde_json::to_string(&public).unwrap()).unwrap();
        Self {
            dir,
            keys,
            keys_file,
        }
    }

    fn dir(&self, host: &str) -> PathBuf {
        self.dir.path().join(host)
    }

    async fn hub(&self, tuning: Tuning) -> Hub {
        self.hub_at("127.0.0.1:0".parse().unwrap(), tuning).await
    }

    async fn hub_at(&self, addr: SocketAddr, tuning: Tuning) -> Hub {
        let listener = TcpListener::bind(addr).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let keys = fleet::auth::load_keys(&self.keys_file).unwrap();
        let task = tokio::spawn(async move {
            fleet::hub::run(listener, keys, tuning).await.unwrap();
        });
        Hub {
            addr,
            _task: AbortOnDrop(task),
        }
    }

    /// a daemon's config, with the publishers and handlers in `extra`; clears
    /// the socket of the one before
    fn config(&self, host: &str, hub: SocketAddr, extra: Value) -> Value {
        let dir = self.dir(host);
        std::fs::remove_file(dir.join("fleet.sock")).ok();
        let mut config = json!({
            "host": host,
            "hub": hub.to_string(),
            "key": self.keys[host],
            "socket": dir.join("fleet.sock"),
            "keys_file": dir.join("fleet.keys.json"),
            "logind": false,
            "tuning": {
                "tick_ms": 100, "ping_ms": 300, "drop_ms": 1000, "backoff_min_ms": 50,
                "backoff_max_ms": 200, "handler_timeout_ms": 3000,
            },
        });
        let Value::Object(extra) = extra else {
            panic!("extra isn't an object: {extra}")
        };
        config.as_object_mut().unwrap().extend(extra);
        config
    }

    /// a daemon of `host`, with the publishers and handlers in `extra`
    async fn daemon(&self, host: &str, hub: SocketAddr, extra: Value) -> Daemon {
        let config: Config = serde_json::from_value(self.config(host, hub, extra)).unwrap();
        let task = tokio::spawn(async move {
            fleet::daemon::run(config).await.unwrap();
        });
        self.started(host, Box::new(AbortOnDrop(task))).await
    }

    /// a daemon of `host` in a process of its own, whose system bus is `bus`
    async fn daemon_with_logind(&self, host: &str, hub: SocketAddr, bus: &str) -> Daemon {
        let path = self.dir(host).join("config.json");
        let config = self.config(host, hub, json!({"logind": true}));
        std::fs::write(&path, config.to_string()).unwrap();
        let child = Command::new(env!("CARGO_BIN_EXE_fleet"))
            .args(["daemon", "--config"])
            .arg(&path)
            .env("DBUS_SYSTEM_BUS_ADDRESS", bus)
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        self.started(host, Box::new(child)).await
    }

    async fn started(&self, host: &str, guard: Box<dyn Send + Sync>) -> Daemon {
        let d = Daemon {
            socket: self.dir(host).join("fleet.sock"),
            dir: self.dir(host),
            _guard: guard,
        };
        eventually("the socket", || async { d.socket.exists() }).await;
        d
    }
}

/// a bus of its own, with a logind on it that hands out inhibitors, and
/// announces suspends when told to
struct Logind {
    address: String,
    conn: zbus::Connection,
    inhibitors: Inhibitors,
    _bus: tokio::process::Child,
}

/// the arguments of each inhibitor's call, and our end of its fd
type Inhibitors = Arc<Mutex<Vec<([String; 4], UnixStream)>>>;

struct Manager(Inhibitors);

#[zbus::interface(name = "org.freedesktop.login1.Manager")]
impl Manager {
    fn inhibit(&self, what: &str, who: &str, why: &str, mode: &str) -> zbus::zvariant::OwnedFd {
        let (ours, theirs) = UnixStream::pair().unwrap();
        ours.set_nonblocking(true).unwrap();
        self.0
            .lock()
            .unwrap()
            .push(([what, who, why, mode].map(str::to_owned), ours));
        std::os::fd::OwnedFd::from(theirs).into()
    }
}

impl Logind {
    async fn start(dir: &Path) -> Self {
        let socket = dir.join("bus");
        let config = dir.join("bus.conf");
        std::fs::write(
            &config,
            format!(
                r#"<busconfig>
  <listen>unix:path={}</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>"#,
                socket.display()
            ),
        )
        .unwrap();
        let bus = Command::new("dbus-daemon")
            .arg("--nofork")
            .arg(format!("--config-file={}", config.display()))
            .kill_on_drop(true)
            .spawn()
            .expect("dbus-daemon on PATH");
        eventually("the bus", || async { socket.exists() }).await;
        let address = format!("unix:path={}", socket.display());
        let inhibitors = Inhibitors::default();
        let conn = zbus::connection::Builder::address(address.as_str())
            .unwrap()
            .name("org.freedesktop.login1")
            .unwrap()
            .serve_at("/org/freedesktop/login1", Manager(inhibitors.clone()))
            .unwrap()
            .build()
            .await
            .unwrap();
        Self {
            address,
            conn,
            inhibitors,
            _bus: bus,
        }
    }

    async fn prepare_for_sleep(&self, start: bool) {
        self.conn
            .emit_signal(
                None::<&str>,
                "/org/freedesktop/login1",
                "org.freedesktop.login1.Manager",
                "PrepareForSleep",
                &(start,),
            )
            .await
            .unwrap();
    }

    /// whether each inhibitor handed out is still held, i.e. its fd open
    fn held(&self) -> Vec<bool> {
        self.inhibitors
            .lock()
            .unwrap()
            .iter()
            .map(|(_, ours)| !matches!((&*ours).read(&mut [0]), Ok(0)))
            .collect()
    }
}

struct Hub {
    addr: SocketAddr,
    _task: AbortOnDrop<()>,
}

struct Daemon {
    socket: PathBuf,
    dir: PathBuf,
    /// the daemon's task, or its process
    _guard: Box<dyn Send + Sync>,
}

struct Out {
    code: i32,
    stdout: String,
    stderr: String,
}

fn command(socket: &Path, args: &[&str]) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_fleet"));
    cmd.args(args)
        .env("FLEET_SOCKET", socket)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    cmd
}

async fn run_at(socket: &Path, args: &[&str], stdin: &str) -> Out {
    let mut child = command(socket, args).spawn().unwrap();
    let mut input = child.stdin.take().unwrap();
    input.write_all(stdin.as_bytes()).await.unwrap();
    drop(input);
    let out = child.wait_with_output().await.unwrap();
    Out {
        code: out.status.code().unwrap(),
        stdout: String::from_utf8(out.stdout).unwrap(),
        stderr: String::from_utf8(out.stderr).unwrap(),
    }
}

impl Daemon {
    async fn run(&self, args: &[&str], stdin: &str) -> Out {
        run_at(&self.socket, args, stdin).await
    }

    async fn ok(&self, args: &[&str], stdin: &str) -> String {
        let out = self.run(args, stdin).await;
        assert_eq!(out.code, 0, "fleet {args:?}: {}", out.stderr);
        out.stdout
    }

    async fn get(&self, pattern: &str) -> Value {
        serde_json::from_str(&self.ok(&["get", pattern], "").await).unwrap()
    }

    async fn value(&self, key: &str) -> Value {
        self.get(key)
            .await
            .get(key)
            .map_or(Value::Null, |e| e["value"].clone())
    }

    async fn online(&self) -> Vec<String> {
        let all = self.get("fleet/online").await;
        let mut hosts: Vec<String> = all["fleet/online"]["value"]
            .as_object()
            .unwrap()
            .keys()
            .cloned()
            .collect();
        hosts.sort();
        hosts
    }

    async fn status(&self) -> Value {
        serde_json::from_str(&self.ok(&["status"], "").await).unwrap()
    }

    async fn set(&self, name: &str, value: &Value) {
        self.ok(&["set", name], &value.to_string()).await;
    }

    /// a long-running command's lines, as they come
    fn follow(&self, args: &[&str]) -> Lines {
        let mut child = command(&self.socket, args).spawn().unwrap();
        let lines = Arc::new(Mutex::new(Vec::new()));
        let stdout = child.stdout.take().unwrap();
        let sink = lines.clone();
        let task = tokio::spawn(async move {
            let mut reader = BufReader::new(stdout).lines();
            while let Ok(Some(line)) = reader.next_line().await {
                sink.lock().unwrap().push(line);
            }
        });
        Lines {
            got: lines,
            _child: child,
            _task: AbortOnDrop(task),
        }
    }
}

struct Lines {
    got: Arc<Mutex<Vec<String>>>,
    _child: tokio::process::Child,
    _task: AbortOnDrop<()>,
}

impl Lines {
    fn all(&self) -> Vec<String> {
        self.got.lock().unwrap().clone()
    }

    fn json(&self) -> Vec<Value> {
        self.all()
            .iter()
            .map(|l| serde_json::from_str(l).unwrap())
            .collect()
    }
}

async fn eventually<F, Fut>(what: &str, mut f: F)
where
    F: FnMut() -> Fut,
    Fut: Future<Output = bool>,
{
    let deadline = Instant::now() + Duration::from_secs(10);
    while !f().await {
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        sleep(Duration::from_millis(20)).await;
    }
}

/// a TCP proxy that counts the reads, and the bytes, each way, as the writes
/// of the side that sends them; it can cut its connections, refuse new ones,
/// or stall, dropping what it reads
struct Proxy {
    addr: SocketAddr,
    counts: Arc<Counts>,
    pipes: Arc<Mutex<Vec<tokio::task::JoinHandle<()>>>>,
    blocked: Arc<AtomicBool>,
    stalled: Arc<AtomicBool>,
    _accept: AbortOnDrop<()>,
}

#[derive(Default, Debug)]
struct Counts {
    up_writes: AtomicUsize,
    up_bytes: AtomicUsize,
    down_writes: AtomicUsize,
    down_bytes: AtomicUsize,
}

impl Counts {
    fn get(&self) -> [usize; 4] {
        [
            self.up_writes.load(Ordering::SeqCst),
            self.up_bytes.load(Ordering::SeqCst),
            self.down_writes.load(Ordering::SeqCst),
            self.down_bytes.load(Ordering::SeqCst),
        ]
    }

    fn reset(&self) {
        for c in [
            &self.up_writes,
            &self.up_bytes,
            &self.down_writes,
            &self.down_bytes,
        ] {
            c.store(0, Ordering::SeqCst);
        }
    }
}

async fn pipe(
    mut from: tokio::net::tcp::OwnedReadHalf,
    mut to: tokio::net::tcp::OwnedWriteHalf,
    writes: &AtomicUsize,
    bytes: &AtomicUsize,
    stalled: &AtomicBool,
) {
    let mut buf = vec![0; 1 << 20];
    loop {
        let n = match from.read(&mut buf).await {
            Ok(0) | Err(_) => return,
            Ok(n) => n,
        };
        if stalled.load(Ordering::SeqCst) {
            continue;
        }
        writes.fetch_add(1, Ordering::SeqCst);
        bytes.fetch_add(n, Ordering::SeqCst);
        if to.write_all(&buf[..n]).await.is_err() {
            return;
        }
    }
}

impl Proxy {
    async fn start(target: SocketAddr) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let counts = Arc::new(Counts::default());
        let pipes = Arc::new(Mutex::new(Vec::new()));
        let blocked = Arc::new(AtomicBool::new(false));
        let stalled = Arc::new(AtomicBool::new(false));
        let (c, p, b, s) = (
            counts.clone(),
            pipes.clone(),
            blocked.clone(),
            stalled.clone(),
        );
        let accept = tokio::spawn(async move {
            while let Ok((client, _)) = listener.accept().await {
                if b.load(Ordering::SeqCst) {
                    continue;
                }
                let Ok(server) = TcpStream::connect(target).await else {
                    continue;
                };
                client.set_nodelay(true).unwrap();
                server.set_nodelay(true).unwrap();
                let (c, s) = (c.clone(), s.clone());
                let task = tokio::spawn(async move {
                    let (cr, cw) = client.into_split();
                    let (sr, sw) = server.into_split();
                    tokio::select! {
                        () = pipe(cr, sw, &c.up_writes, &c.up_bytes, &s) => {}
                        () = pipe(sr, cw, &c.down_writes, &c.down_bytes, &s) => {}
                    }
                });
                p.lock().unwrap().push(task);
            }
        });
        Self {
            addr,
            counts,
            pipes,
            blocked,
            stalled,
            _accept: AbortOnDrop(accept),
        }
    }

    /// closes the connections, as a peer that went away
    fn cut(&self) {
        for pipe in self.pipes.lock().unwrap().drain(..) {
            pipe.abort();
        }
    }

    fn block(&self, blocked: bool) {
        self.blocked.store(blocked, Ordering::SeqCst);
    }

    /// drops what it reads, as a network that's gone, without closing
    fn stall(&self, stalled: bool) {
        self.stalled.store(stalled, Ordering::SeqCst);
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn state_events_and_the_active_host() {
    let f = Fleet::new(&["a", "b"]);
    let hub = f.hub(tuning()).await;
    let a = f.daemon("a", hub.addr, json!({})).await;
    let b = f.daemon("b", hub.addr, json!({})).await;
    eventually("both online", || async { b.online().await == ["a", "b"] }).await;

    let watch = b.follow(&["watch", "a/*"]);
    let events = b.follow(&["events", "job.*"]);
    eventually("the watch's first line", || async {
        !watch.all().is_empty()
    })
    .await;
    // the watch and the events subscriptions are in before these
    sleep(TICK).await;

    a.set("x", &json!({"v": 1})).await;
    eventually("a/x on b", || async {
        b.value("a/x").await == json!({"v": 1})
    })
    .await;
    // a get has the matching keys and fleet/online, each with its time
    let got = b.get("a/*").await;
    let mut keys: Vec<&String> = got.as_object().unwrap().keys().collect();
    keys.sort();
    assert_eq!(keys, ["a/x", "fleet/online"]);
    assert!(got["a/x"]["at"].as_u64().unwrap() > 1_700_000_000);

    a.ok(&["set", "-d", "x"], "").await;
    eventually("a/x gone on b", || async { b.value("a/x").await.is_null() }).await;

    a.ok(&["emit", "other.thing"], "1").await;
    a.ok(&["emit", "job.finished"], r#"{"name": "j"}"#).await;
    eventually("the event", || async { !events.all().is_empty() }).await;
    let event = &events.json()[0];
    assert_eq!(
        (&event["from"], &event["type"], &event["data"]),
        (&json!("a"), &json!("job.finished"), &json!({"name": "j"}))
    );
    assert!(event["seq"].as_u64().is_some());
    sleep(TICK * 3).await;
    assert_eq!(events.all().len(), 1, "only the matching type");

    let changes: Vec<Value> = watch.json()[1..]
        .iter()
        .filter(|c| c.get("fleet/online").is_none())
        .cloned()
        .collect();
    assert_eq!(
        changes
            .iter()
            .map(|c| c["a/x"]["value"].clone())
            .collect::<Vec<_>>(),
        [json!({"v": 1}), json!(null)]
    );

    let presence = |state: &str, locked: bool, since: u64| json!({"state": state, "locked": locked, "since": since});
    a.ok(
        &["set", "--now", "presence"],
        &presence("active", false, 10).to_string(),
    )
    .await;
    b.ok(
        &["set", "--now", "presence"],
        &presence("active", false, 20).to_string(),
    )
    .await;
    for d in [&a, &b] {
        eventually("b active", || async {
            d.ok(&["active"], "").await == "b\n"
        })
        .await;
    }
    b.ok(
        &["set", "--now", "presence"],
        &presence("active", true, 20).to_string(),
    )
    .await;
    for d in [&a, &b] {
        eventually("a active", || async {
            d.ok(&["active"], "").await == "a\n"
        })
        .await;
    }
    a.ok(
        &["set", "--now", "presence"],
        &presence("away", false, 30).to_string(),
    )
    .await;
    eventually("nobody active", || async {
        b.ok(&["active"], "").await.is_empty()
    })
    .await;

    let status = a.status().await;
    assert_eq!(
        (&status["host"], &status["connected"]),
        (&json!("a"), &json!(true))
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn publishers() {
    let f = Fleet::new(&["a", "b"]);
    let hub = f.hub(tuning()).await;
    let a = f
        .daemon(
            "a",
            hub.addr,
            json!({"publishers": {
                "periodic": {"command": "echo '{\"n\": 1}'", "interval": 5},
                "slow": {"command": "echo 2", "interval": 10},
                "lines": {"command": "echo 1; echo 2; exec sleep 100"},
                "failing": {"command": "exit 1", "interval": 5},
                "empty": {"command": "true", "interval": 5},
            }}),
        )
        .await;
    let b = f.daemon("b", hub.addr, json!({})).await;
    eventually("the publishers' values", || async {
        let got = b.get("a/*").await;
        got["a/periodic"]["value"] == json!({"n": 1})
            && got["a/slow"]["value"] == json!(2)
            && got["a/lines"]["value"] == json!(2)
    })
    .await;
    let got = a.get("a/*").await;
    assert!(got.get("a/failing").is_none() && got.get("a/empty").is_none());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn messages_and_exit_codes() {
    let f = Fleet::new(&["a", "b", "c", "d"]);
    let hub = f.hub(tuning()).await;
    let handlers = |host: &str| {
        let dir = f.dir(host);
        json!({"handlers": {
            "test": format!(r#"cat >>{0}/got; echo >>{0}/got; echo "$FLEET_FROM $FLEET_TYPE" >>{0}/env"#, dir.display()),
            "fail": "cat >/dev/null; exit 1",
        }})
    };
    let a = f.daemon("a", hub.addr, json!({})).await;
    let b = f.daemon("b", hub.addr, handlers("b")).await;
    eventually("online", || async { a.online().await == ["a", "b"] }).await;

    let send = |to: &'static str, kind: &'static str, extra: &'static [&'static str]| {
        let a = &a;
        async move {
            let mut args = vec!["send"];
            args.extend(extra);
            args.extend([to, kind]);
            a.run(&args, r#"{"m": 1}"#).await
        }
    };
    let delivered = send("b", "test", &[]).await;
    assert_eq!(delivered.code, 0, "{}", delivered.stderr);
    assert_eq!(
        std::fs::read_to_string(b.dir.join("got")).unwrap(),
        "{\"m\":1}\n"
    );
    assert_eq!(
        std::fs::read_to_string(b.dir.join("env")).unwrap(),
        "a test\n"
    );

    let codes = [
        // the handler fails
        send("b", "fail", &[]).await,
        // no handler
        send("b", "nothing", &[]).await,
        // an unknown host
        send("x", "test", &[]).await,
    ];
    assert_eq!(
        codes
            .iter()
            .map(|o| (o.code, o.stderr.trim()))
            .collect::<Vec<_>>(),
        [
            (2, "fleet: refused"),
            (2, "fleet: refused"),
            (2, "fleet: refused")
        ]
    );

    // c is offline: queued, and delivered once it's back
    let queued = send("c", "test", &["-t", "1"]).await;
    assert_eq!(
        (queued.code, queued.stderr.trim()),
        (1, "fleet: not delivered yet (queued)")
    );
    // d never comes: expired
    let expired = send("d", "test", &["-t", "5", "--ttl", "1"]).await;
    assert_eq!((expired.code, expired.stderr.trim()), (2, "fleet: expired"));
    // -t 0 doesn't wait
    let started = Instant::now();
    let nowait = send("d", "test", &["-t", "0"]).await;
    assert_eq!(nowait.code, 1);
    assert!(started.elapsed() < Duration::from_secs(1));

    let c = f.daemon("c", hub.addr, handlers("c")).await;
    eventually("the queued message on c", || async {
        std::fs::read_to_string(c.dir.join("got")).is_ok_and(|g| g == "{\"m\":1}\n")
    })
    .await;

    // the CLI's own errors
    let errors = [
        a.run(&["send"], "").await,
        a.run(&["set", "x"], "not json").await,
        a.run(&["set", "x"], "").await,
        run_at(Path::new("/nonexistent/fleet.sock"), &["get"], "").await,
        a.run(&["nonsense"], "").await,
    ];
    assert_eq!(
        errors.iter().map(|o| o.code).collect::<Vec<_>>(),
        [3, 3, 3, 3, 3]
    );
    assert!(
        errors[3].stderr.contains("can't reach the daemon"),
        "{}",
        errors[3].stderr
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_message_delivered_twice_is_handled_once() {
    let f = Fleet::new(&["a", "b"]);
    let hub = f.hub(tuning()).await;
    let proxy = Proxy::start(hub.addr).await;
    let a = f.daemon("a", hub.addr, json!({})).await;
    let dir = f.dir("b");
    let b = f
        .daemon(
            "b",
            proxy.addr,
            json!({"handlers": {"slow": format!("sleep 0.5; echo x >>{}/count", dir.display())}}),
        )
        .await;
    eventually("online", || async { a.online().await == ["a", "b"] }).await;
    let send = tokio::spawn(async move { a.run(&["send", "b", "slow"], "{}").await });
    // the connection goes while the handler runs: the hub sends the message
    // again on the next one, and the ack goes on that one
    sleep(Duration::from_millis(200)).await;
    proxy.cut();
    let out = send.await.unwrap();
    assert_eq!(out.code, 0, "{}", out.stderr);
    sleep(Duration::from_millis(700)).await;
    assert_eq!(std::fs::read_to_string(b.dir.join("count")).unwrap(), "x\n");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_lost_network_and_a_cut_connection() {
    let f = Fleet::new(&["a", "b"]);
    let hub = f.hub(tuning()).await;
    let proxy = Proxy::start(hub.addr).await;
    let a = f.daemon("a", proxy.addr, json!({})).await;
    let b = f.daemon("b", hub.addr, json!({})).await;
    a.set("x", &json!(1)).await;
    eventually("a/x on b", || async { b.value("a/x").await == json!(1) }).await;

    // the network goes silent: both sides give up after DROP
    proxy.stall(true);
    let started = Instant::now();
    eventually("a offline on b", || async { b.online().await == ["b"] }).await;
    let took = started.elapsed();
    assert!(took >= DROP / 2 && took < DROP * 3, "took {took:?}");
    eventually("a cut off", || async {
        a.status().await["connected"] == json!(false)
    })
    .await;
    // a sees only itself, and keeps the rest; b keeps a's keys
    assert_eq!(a.online().await, ["a"]);
    assert_eq!(b.value("a/x").await, json!(1));
    assert!(a.status().await["error"].is_string());
    b.set("y", &json!(2)).await;
    // a's set while cut off goes out on reconnecting
    a.set("x", &json!(3)).await;

    proxy.stall(false);
    eventually("a back", || async { b.online().await == ["a", "b"] }).await;
    eventually("caught up", || async {
        a.value("b/y").await == json!(2) && b.value("a/x").await == json!(3)
    })
    .await;

    // a closed connection: offline at once, back after the backoff
    proxy.block(true);
    proxy.cut();
    eventually("a offline at once", || async { b.online().await == ["b"] }).await;
    proxy.block(false);
    eventually("a back again", || async { b.online().await == ["a", "b"] }).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_restarted_hub_heals() {
    let f = Fleet::new(&["a", "b", "c"]);
    let hub = f.hub(tuning()).await;
    let addr = hub.addr;
    let a = f
        .daemon(
            "a",
            addr,
            json!({"publishers": {"p": {"command": "echo 1", "interval": 5}}}),
        )
        .await;
    let b = f.daemon("b", addr, json!({})).await;
    a.set("x", &json!("kept")).await;
    eventually("a's keys on b", || async {
        b.value("a/x").await == json!("kept") && b.value("a/p").await == json!(1)
    })
    .await;
    drop(hub);
    eventually("a cut off", || async {
        a.status().await["connected"] == json!(false)
    })
    .await;
    let _hub = f.hub_at(addr, tuning()).await;
    eventually("both back", || async { b.online().await == ["a", "b"] }).await;
    // a newcomer gets a's keys from a's hello to the new hub
    let c = f.daemon("c", addr, json!({})).await;
    eventually("a's keys on c", || async {
        c.value("a/x").await == json!("kept") && c.value("a/p").await == json!(1)
    })
    .await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn resume_within_and_past_the_ring() {
    let f = Fleet::new(&["a", "b"]);
    let hub = f
        .hub(Tuning {
            ring: 8,
            ..tuning()
        })
        .await;
    let proxy = Proxy::start(hub.addr).await;
    let a = f.daemon("a", proxy.addr, json!({})).await;
    let b = f.daemon("b", hub.addr, json!({})).await;
    eventually("online", || async { a.online().await == ["a", "b"] }).await;
    let debug = a.follow(&["status", "--debug"]);
    eventually("the status line", || async { !debug.all().is_empty() }).await;
    let welcomes = || -> Vec<bool> {
        debug
            .all()
            .iter()
            .filter_map(|l| l.strip_prefix("< "))
            .filter(|l| l.contains(r#""t":"welcome""#))
            .map(|l| l.contains(r#""state":"#))
            .collect()
    };

    // one set while a is away: resumed
    proxy.block(true);
    proxy.cut();
    eventually("a offline", || async { b.online().await == ["b"] }).await;
    b.set("one", &json!(1)).await;
    sleep(TICK * 2).await;
    proxy.block(false);
    eventually("a has it", || async { a.value("b/one").await == json!(1) }).await;
    assert_eq!(welcomes(), [false]);

    // more than the ring holds: the full state
    proxy.block(true);
    proxy.cut();
    eventually("a offline", || async { b.online().await == ["b"] }).await;
    for i in 0..10 {
        b.set(&format!("k{i}"), &json!(i)).await;
    }
    b.ok(&["set", "-d", "one"], "").await;
    sleep(TICK * 2).await;
    proxy.block(false);
    eventually("a has them", || async {
        let got = a.get("b/*").await;
        got.get("b/one").is_none() && (0..10).all(|i| got[format!("b/k{i}")]["value"] == json!(i))
    })
    .await;
    assert_eq!(welcomes(), [false, true]);
    // the decoded traffic: the hello, the pings, the sets
    assert!(
        debug
            .all()
            .iter()
            .any(|l| l.starts_with(r#"> {"t":"hello""#))
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_suspend_says_bye() {
    let f = Fleet::new(&["a", "b"]);
    let hub = f.hub(tuning()).await;
    let logind = Logind::start(f.dir.path()).await;
    let a = f.daemon_with_logind("a", hub.addr, &logind.address).await;
    let b = f.daemon("b", hub.addr, json!({})).await;
    eventually("online", || async { b.online().await == ["a", "b"] }).await;
    // a delay inhibitor, taken once it follows the signal
    eventually("the inhibitor", || async { logind.held() == [true] }).await;
    assert_eq!(
        logind.inhibitors.lock().unwrap()[0].0,
        ["sleep", "fleet", "goes offline before a suspend", "delay"]
    );
    // set just before the suspend, still pending: it goes with the bye
    a.set("last", &json!(1)).await;
    logind.prepare_for_sleep(true).await;
    let started = Instant::now();
    eventually("a offline", || async { b.online().await == ["b"] }).await;
    assert!(
        started.elapsed() < DROP / 2,
        "offline after {:?}",
        started.elapsed()
    );
    assert_eq!(b.value("a/last").await, json!(1));
    // released, so that logind suspends without waiting out its delay
    eventually("the inhibitor released", || async {
        logind.held() == [false]
    })
    .await;
    // and stays offline until the resume
    sleep(DROP).await;
    assert_eq!(a.status().await["connected"], json!(false));
    assert_eq!(b.online().await, ["b"]);
    logind.prepare_for_sleep(false).await;
    eventually("a back", || async { b.online().await == ["a", "b"] }).await;
    eventually("the inhibitor taken again", || async {
        logind.held() == [false, true]
    })
    .await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn keys_set_through_the_cli_survive_a_restart() {
    let f = Fleet::new(&["a", "b"]);
    let hub = f.hub(tuning()).await;
    let a = f
        .daemon(
            "a",
            hub.addr,
            json!({"publishers": {"p": {"command": "echo 1", "interval": 5}}}),
        )
        .await;
    let b = f.daemon("b", hub.addr, json!({})).await;
    a.set("presence", &json!({"state": "active"})).await;
    a.set("gone", &json!(1)).await;
    a.ok(&["set", "-d", "gone"], "").await;
    eventually("on b", || async {
        b.value("a/presence").await == json!({"state": "active"})
    })
    .await;
    drop(a);
    let a = f
        .daemon(
            "a",
            hub.addr,
            json!({"publishers": {"p": {"command": "echo 1", "interval": 5}}}),
        )
        .await;
    let got = a.get("a/*").await;
    assert_eq!(got["a/presence"]["value"], json!({"state": "active"}));
    assert!(got.get("gone").is_none());
    eventually("still on b, with p", || async {
        b.value("a/presence").await == json!({"state": "active"})
            && b.value("a/p").await == json!(1)
    })
    .await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn wire_cost() {
    let f = Fleet::new(&["a", "b", "c"]);
    let hub = f.hub(tuning()).await;

    // idle: an unchanging publisher costs nothing, and the connection only a
    // ping and a pong per ping interval
    let proxy = Proxy::start(hub.addr).await;
    let a = f
        .daemon(
            "a",
            proxy.addr,
            json!({"publishers": {"same": {"command": "echo '{\"same\": true}'", "interval": 5}}}),
        )
        .await;
    eventually("a/same", || async {
        a.value("a/same").await == json!({"same": true})
    })
    .await;
    sleep(PING * 2).await;
    proxy.counts.reset();
    sleep(PING * 10).await;
    let [up, up_bytes, down, down_bytes] = proxy.counts.get();
    assert!(
        (7..=13).contains(&up) && (7..=13).contains(&down),
        "idle: {up} writes up, {down} down"
    );
    assert!(
        up_bytes <= up * 8 && down_bytes <= down * 8,
        "idle: {up_bytes} B up, {down_bytes} B down"
    );
    drop(a);

    // busy: a change every tick, and the writes are one per tick at most
    let proxy = Proxy::start(hub.addr).await;
    let b = f
        .daemon(
            "b",
            proxy.addr,
            json!({"publishers": {
                "clock": {"command": "date +%s%N", "interval": 5},
                "also": {"command": "echo \"[$(date +%s%N)]\"", "interval": 5},
            }}),
        )
        .await;
    eventually("b/clock", || async { !b.value("b/clock").await.is_null() }).await;
    // a few more changes, through the CLI, which wait for the next tick
    proxy.counts.reset();
    let started = Instant::now();
    for i in 0..10 {
        b.set("extra", &json!(i)).await;
    }
    sleep(TICK * 20).await;
    let ticks = started.elapsed().as_millis() / TICK.as_millis();
    let [up, ..] = proxy.counts.get();
    let ticks = usize::try_from(ticks).unwrap();
    assert!(
        up <= ticks + 2 && up >= ticks / 2,
        "busy: {up} writes in {ticks} ticks"
    );

    // a full state, compressed
    for i in 0..100 {
        b.set(
            &format!("k{i}"),
            &json!({"description": format!("a long and repetitive description of thing {i}"), "state": "working", "owner": "anuramat-bgm5:nixos:1234"}),
        )
        .await;
    }
    let proxy = Proxy::start(hub.addr).await;
    let c = f.daemon("c", proxy.addr, json!({})).await;
    eventually("the state on c", || async {
        c.get("b/k*").await.as_object().unwrap().len() == 101
    })
    .await;
    let raw = c.ok(&["get"], "").await.len();
    let [_, _, _, wire] = proxy.counts.get();
    assert!(wire * 4 < raw, "the full state took {wire} B, {raw} B raw");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_wrong_key_is_refused_and_a_host_can_message_itself() {
    let f = Fleet::new(&["a", "b"]);
    let hub = f.hub(tuning()).await;
    let dir = f.dir("a");
    let a = f
        .daemon(
            "a",
            hub.addr,
            json!({"handlers": {"self": format!("cat >{}/got", dir.display())}}),
        )
        .await;
    eventually("a online", || async {
        a.status().await["connected"] == json!(true)
    })
    .await;
    let out = a.run(&["send", "a", "self"], r#""hi""#).await;
    assert_eq!(out.code, 0, "{}", out.stderr);
    assert_eq!(std::fs::read_to_string(dir.join("got")).unwrap(), r#""hi""#);

    // b, with a's key
    std::fs::copy(&f.keys["a"], &f.keys["b"]).unwrap();
    let b = f.daemon("b", hub.addr, json!({})).await;
    eventually("b refused", || async {
        b.status().await["error"]
            .as_str()
            .is_some_and(|e| e.contains("is this host's key known to the hub?"))
    })
    .await;
    assert_eq!(a.online().await, ["a"]);
}
