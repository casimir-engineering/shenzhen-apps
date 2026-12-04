//! Friends sessions over QUIC (ADR 0028 § 2): quinn with rustls on ring, quinn's BBR, ALPN `szf/1`, one self-signed
//! certificate per helper run and no WebPKI. A session runs over one bidirectional QUIC stream exactly as over TCP:
//! the Noise session, frames, lanes and the session race above do not change.
//!
//! quinn needs tokio: one small current-thread runtime runs on a thread of its own here (`szfriends-quic`), started on
//! first use; every other thread of the core stays on std threads and channels. What this crate hands out blocks the
//! calling thread ([`QuicStream`]'s halves, [`connect`]) while the runtime's thread drives the sockets.
//!
//! - [`listen`]: one UDP socket taking connections, each handed over as a [`QuicStream`] once its peer opened the
//!   session's stream; handshakes in progress are capped.
//! - [`connect`]: dials an address and opens the stream, on a LAN with any certificate.
//! - [`online::OnlinePath`]: online (stage 2b), one socket per path toward a friend carrying the STUN, punches and
//!   TURN that open the way and the connection itself, both ends pinned to the fingerprints the authenticated
//!   signalling carried.

mod config;
#[cfg(feature = "netsim")]
pub mod netsim;
pub mod online;
mod stream;
mod tls;

use std::collections::HashMap;
use std::io;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

pub use config::{IDLE_TIMEOUT, KEEP_ALIVE};
pub use stream::{QuicReader, QuicStream, QuicWriter};
pub use tls::{fingerprint, Fingerprint, ALPN};

/// A connection must finish its handshake and open its stream within this, or it is dropped.
const ACCEPT_TIMEOUT: Duration = Duration::from_secs(10);
/// Handshakes one listener runs at once; more are refused at once (the session's admission limits come after).
const PENDING_MAX: usize = 16;
/// The name a client asks for; nobody checks it.
const SERVER_NAME: &str = "szf";

/// What an online path carries, for the network-conditions tool of test builds (its datagrams are that kind's).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PathKind {
    Internet,
    Relay,
}

/// The runtime's handle, this run's certificate, and the sockets dials go out of (one per address family and scope).
struct Shared {
    handle: tokio::runtime::Handle,
    identity: tls::Identity,
    server: quinn::ServerConfig,
    client: quinn::ClientConfig,
    clients: Mutex<HashMap<(bool, bool), quinn::Endpoint>>,
}

static SHARED: Mutex<Option<Arc<Shared>>> = Mutex::new(None);

fn other(error: impl std::fmt::Display) -> io::Error {
    io::Error::other(error.to_string())
}

fn client_config(pin: Option<Fingerprint>) -> io::Result<quinn::ClientConfig> {
    let crypto = quinn::crypto::rustls::QuicClientConfig::try_from(tls::client_crypto(pin, None).map_err(other)?);
    let mut config = quinn::ClientConfig::new(Arc::new(crypto.map_err(other)?));
    config.transport_config(config::transport(0));
    Ok(config)
}

fn shared() -> io::Result<Arc<Shared>> {
    let mut slot = SHARED.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(shared) = slot.as_ref() {
        return Ok(shared.clone());
    }
    let identity = tls::Identity::generate().map_err(other)?;
    let crypto = quinn::crypto::rustls::QuicServerConfig::try_from(tls::server_crypto(&identity).map_err(other)?);
    let mut server = quinn::ServerConfig::with_crypto(Arc::new(crypto.map_err(other)?));
    server.transport_config(config::transport(1));
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
    let handle = runtime.handle().clone();
    std::thread::Builder::new()
        .name("szfriends-quic".into())
        .spawn(move || runtime.block_on(std::future::pending::<()>()))?;
    let shared = Arc::new(Shared {
        handle,
        identity,
        server,
        client: client_config(None)?,
        clients: Mutex::new(HashMap::new()),
    });
    *slot = Some(shared.clone());
    Ok(shared)
}

/// This run's certificate fingerprint: what online signalling carries for the peer to pin (stage 2b).
pub fn local_fingerprint() -> io::Result<Fingerprint> {
    Ok(shared()?.identity.fingerprint)
}

/// A UDP socket bound to `address` with large kernel buffers; dual-stack when it is IPv6's unspecified address.
fn udp_socket(address: SocketAddr) -> io::Result<std::net::UdpSocket> {
    use socket2::{Domain, Protocol, Socket, Type};
    let socket = Socket::new(Domain::for_address(address), Type::DGRAM, Some(Protocol::UDP))?;
    if address.is_ipv6() && address.ip().is_unspecified() {
        let _ = socket.set_only_v6(false);
    }
    let _ = socket.set_recv_buffer_size(config::SOCKET_BUFFER);
    let _ = socket.set_send_buffer_size(config::SOCKET_BUFFER);
    socket.bind(&address.into())?;
    Ok(socket.into())
}

