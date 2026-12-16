//! the command line: `fleet hub`, `fleet daemon`, and the clients of the
//! local socket

use std::io::Write;
use std::path::PathBuf;
use std::time::Duration;

use anyhow::Context;
use clap::{Parser, Subcommand};
use serde_json::Value;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines};
use tokio::net::UnixStream;
use tokio::net::unix::{OwnedReadHalf, OwnedWriteHalf};

use crate::config::{Config, Tuning, socket_path};
use crate::local::Request;
use crate::proto::Delivery;

/// the fleet's state, events and messages; JSON in and out; exits with 3 when
/// the daemon can't be reached, or on a usage error
#[derive(Parser, Debug)]
#[command(name = "fleet")]
pub struct Cli {
    #[command(subcommand)]
    pub cmd: Cmd,
}

#[derive(Subcommand, Debug)]
pub enum Cmd {
    /// runs the hub
    Hub {
        /// ADDR:PORT
        #[arg(long)]
        listen: String,
        /// `{"HOST": ["ssh-ed25519 AAAA...", ...]}`
        #[arg(long)]
        keys: PathBuf,
        /// the timings and limits, as JSON, for the tests
        #[arg(long, hide = true)]
        tuning: Option<String>,
    },
    /// runs the daemon
    Daemon {
        #[arg(long)]
        config: PathBuf,
    },
    /// the matching keys, as `{KEY: {value, at}}`, plus `fleet/online`
    Get { pattern: Option<String> },
    /// the same, then a line per change
    Watch { pattern: Option<String> },
    /// sets this host's HOST/NAME to the JSON on stdin
    Set {
        /// sends it at once, instead of on the next tick
        #[arg(long)]
        now: bool,
        /// deletes it instead
        #[arg(short)]
        delete: bool,
        name: String,
    },
    /// emits an event with the JSON data on stdin
    Emit {
        #[arg(value_name = "TYPE")]
        kind: String,
    },
    /// a line per event, from now on, of the types that match
    Events { pattern: Option<String> },
    /// sends a message with the JSON data on stdin; exits with 0 once it's
    /// delivered, 1 if it isn't yet by the timeout, 2 if it expired or was
    /// refused
    Send {
        /// seconds to wait for the delivery
        #[arg(short = 't', default_value_t = 10)]
        timeout: u64,
        /// seconds that the message keeps; by default 5 for `notification`,
        /// a day for `agent.message`, an hour for the rest
        #[arg(long)]
        ttl: Option<u64>,
        host: String,
        #[arg(value_name = "TYPE")]
        kind: String,
    },
    /// the active host's name, if there's one
    Active,
    /// the connection to the hub
    Status {
        /// then the traffic, decoded
        #[arg(long)]
        debug: bool,
    },
    /// acts as if a suspend started, or, with --end, ended; for the tests
    #[command(hide = true)]
    PretendSleep {
        #[arg(long)]
        end: bool,
    },
}

/// runs the command, returning the exit status
pub async fn run(cmd: Cmd) -> u8 {
    match cmd {
        Cmd::Hub {
            listen,
            keys,
            tuning,
        } => report(hub(&listen, &keys, tuning.as_deref()).await),
        Cmd::Daemon { config } => match Config::load(&config) {
            Ok(config) => report(crate::daemon::run(config).await),
            Err(e) => report(Err(e)),
        },
        cmd => client(cmd).await.unwrap_or_else(|e| {
            eprintln!("fleet: {e:#}");
            3
        }),
    }
}

fn report(result: anyhow::Result<()>) -> u8 {
    result.map_or_else(
        |e| {
            eprintln!("fleet: {e:#}");
            1
        },
        |()| 0,
    )
}

async fn hub(listen: &str, keys: &std::path::Path, tuning: Option<&str>) -> anyhow::Result<()> {
    let tuning: Tuning = tuning.map_or_else(|| Ok(Tuning::default()), serde_json::from_str)?;
    let keys = crate::auth::load_keys(keys)?;
    let listener = tokio::net::TcpListener::bind(listen)
        .await
        .with_context(|| format!("listening on {listen}"))?;
    eprintln!("fleet hub: listening on {listen}, for {} hosts", keys.len());
    crate::hub::run(listener, keys, tuning).await
}

fn stdin_json() -> anyhow::Result<Value> {
    serde_json::from_reader(std::io::stdin().lock()).context("stdin isn't JSON")
}

enum Answer {
    /// one line, printed
    Line,
    /// lines until the daemon stops, printed
    Stream,
    /// `{"ok": true}` or `{"error": ...}`, not printed
    Ok,
    Active,
    /// statuses, waited for for that long
    Send(Duration),
}

