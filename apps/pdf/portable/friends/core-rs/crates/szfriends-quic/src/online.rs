//! Online paths (ADR 0028 § 2, stage 2b): one UDP socket per path toward one friend, carrying QUIC and everything
//! that opens the way for it. The same socket sends the STUN requests whose answers are its candidates, the punches
//! that open both NATs, and, over the relay, TURN's requests and its ChannelData; [`OnlinePath`] hands those to its
//! owner ([`Control`]) and only QUIC to quinn, so the mapping a NAT made for STUN is the one the connection uses.
//!
//! - Demultiplexing (RFC 7983's first byte): STUN, TURN and punches start with two zero bits; QUIC v1 packets with
//!   the fixed bit (`grease_quic_bit` is off on these endpoints, so no peer clears it); from the TURN server,
//!   `0x40..0x7f` is ChannelData, unwrapped and handed to quinn as from the peer bound to its channel.
//! - Toward a peer bound to a channel, quinn's datagrams leave as ChannelData to the TURN server.
//! - Both ends pin each other's certificate (the signalling's fingerprints): the client the server's, the server the
//!   client's. The client dials every candidate at once and keeps the first connection whose handshake completes,
//!   opens the session's stream on it and writes [`STREAM_MARK`] so the server sees the stream at once.
//! - A client moves with [`OnlinePath::rebind`]: a new socket, and QUIC's path validation takes the connection there.

use std::io;
use std::net::{IpAddr, SocketAddr};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;

use quinn::{AsyncUdpSocket, VarInt};

use crate::{config, other, shared, tls, Fingerprint, PathKind, QuicStream, Shared, SERVER_NAME};

/// The client's first bytes on the session's stream: a server sees a stream only once data arrives on it, and the
/// client may be the session's responder, which writes nothing first.
const STREAM_MARK: &[u8; 4] = b"szf1";
/// A connection's stream must open and carry the mark within this once its handshake completed.
const STREAM_WAIT: Duration = Duration::from_secs(5);
/// How often a live connection's peer address is looked at (a client that moved).
const WATCH_TICK: Duration = Duration::from_millis(500);

#[path = "online_socket.rs"]
mod socket;

#[path = "online_around.rs"]
mod around;

pub use around::{
    around_failures, forget_around_failures, host_addresses, interface_may_offer, note_around, set_around_interface,
    set_route_holders,
};
pub use socket::canonical;
use socket::{path_socket, Mux, PathSocket};

/// What a path reports, on the runtime's thread (hand it to a channel).
#[derive(Debug)]
pub enum PathEvent {
    /// The session's stream, on the first connection both ends validated.
    Stream(QuicStream),
    /// No connection within the time given.
    Failed,
    /// The live connection ended (closed by the peer, lost, timed out).
    Closed,
    /// The live connection's peer address changed: the peer moved and path validation took the connection there.
    PeerMoved,
}

pub type Events = Arc<dyn Fn(PathEvent) + Send + Sync>;
/// A datagram that is not QUIC (STUN, TURN, a punch) and where it came from, on the runtime's thread.
pub type Control = Arc<dyn Fn(SocketAddr, &[u8]) + Send + Sync>;

/// The connection a path carries, and whether it is over.
#[derive(Default)]
struct State {
    won: AtomicBool,
    ended: AtomicBool,
    connection: Mutex<Option<quinn::Connection>>,
    tasks: Mutex<Vec<tokio::task::JoinHandle<()>>>,
}

/// One path toward one friend: a socket, its endpoint, and at most one connection.
pub struct OnlinePath {
    shared: Arc<Shared>,
    endpoint: quinn::Endpoint,
    socket: Mutex<Arc<PathSocket>>,
    mux: Arc<Mux>,
    kind: PathKind,
    bind: SocketAddr,
    events: Events,
    state: Arc<State>,
}

impl std::fmt::Debug for OnlinePath {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OnlinePath").field("kind", &self.kind).finish()
    }
}

impl OnlinePath {
    /// A path of `kind` on a new socket bound to `bind` (port 0: any).
    pub fn open(kind: PathKind, bind: SocketAddr, control: Control, events: Events) -> io::Result<Self> {
        let shared = shared()?;
        let mux = Arc::new(Mux { control, relay: RwLock::default() });
        let socket = path_socket(&shared, bind, kind, mux.clone())?;
        let mut endpoint_config = quinn::EndpointConfig::default();
        endpoint_config.grease_quic_bit(false);
        let endpoint = {
            let _context = shared.handle.enter();
            let abstract_socket: Arc<dyn AsyncUdpSocket> = socket.clone();
            quinn::Endpoint::new_with_abstract_socket(
                endpoint_config,
                None,
                abstract_socket,
                Arc::new(quinn::TokioRuntime),
            )?
        };
        Ok(Self { shared, endpoint, socket: Mutex::new(socket), mux, kind, bind, events, state: Arc::default() })
    }

    pub fn kind(&self) -> PathKind {
        self.kind
    }

    /// The interface this path's socket is bound to, around this side's VPN; `None` when it follows the routes.
    pub fn around(&self) -> Option<std::num::NonZeroU32> {
        self.socket.lock().unwrap_or_else(|e| e.into_inner()).around
    }

