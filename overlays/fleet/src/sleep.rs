//! going offline before a suspend: a logind delay inhibitor, released once
//! the daemon has said `bye` on PrepareForSleep(true), and taken again on
//! PrepareForSleep(false)

use std::time::Duration;

use futures_util::StreamExt;
use tokio::sync::{mpsc, oneshot};

use crate::daemon::Ev;

#[zbus::proxy(
    interface = "org.freedesktop.login1.Manager",
    default_service = "org.freedesktop.login1",
    default_path = "/org/freedesktop/login1"
)]
trait Manager {
    fn inhibit(
        &self,
        what: &str,
        who: &str,
        why: &str,
        mode: &str,
    ) -> zbus::Result<zbus::zvariant::OwnedFd>;

    #[zbus(signal)]
    fn prepare_for_sleep(&self, start: bool) -> zbus::Result<()>;
}

/// watches logind until dropped; without it, logs that and returns
pub async fn watch(tx: mpsc::UnboundedSender<Ev>) {
    if let Err(e) = try_watch(&tx).await {
        eprintln!("fleet: no suspend handling: {e:#}");
    }
}

async fn try_watch(tx: &mpsc::UnboundedSender<Ev>) -> anyhow::Result<()> {
    let conn = zbus::Connection::system().await?;
    let manager = ManagerProxy::new(&conn).await?;
    let mut signals = manager.receive_prepare_for_sleep().await?;
    let inhibit = || manager.inhibit("sleep", "fleet", "goes offline before a suspend", "delay");
    let mut lock = Some(inhibit().await?);
    while let Some(signal) = signals.next().await {
        let start = signal.args()?.start;
        let (done, said) = oneshot::channel();
        tx.send(Ev::Sleep { start, done })?;
        if start {
            // logind waits for the inhibitor, up to its InhibitDelayMaxSec
            tokio::time::timeout(Duration::from_secs(3), said)
                .await
                .ok();
            drop(lock.take());
        } else if lock.is_none() {
            lock = Some(inhibit().await?);
        }
    }
    Ok(())
}