fn endpoint(shared: &Shared, address: SocketAddr, server: Option<quinn::ServerConfig>) -> io::Result<quinn::Endpoint> {
    let socket = udp_socket(address)?;
    let _context = shared.handle.enter();
    // A test build's network conditions act on every datagram (`netsim.rs`).
    #[cfg(feature = "netsim")]
    {
        use quinn::Runtime;
        let runtime = Arc::new(quinn::TokioRuntime);
        let socket = netsim::wrap(runtime.wrap_udp_socket(socket)?, None);
        quinn::Endpoint::new_with_abstract_socket(quinn::EndpointConfig::default(), server, socket, runtime)
    }
    #[cfg(not(feature = "netsim"))]
    quinn::Endpoint::new(quinn::EndpointConfig::default(), server, socket, Arc::new(quinn::TokioRuntime))
}

impl Shared {
    /// The socket dials to `address` go out of: loopback ones from loopback, so a test network meets no firewall.
    fn client_for(&self, address: SocketAddr) -> io::Result<quinn::Endpoint> {
        let key = (address.is_ipv6(), address.ip().is_loopback());
        let mut clients = self.clients.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(endpoint) = clients.get(&key) {
            return Ok(endpoint.clone());
        }
        let local: IpAddr = match key {
            (false, true) => Ipv4Addr::LOCALHOST.into(),
            (false, false) => Ipv4Addr::UNSPECIFIED.into(),
            (true, true) => Ipv6Addr::LOCALHOST.into(),
            (true, false) => Ipv6Addr::UNSPECIFIED.into(),
        };
        let endpoint = endpoint(self, SocketAddr::new(local, 0), None)?;
        clients.insert(key, endpoint.clone());
        Ok(endpoint)
    }
}

/// Connects to `address` and opens the session's stream, within `timeout`. `pin`: only a server whose certificate
/// has this fingerprint (online); `None` takes any (a LAN, where the Noise session authenticates the peer).
pub fn connect(address: SocketAddr, pin: Option<Fingerprint>, timeout: Duration) -> io::Result<QuicStream> {
    let shared = shared()?;
    let endpoint = shared.client_for(address)?;
    let config = match pin {
        None => shared.client.clone(),
        Some(_) => client_config(pin)?,
    };
    let handle = shared.handle.clone();
    shared.handle.block_on(async move {
        let opened = tokio::time::timeout(timeout, async {
            let connection =
                endpoint.connect_with(config, address, SERVER_NAME).map_err(other)?.await.map_err(other)?;
            let (send, recv) = connection.open_bi().await.map_err(other)?;
            Ok::<_, io::Error>(QuicStream::new(handle, connection, send, recv))
        });
        opened.await.unwrap_or_else(|_| Err(io::Error::new(io::ErrorKind::TimedOut, "no QUIC handshake in time")))
    })
}

/// What a listener does with each connection whose peer opened its stream: called on the runtime's thread, so it
/// must return at once (hand the stream to a channel).
pub type OnStream = Box<dyn Fn(QuicStream) + Send + Sync>;

/// One UDP socket taking connections; dropping it takes no more, while the connections it took run on.
pub struct Listener {
    endpoint: quinn::Endpoint,
    accepting: tokio::task::JoinHandle<()>,
    port: u16,
}

impl std::fmt::Debug for Listener {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Listener").field("port", &self.port).finish()
    }
}

impl Listener {
    pub fn port(&self) -> u16 {
        self.port
    }
}

impl Drop for Listener {
    fn drop(&mut self) {
        self.accepting.abort();
        self.endpoint.set_server_config(None);
    }
}

/// Listens on `address` (port 0: any free one).
pub fn listen(address: SocketAddr, on_stream: OnStream) -> io::Result<Listener> {
    let shared = shared()?;
    let endpoint = endpoint(&shared, address, Some(shared.server.clone()))?;
    let port = endpoint.local_addr()?.port();
    let handle = shared.handle.clone();
    let accepting = shared.handle.spawn(accept_loop(endpoint.clone(), Arc::new(on_stream), handle));
    Ok(Listener { endpoint, accepting, port })
}

async fn accept_loop(endpoint: quinn::Endpoint, on_stream: Arc<OnStream>, handle: tokio::runtime::Handle) {
    let pending = Arc::new(AtomicUsize::new(0));
    while let Some(incoming) = endpoint.accept().await {
        if pending.load(Ordering::SeqCst) >= PENDING_MAX {
            incoming.refuse();
            continue;
        }
        pending.fetch_add(1, Ordering::SeqCst);
        let (pending, on_stream, handle) = (pending.clone(), on_stream.clone(), handle.clone());
        tokio::spawn(async move {
            let accepted = tokio::time::timeout(ACCEPT_TIMEOUT, async {
                let connection = incoming.await.ok()?;
                let (send, recv) = connection.accept_bi().await.ok()?;
                Some(QuicStream::new(handle, connection, send, recv))
            });
            let accepted = accepted.await.ok().flatten();
            pending.fetch_sub(1, Ordering::SeqCst);
            if let Some(stream) = accepted {
                on_stream(stream);
            }
        });
    }
}