    /// This path's socket address (as bound: the unspecified address when bound to all).
    pub fn local_address(&self) -> io::Result<SocketAddr> {
        self.socket.lock().unwrap_or_else(|e| e.into_inner()).local_addr()
    }

    /// One datagram that is not QUIC (STUN, TURN, a punch) from this path's socket.
    pub fn send(&self, to: SocketAddr, bytes: &[u8]) -> io::Result<()> {
        let socket = self.socket.lock().unwrap_or_else(|e| e.into_inner()).clone();
        let _context = self.shared.handle.enter();
        socket.send_raw(to, bytes)
    }

    /// The TURN server whose answers and ChannelData this path takes.
    pub fn set_relay_server(&self, server: SocketAddr) {
        self.mux.relay.write().unwrap_or_else(|e| e.into_inner()).server = Some(canonical(server));
    }

    /// QUIC toward `peer` goes as ChannelData on `channel` through the TURN server, and comes back from it.
    pub fn bind_channel(&self, peer: SocketAddr, channel: u16) {
        let mut relay = self.mux.relay.write().unwrap_or_else(|e| e.into_inner());
        relay.channels.insert(canonical(peer), channel);
        relay.peers.insert(channel, canonical(peer));
    }

    fn spawn(&self, task: impl std::future::Future<Output = ()> + Send + 'static) {
        let handle = self.shared.handle.spawn(task);
        self.state.tasks.lock().unwrap_or_else(|e| e.into_inner()).push(handle);
    }

    /// Server: takes the first connection from the client whose certificate has `client`'s fingerprint and whose
    /// stream carries the mark; [`PathEvent::Failed`] when none came within `within`.
    pub fn serve(&self, client: Fingerprint, within: Duration) -> io::Result<()> {
        let crypto = tls::server_crypto_pinned(&self.shared.identity, client).map_err(other)?;
        let crypto = quinn::crypto::rustls::QuicServerConfig::try_from(crypto).map_err(other)?;
        let mut server = quinn::ServerConfig::with_crypto(Arc::new(crypto));
        server.transport_config(config::transport_online(1, self.kind == PathKind::Relay));
        self.endpoint.set_server_config(Some(server));
        let (endpoint, state, events, handle) =
            (self.endpoint.clone(), self.state.clone(), self.events.clone(), self.shared.handle.clone());
        self.spawn(async move {
            let deadline = tokio::time::Instant::now() + within;
            loop {
                let incoming = match tokio::time::timeout_at(deadline, endpoint.accept()).await {
                    Ok(Some(incoming)) => incoming,
                    Ok(None) => return,
                    Err(_) => {
                        if !state.won.load(Ordering::SeqCst) && !state.ended.load(Ordering::SeqCst) {
                            endpoint.set_server_config(None);
                            events(PathEvent::Failed);
                        }
                        return;
                    }
                };
                if state.won.load(Ordering::SeqCst) {
                    incoming.refuse();
                    continue;
                }
                let (endpoint, state, events, handle) =
                    (endpoint.clone(), state.clone(), events.clone(), handle.clone());
                tokio::spawn(async move {
                    let accepted = tokio::time::timeout(STREAM_WAIT, async {
                        let connection = incoming.await.ok()?;
                        let (send, mut recv) = connection.accept_bi().await.ok()?;
                        let mut mark = [0u8; 4];
                        recv.read_exact(&mut mark).await.ok()?;
                        (mark == *STREAM_MARK).then_some((connection, send, recv))
                    });
                    let Some((connection, send, recv)) = accepted.await.ok().flatten() else { return };
                    if state.won.swap(true, Ordering::SeqCst) || state.ended.load(Ordering::SeqCst) {
                        connection.close(VarInt::from_u32(0), b"");
                        return;
                    }
                    endpoint.set_server_config(None);
                    carry(connection, send, recv, state, events, handle);
                });
            }
        });
        Ok(())
    }