/// a connection to the daemon, with the request sent; the write half has
/// to stay open, or the daemon takes it for a client that hung up
async fn connect(
    req: &Request,
) -> anyhow::Result<(Lines<BufReader<OwnedReadHalf>>, OwnedWriteHalf)> {
    let path = socket_path()?;
    let stream = UnixStream::connect(&path)
        .await
        .with_context(|| format!("can't reach the daemon at {}", path.display()))?;
    let (r, mut w) = stream.into_split();
    w.write_all(format!("{}\n", serde_json::to_string(req)?).as_bytes())
        .await?;
    Ok((BufReader::new(r).lines(), w))
}

fn print(line: &str) -> bool {
    writeln!(std::io::stdout().lock(), "{line}").is_ok()
}

async fn client(cmd: Cmd) -> anyhow::Result<u8> {
    let (req, answer) = match cmd {
        Cmd::Get { pattern } => (Request::Get { pattern }, Answer::Line),
        Cmd::Watch { pattern } => (Request::Watch { pattern }, Answer::Stream),
        Cmd::Set { now, delete, name } => {
            let value = if delete { Value::Null } else { stdin_json()? };
            (Request::Set { name, value, now }, Answer::Ok)
        }
        Cmd::Emit { kind } => (
            Request::Emit {
                kind,
                data: stdin_json()?,
            },
            Answer::Ok,
        ),
        Cmd::Events { pattern } => (Request::Events { pattern }, Answer::Stream),
        Cmd::Send {
            timeout,
            ttl,
            host,
            kind,
        } => (
            Request::Send {
                to: host,
                kind,
                data: stdin_json()?,
                ttl,
            },
            Answer::Send(Duration::from_secs(timeout)),
        ),
        Cmd::Active => (Request::Active, Answer::Active),
        Cmd::Status { debug } => (
            Request::Status { debug },
            if debug { Answer::Stream } else { Answer::Line },
        ),
        Cmd::PretendSleep { end } => (Request::Sleep { start: !end }, Answer::Ok),
        Cmd::Hub { .. } | Cmd::Daemon { .. } => unreachable!("not a client"),
    };
    let (mut lines, _w) = connect(&req).await?;
    let mut next = async || lines.next_line().await?.context("the daemon hung up");
    match answer {
        Answer::Line => {
            print(&next().await?);
        }
        Answer::Stream => {
            while let Some(line) = lines.next_line().await? {
                if !print(&line) {
                    break;
                }
            }
        }
        Answer::Ok => {
            let answer: Value = serde_json::from_str(&next().await?)?;
            if let Some(e) = answer.get("error") {
                eprintln!("fleet: {}", e.as_str().unwrap_or_default());
                return Ok(3);
            }
        }
        Answer::Active => {
            let answer: Value = serde_json::from_str(&next().await?)?;
            if let Some(host) = answer["active"].as_str() {
                print(host);
            }
        }
        Answer::Send(timeout) => return send(lines, timeout).await,
    }
    Ok(0)
}

async fn send(mut lines: Lines<BufReader<OwnedReadHalf>>, timeout: Duration) -> anyhow::Result<u8> {
    let deadline = tokio::time::Instant::now() + timeout;
    let mut last = None;
    loop {
        // the first answer says that the daemon took it
        let line = if last.is_none() {
            lines.next_line().await?
        } else {
            match tokio::time::timeout_at(deadline, lines.next_line()).await {
                Ok(line) => line?,
                Err(_) => break,
            }
        };
        let Some(line) = line else { break };
        let answer: Value = serde_json::from_str(&line)?;
        if let Some(e) = answer.get("error") {
            anyhow::bail!("{}", e.as_str().unwrap_or_default());
        }
        let status: Delivery = serde_json::from_value(answer["status"].clone())?;
        match status {
            Delivery::Delivered => return Ok(0),
            Delivery::Expired | Delivery::Refused => {
                eprintln!("fleet: {}", serde_plain(status));
                return Ok(2);
            }
            Delivery::Pending | Delivery::Queued => last = Some(status),
        }
        if timeout.is_zero() {
            break;
        }
    }
    eprintln!(
        "fleet: not delivered yet ({})",
        last.map_or("pending", serde_plain)
    );
    Ok(1)
}

fn serde_plain(status: Delivery) -> &'static str {
    match status {
        Delivery::Pending => "pending",
        Delivery::Queued => "queued",
        Delivery::Delivered => "delivered",
        Delivery::Expired => "expired",
        Delivery::Refused => "refused",
    }
}
