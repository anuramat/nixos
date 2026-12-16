//! the publishers: commands whose output becomes this host's keys; the
//! interval ones run on the shared tick, which then flushes the batch

use std::collections::BTreeMap;
use std::process::Stdio;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use serde_json::Value;
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::process::Command;
use tokio::sync::mpsc;
use tokio::task::JoinSet;

use crate::config::{Publisher, TICK_S, Tuning};
use crate::daemon::Ev;

fn sh(command: &str) -> Command {
    let mut cmd = Command::new("sh");
    cmd.arg("-c")
        .arg(command)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .kill_on_drop(true);
    cmd
}

/// a publisher's output: empty is null
fn value(out: &[u8]) -> serde_json::Result<Value> {
    let text = String::from_utf8_lossy(out);
    let text = text.trim();
    if text.is_empty() {
        Ok(Value::Null)
    } else {
        serde_json::from_str(text)
    }
}

/// runs the publishers, and ticks, until dropped
pub async fn run(
    publishers: BTreeMap<String, Publisher>,
    tuning: Tuning,
    tx: mpsc::UnboundedSender<Ev>,
) {
    let mut tasks = JoinSet::new();
    let mut periodic = Vec::new();
    for (name, p) in publishers {
        match p.interval {
            None => {
                tasks.spawn(follow(name, p, tx.clone()));
            }
            Some(interval) => {
                periodic.push((name, p, interval / TICK_S, Arc::new(AtomicBool::new(false))));
            }
        }
    }
    let mut ticker = tokio::time::interval(tuning.tick());
    ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let (done_tx, mut done_rx) = mpsc::unbounded_channel();
    for tick in 0u64.. {
        ticker.tick().await;
        let deadline = tokio::time::Instant::now() + tuning.tick();
        let mut started = 0;
        for (name, p, every, running) in &periodic {
            // a run that's still going skips this one
            if tick % every == 0 && !running.swap(true, Ordering::SeqCst) {
                started += 1;
                let (name, p, running, tx, done) = (
                    name.clone(),
                    p.clone(),
                    running.clone(),
                    tx.clone(),
                    done_tx.clone(),
                );
                tasks.spawn(async move {
                    once(&name, &p, &tx).await;
                    running.store(false, Ordering::SeqCst);
                    done.send(()).ok();
                });
            }
        }
        // the batch goes once this tick's runs are done, or at the next tick
        // at the latest, without the ones still going
        while started > 0
            && matches!(
                tokio::time::timeout_at(deadline, done_rx.recv()).await,
                Ok(Some(()))
            )
        {
            started -= 1;
        }
        while done_rx.try_recv().is_ok() {}
        if tx.send(Ev::Flush).is_err() {
            return;
        }
        while tasks.try_join_next().is_some() {}
    }
}

async fn once(name: &str, p: &Publisher, tx: &mpsc::UnboundedSender<Ev>) {
    match sh(&p.command).output().await {
        Ok(out) if out.status.success() => match value(&out.stdout) {
            Ok(value) => {
                tx.send(Ev::Publish {
                    name: name.to_owned(),
                    value,
                    urgent: p.urgent,
                    cli: false,
                })
                .ok();
            }
            Err(e) => eprintln!("fleet: publisher {name}: invalid output: {e}"),
        },
        Ok(out) => eprintln!("fleet: publisher {name}: {}", out.status),
        Err(e) => eprintln!("fleet: publisher {name}: {e}"),
    }
}

/// a long-running publisher: a value per line; restarted with backoff
async fn follow(name: String, p: Publisher, tx: mpsc::UnboundedSender<Ev>) {
    let mut backoff = Duration::from_secs(1);
    loop {
        let started = Instant::now();
        match sh(&p.command).spawn() {
            Ok(mut child) => {
                let mut lines = BufReader::new(child.stdout.take().expect("piped")).lines();
                while let Ok(Some(line)) = lines.next_line().await {
                    if line.trim().is_empty() {
                        continue;
                    }
                    match serde_json::from_str(&line) {
                        Ok(value) => {
                            tx.send(Ev::Publish {
                                name: name.clone(),
                                value,
                                urgent: p.urgent,
                                cli: false,
                            })
                            .ok();
                        }
                        Err(e) => eprintln!("fleet: publisher {name}: invalid line: {e}"),
                    }
                }
                match child.wait().await {
                    Ok(status) => eprintln!("fleet: publisher {name} exited: {status}"),
                    Err(e) => eprintln!("fleet: publisher {name}: {e}"),
                }
            }
            Err(e) => eprintln!("fleet: publisher {name}: {e}"),
        }
        if started.elapsed() > Duration::from_secs(60) {
            backoff = Duration::from_secs(1);
        }
        tokio::time::sleep(backoff).await;
        backoff = (backoff * 2).min(Duration::from_secs(60));
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::value;

    #[test]
    fn outputs() {
        let cases: Vec<Option<serde_json::Value>> =
            [&b""[..], b"  \n", b"{\"a\": 1}\n", b"[1,", b"null"]
                .iter()
                .map(|o| value(o).ok())
                .collect();
        similar_asserts::assert_eq!(
            cases,
            vec![
                Some(json!(null)),
                Some(json!(null)),
                Some(json!({"a": 1})),
                None,
                Some(json!(null))
            ]
        );
    }
}