    /// Client: connects to every one of `candidates` at once, pinning the server's certificate to `server`, and keeps
    /// the first whose handshake completes; [`PathEvent::Failed`] when none did within `within`, or as soon as every
    /// candidate's handshake failed.
    pub fn dial(&self, candidates: &[SocketAddr], server: Fingerprint, within: Duration) -> io::Result<()> {
        let crypto = tls::client_crypto(Some(server), Some(&self.shared.identity)).map_err(other)?;
        let crypto = quinn::crypto::rustls::QuicClientConfig::try_from(crypto).map_err(other)?;
        let mut client = quinn::ClientConfig::new(Arc::new(crypto));
        client.transport_config(config::transport_online(0, self.kind == PathKind::Relay));
        let deadline = tokio::time::Instant::now() + within;
        // Candidates whose handshake may still complete; the last one to fail fails the path.
        let left = Arc::new(AtomicUsize::new(candidates.len()));
        let fail_if_last = |left: &AtomicUsize, state: &State, events: &Events| {
            if left.fetch_sub(1, Ordering::SeqCst) == 1
                && !state.won.load(Ordering::SeqCst)
                && !state.ended.swap(true, Ordering::SeqCst)
            {
                events(PathEvent::Failed);
            }
        };
        for &candidate in candidates {
            let connecting = {
                let _context = self.shared.handle.enter();
                match self.endpoint.connect_with(client.clone(), candidate, SERVER_NAME) {
                    Ok(connecting) => connecting,
                    Err(_) => {
                        fail_if_last(&left, &self.state, &self.events);
                        continue;
                    }
                }
            };
            let (state, events, handle) = (self.state.clone(), self.events.clone(), self.shared.handle.clone());
            let left = left.clone();
            self.spawn(async move {
                let connection = match tokio::time::timeout_at(deadline, connecting).await {
                    Ok(Ok(connection)) => connection,
                    Ok(Err(_)) => return fail_if_last(&left, &state, &events),
                    Err(_) => return,
                };
                if state.won.swap(true, Ordering::SeqCst) || state.ended.load(Ordering::SeqCst) {
                    connection.close(VarInt::from_u32(0), b"");
                    return;
                }
                let opened = tokio::time::timeout(STREAM_WAIT, async {
                    let (mut send, recv) = connection.open_bi().await.ok()?;
                    send.write_all(STREAM_MARK).await.ok()?;
                    Some((send, recv))
                });
                match opened.await.ok().flatten() {
                    Some((send, recv)) => carry(connection, send, recv, state, events, handle),
                    None => {
                        connection.close(VarInt::from_u32(0), b"");
                        if !state.ended.load(Ordering::SeqCst) {
                            events(PathEvent::Failed);
                        }
                    }
                }
            });
        }
        let (state, events) = (self.state.clone(), self.events.clone());
        self.spawn(async move {
            tokio::time::sleep_until(deadline).await;
            if !state.won.load(Ordering::SeqCst) && !state.ended.load(Ordering::SeqCst) {
                state.ended.store(true, Ordering::SeqCst);
                events(PathEvent::Failed);
            }
        });
        Ok(())
    }

    /// Client: a new socket on the same kind of address, and the live connection follows it (QUIC's path
    /// validation; the server sees the new address once a datagram from it arrives).
    pub fn rebind(&self) -> io::Result<()> {
        let bind = SocketAddr::new(self.bind.ip(), 0);
        let socket = path_socket(&self.shared, bind, self.kind, self.mux.clone())?;
        let abstract_socket: Arc<dyn AsyncUdpSocket> = socket.clone();
        {
            let _context = self.shared.handle.enter();
            self.endpoint.rebind_abstract(abstract_socket)?;
        }
        *self.socket.lock().unwrap_or_else(|e| e.into_inner()) = socket;
        Ok(())
    }

    /// The live connection's peer and this side's address on it, when it runs.
    pub fn connection_addresses(&self) -> Option<(SocketAddr, Option<IpAddr>)> {
        let connection = self.state.connection.lock().unwrap_or_else(|e| e.into_inner());
        // A dual-stack socket reports an IPv4 destination as IPv4-mapped: both canonical, as the candidates are.
        connection
            .as_ref()
            .map(|c| (canonical(c.remote_address()), c.local_ip().map(|ip| canonical((ip, 0).into()).ip())))
    }

    pub fn carries(&self) -> bool {
        self.state.connection.lock().unwrap_or_else(|e| e.into_inner()).is_some()
    }

    /// Ends everything: the connection, the endpoint, its tasks. Reports nothing more.
    pub fn close(&self) {
        self.state.ended.store(true, Ordering::SeqCst);
        for task in self.state.tasks.lock().unwrap_or_else(|e| e.into_inner()).drain(..) {
            task.abort();
        }
        if let Some(connection) = self.state.connection.lock().unwrap_or_else(|e| e.into_inner()).take() {
            connection.close(VarInt::from_u32(0), b"");
        }
        self.endpoint.set_server_config(None);
        self.endpoint.close(VarInt::from_u32(0), b"");
    }
}

impl Drop for OnlinePath {
    fn drop(&mut self) {
        self.close();
    }
}

/// The winning connection: kept, watched (its end, its peer moving), and its stream handed over.
fn carry(
    connection: quinn::Connection,
    send: quinn::SendStream,
    recv: quinn::RecvStream,
    state: Arc<State>,
    events: Events,
    handle: tokio::runtime::Handle,
) {
    *state.connection.lock().unwrap_or_else(|e| e.into_inner()) = Some(connection.clone());
    let watched = connection.clone();
    let watch_state = state.clone();
    let watch_events = events.clone();
    let watcher = handle.spawn(async move {
        let mut peer = watched.remote_address();
        loop {
            if tokio::time::timeout(WATCH_TICK, watched.closed()).await.is_ok() {
                if !watch_state.ended.swap(true, Ordering::SeqCst) {
                    watch_events(PathEvent::Closed);
                }
                return;
            }
            let now = watched.remote_address();
            if now != peer {
                peer = now;
                watch_events(PathEvent::PeerMoved);
            }
        }
    });
    state.tasks.lock().unwrap_or_else(|e| e.into_inner()).push(watcher);
    events(PathEvent::Stream(QuicStream::new(handle, connection, send, recv)));
}
