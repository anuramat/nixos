//! the connection between a daemon and the hub
//!
//! JSON lines through one raw deflate stream per direction, kept for the
//! life of the connection, and sync-flushed after every write, so that a
//! write is a batch of messages that the other side can decode at once, and
//! the dictionary carries over between writes.

use std::io::{self, Write};
use std::time::Duration;

use flate2::Compression;
use flate2::write::{DeflateDecoder, DeflateEncoder};
use serde::Serialize;
use serde::de::DeserializeOwned;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::sync::{broadcast, mpsc, oneshot};

/// a line longer than this is an error: the other side is broken
const MAX_LINE: usize = 64 << 20;

pub struct Encoder(DeflateEncoder<Vec<u8>>);

impl Default for Encoder {
    fn default() -> Self {
        Self(DeflateEncoder::new(Vec::new(), Compression::default()))
    }
}

impl Encoder {
    /// the bytes of one write: the lines, each followed by a newline,
    /// compressed and sync-flushed
    ///
    /// # Panics
    /// never: it compresses into memory
    pub fn encode(&mut self, lines: &[String]) -> Vec<u8> {
        for line in lines {
            self.0.write_all(line.as_bytes()).expect("writes to memory");
            self.0.write_all(b"\n").expect("writes to memory");
        }
        self.0.flush().expect("writes to memory");
        std::mem::take(self.0.get_mut())
    }
}

pub struct Decoder {
    inner: DeflateDecoder<Vec<u8>>,
    // the start of a line that hasn't ended yet
    partial: Vec<u8>,
}

impl Default for Decoder {
    fn default() -> Self {
        Self {
            inner: DeflateDecoder::new(Vec::new()),
            partial: Vec::new(),
        }
    }
}

impl Decoder {
    /// the lines that the compressed `chunk` completes
    ///
    /// # Errors
    /// on corrupt data, or a line too long
    pub fn decode(&mut self, chunk: &[u8]) -> io::Result<Vec<String>> {
        self.inner.write_all(chunk)?;
        self.inner.flush()?;
        self.partial.append(self.inner.get_mut());
        let mut lines = Vec::new();
        let mut start = 0;
        while let Some(n) = self.partial[start..].iter().position(|&b| b == b'\n') {
            let line = &self.partial[start..start + n];
            lines.push(
                String::from_utf8(line.to_vec())
                    .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?,
            );
            start += n + 1;
        }
        self.partial.drain(..start);
        if self.partial.len() > MAX_LINE {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "line too long"));
        }
        Ok(lines)
    }
}

/// the lines of the next read that completes at least one, or None at the end
/// of the stream
///
/// # Errors
/// on a read error or corrupt data
pub async fn read_lines(
    r: &mut (impl AsyncRead + Unpin),
    dec: &mut Decoder,
) -> io::Result<Option<Vec<String>>> {
    let mut buf = vec![0; 64 << 10];
    loop {
        let n = r.read(&mut buf).await?;
        if n == 0 {
            return Ok(None);
        }
        let lines = dec.decode(&buf[..n])?;
        if !lines.is_empty() {
            return Ok(Some(lines));
        }
    }
}

/// parses a line as a message
///
/// # Errors
/// on a malformed one
pub fn parse<T: DeserializeOwned>(line: &str) -> io::Result<T> {
    serde_json::from_str(line).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))
}

/// one write
pub struct WriteCmd<T> {
    pub msgs: Vec<T>,
    /// told once the write is done
    pub done: Option<oneshot::Sender<()>>,
    /// shuts the connection down after the write
    pub close: bool,
}

impl<T> WriteCmd<T> {
    #[must_use]
    pub const fn of(msgs: Vec<T>) -> Self {
        Self {
            msgs,
            done: None,
            close: false,
        }
    }
}

/// the writing half of a connection
///
/// A write per command, each one a sync flush of the deflate stream; after
/// `ping` without a write, a `ping_msg` one; logs the traffic to `debug`,
/// prefixed `> `, while someone listens.
///
/// # Panics
/// never: the messages serialize
pub async fn writer<T: Serialize>(
    mut w: impl AsyncWrite + Unpin,
    mut enc: Encoder,
    mut rx: mpsc::UnboundedReceiver<WriteCmd<T>>,
    ping: Duration,
    ping_msg: fn() -> T,
    debug: Option<broadcast::Sender<String>>,
) {
    loop {
        let cmd = match tokio::time::timeout(ping, rx.recv()).await {
            Err(_) => WriteCmd::of(vec![ping_msg()]),
            Ok(None) => break,
            Ok(Some(cmd)) => cmd,
        };
        let lines: Vec<String> = cmd
            .msgs
            .iter()
            .map(|m| serde_json::to_string(m).expect("messages serialize"))
            .collect();
        if let Some(debug) = debug.as_ref().filter(|d| d.receiver_count() > 0) {
            for line in &lines {
                // nobody listening is fine
                debug.send(format!("> {line}")).ok();
            }
        }
        if !lines.is_empty() && w.write_all(&enc.encode(&lines)).await.is_err() {
            break;
        }
        if let Some(done) = cmd.done {
            done.send(()).ok();
        }
        if cmd.close {
            w.shutdown().await.ok();
            break;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_in_pieces() {
        let mut enc = Encoder::default();
        let mut dec = Decoder::default();
        let a = enc.encode(&["one".into(), "two".into()]);
        let b = enc.encode(&["three".into()]);
        let all: Vec<u8> = [a, b].concat();
        // fed a byte at a time, the lines still come out whole, in order
        let mut lines = Vec::new();
        for byte in all {
            lines.extend(dec.decode(&[byte]).unwrap());
        }
        similar_asserts::assert_eq!(lines, vec!["one", "two", "three"]);
    }

    #[test]
    fn every_write_decodes_at_once() {
        let mut enc = Encoder::default();
        let mut dec = Decoder::default();
        for i in 0..10 {
            let line = format!("{{\"t\":\"set\",\"key\":\"host/k\",\"value\":{i}}}");
            let bytes = enc.encode(std::slice::from_ref(&line));
            similar_asserts::assert_eq!(dec.decode(&bytes).unwrap(), vec![line]);
        }
    }

    #[test]
    fn the_dictionary_carries_over() {
        let mut enc = Encoder::default();
        let line = |i: u32| {
            format!(
                r#"{{"t":"set","seq":{i},"key":"anuramat-bgm5/hardware","value":{{"power":"balanced","battery":null,"gpu":"suspended","procs":[]}},"at":17000000{i:02}}}"#
            )
        };
        let first = enc.encode(&[line(0)]).len();
        let later: usize = (1..=10)
            .map(|i| enc.encode(&[line(i)]).len())
            .sum::<usize>()
            / 10;
        assert!(
            later * 4 < first,
            "a repeated message costs {later} B, the first {first} B"
        );
    }
}
