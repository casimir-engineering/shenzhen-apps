//! One session's stream as blocking halves for the link's two threads: the reader takes what arrived in order, the
//! writer waits while QUIC's flow and congestion control hold its bytes. Finishing sends everything, waits (a short
//! while) for the peer to acknowledge it and to end its side, then closes the connection, as a TCP link sends FIN
//! and reads on for two seconds.

use std::io;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use quinn::{Connection, RecvStream, SendStream, VarInt};
use tokio::runtime::Handle;

/// A session's stream over QUIC, both directions.
pub struct QuicStream {
    handle: Handle,
    connection: Connection,
    send: SendStream,
    recv: RecvStream,
}

impl std::fmt::Debug for QuicStream {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("QuicStream")
    }
}

impl QuicStream {
    pub(crate) fn new(handle: Handle, connection: Connection, send: SendStream, recv: RecvStream) -> Self {
        Self { handle, connection, send, recv }
    }

    /// The peer's address (as the socket saw it: an IPv4 peer on a dual-stack socket is IPv4-mapped).
    pub fn remote_address(&self) -> SocketAddr {
        self.connection.remote_address()
    }

    /// Test builds (`netsim`): what closes the connection at once, as the network-conditions tool ends a link whose
    /// route went away.
    #[cfg(feature = "netsim")]
    pub fn closer(&self) -> impl Fn() + Send + Sync + 'static {
        let connection = self.connection.clone();
        move || connection.close(VarInt::from_u32(0), b"")
    }

    /// The reading and writing halves, for a thread each.
    pub fn split(self) -> (QuicReader, QuicWriter) {
        let ended = Arc::new(AtomicBool::new(false));
        let reader = QuicReader { handle: self.handle.clone(), recv: self.recv, ended: ended.clone() };
        let writer =
            QuicWriter { handle: self.handle, connection: self.connection, send: self.send, peer_ended: ended };
        (reader, writer)
    }
}

/// The reading half.
pub struct QuicReader {
    handle: Handle,
    recv: RecvStream,
    ended: Arc<AtomicBool>,
}

impl std::fmt::Debug for QuicReader {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("QuicReader")
    }
}

impl QuicReader {
    /// The next bytes in order, as they arrived; `None` once the peer finished, reset the stream, or the connection
    /// ended (closed, timed out, lost).
    pub fn read(&mut self) -> Option<Vec<u8>> {
        let chunk = self.handle.block_on(self.recv.read_chunk(usize::MAX, true));
        match chunk {
            Ok(Some(chunk)) => Some(Vec::from(chunk.bytes)),
            _ => {
                self.ended.store(true, Ordering::SeqCst);
                None
            }
        }
    }
}

impl Drop for QuicReader {
    fn drop(&mut self) {
        self.ended.store(true, Ordering::SeqCst);
    }
}

/// The writing half; finishing it (or dropping it) ends the connection.
pub struct QuicWriter {
    handle: Handle,
    connection: Connection,
    send: SendStream,
    peer_ended: Arc<AtomicBool>,
}

impl std::fmt::Debug for QuicWriter {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("QuicWriter")
    }
}

impl QuicWriter {
    /// Writes all of `bytes`, waiting while flow or congestion control hold them.
    pub fn write_all(&mut self, bytes: &[u8]) -> io::Result<()> {
        self.handle.block_on(self.send.write_all(bytes)).map_err(|error| match error {
            quinn::WriteError::ConnectionLost(why) => io::Error::other(format!("connection lost: {why}")),
            other => io::Error::other(other.to_string()),
        })
    }

    /// The connection's smoothed round trip now.
    pub fn rtt(&self) -> Duration {
        self.connection.rtt()
    }

    /// Everything written goes out, then the end of the stream; waits up to `linger` for the peer to acknowledge it,
    /// and up to `linger` more for the peer to end its side, then closes the connection.
    pub fn finish(mut self, linger: Duration) {
        if self.send.finish().is_ok() {
            let stopped = self.send.stopped();
            let _ = self.handle.block_on(async { tokio::time::timeout(linger, stopped).await });
        }
        let deadline = Instant::now() + linger;
        while !self.peer_ended.load(Ordering::SeqCst) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
        self.connection.close(VarInt::from_u32(0), b"");
    }
}
