//! Friends protocol 3 on every IP path (ADR 0028 § 2; iroh since the owner's decision of 2026-12-05): one iroh
//! endpoint per helper run (`szfriends-iroh`) takes the sessions of LAN, direct Wi-Fi and, online, the Internet and the
//! relay, beside the TCP listeners and data channels that protocol 1 and 2 peers still use.
//!
//! - **Who is who.** Each device has an iroh secret key kept in its state directory ([`KEY_FILE`], never shown); its
//!   public half, the endpoint id, goes to friends and our other devices in STATUS (inner tags 12 and 13, with the
//!   endpoint's direct addresses) inside the authenticated session. The [`book`] keeps, per Friends identity, the
//!   endpoint id and addresses it last said. A device is dialled over iroh only once its endpoint id is known, and a
//!   connection whose iroh peer is not the one bound to the identity it authenticates as is closed (`service`).
//! - **LAN.** DNS-SD entries carry the endpoint's UDP port as `q=<port>` (never the endpoint id: entries rotate, an
//!   id would not). A dial to a device whose endpoint id is known goes over iroh to the entry's addresses at that port,
//!   and over TCP [`TCP_AFTER`] later if iroh has not connected; the first connection carries the session.
//! - **Incoming.** Every connection whose peer opened its stream meets the same admission as a TCP one
//!   (`Event::Accepted`), unless the online driver waits for that peer (`claim`).

use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::path::{Path, PathBuf};
#[cfg(feature = "quic")]
use std::sync::mpsc::channel;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use szfriends_core::nearby::txt::admission_key;
use szfriends_core::wire::RouteMethod;

use super::stream::LinkStream;
use super::{Event, Sink};

#[cfg(feature = "quic")]
pub use szfriends_iroh::{EndpointId, PeerAddr, QuicStream, Via};
#[cfg(not(feature = "quic"))]
pub type EndpointId = [u8; 32];
/// Where a peer's iroh endpoint may be reached (without protocol 3, never dialled).
#[cfg(not(feature = "quic"))]
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PeerAddr {
    pub id: EndpointId,
    pub direct: Vec<SocketAddr>,
    pub relay: Option<String>,
}

/// A test home plays a helper without protocol 3 (no `q=`, no iroh dials, no bit 10) with `SZFRIENDS_TEST_QUIC=0`.
pub const ENV_TEST_QUIC: &str = "SZFRIENDS_TEST_QUIC";
/// How long a dial gives iroh alone before TCP starts beside it.
pub const TCP_AFTER: Duration = Duration::from_millis(300);
/// An iroh connection to a nearby device within this; TCP has started long before.
#[cfg(feature = "quic")]
const QUIC_TIMEOUT: Duration = Duration::from_secs(4);
/// The device's iroh secret key, in its state directory.
pub const KEY_FILE: &str = "iroh.key";
/// What the book keeps, in the state directory.
const BOOK_FILE: &str = "iroh-peers";

/// Whether this helper speaks protocol 3: built with it, and not switched off in a test home. Not on Windows yet: a
/// UDP socket there may meet a firewall prompt the TCP-only installer rule does not prevent (ADR 0015 § 15).
pub fn enabled(test_home: bool) -> bool {
    cfg!(feature = "quic")
        && !cfg!(windows)
        && !(test_home && std::env::var_os(ENV_TEST_QUIC).is_some_and(|v| v == "0"))
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

/// What each device said about its iroh endpoint, by the Friends identity its sessions authenticate.
pub mod book {
    use super::*;

    /// One device's endpoint.
    #[derive(Clone, Debug, Default, PartialEq, Eq)]
    pub struct Peer {
        pub id: EndpointId,
        pub addrs: Vec<SocketAddr>,
    }

    struct Book {
        path: Option<PathBuf>,
        peers: HashMap<[u8; 32], Peer>,
    }

    static BOOK: Mutex<Option<Book>> = Mutex::new(None);

    fn parse(line: &str) -> Option<([u8; 32], Peer)> {
        let mut parts = line.split(' ');
        let identity = <[u8; 32]>::try_from(hex::decode(parts.next()?).ok()?).ok()?;
        let id = <[u8; 32]>::try_from(hex::decode(parts.next()?).ok()?).ok()?;
        let addrs = parts.next().unwrap_or("").split(',').filter_map(|a| a.parse().ok()).collect();
        Some((identity, Peer { id, addrs }))
    }

    /// Reads the state directory's book (once per run).
    pub fn load(state_dir: &Path) {
        let path = state_dir.join(BOOK_FILE);
        let text = std::fs::read_to_string(&path).unwrap_or_default();
        let peers = text.lines().filter_map(parse).collect();
        *lock(&BOOK) = Some(Book { path: Some(path), peers });
    }

    /// What `identity`'s device said last.
    pub fn get(identity: &[u8; 32]) -> Option<Peer> {
        lock(&BOOK).as_ref()?.peers.get(identity).cloned()
    }

    /// `identity`'s device said this in an authenticated session: kept, and written when it changed.
    pub fn learn(identity: [u8; 32], peer: Peer) {
        let mut slot = lock(&BOOK);
        let book = slot.get_or_insert_with(|| Book { path: None, peers: HashMap::new() });
        if book.peers.get(&identity) == Some(&peer) {
            return;
        }
        book.peers.insert(identity, peer);
        let Some(path) = &book.path else { return };
        let mut text = String::new();
        for (identity, peer) in &book.peers {
            let addrs: Vec<String> = peer.addrs.iter().map(SocketAddr::to_string).collect();
            text.push_str(&format!("{} {} {}\n", hex::encode(identity), hex::encode(peer.id), addrs.join(",")));
        }
        let temporary = path.with_extension("new");
        if std::fs::write(&temporary, text).is_ok() {
            let _ = std::fs::rename(&temporary, path);
        }
    }
}

/// Which device each pending dial is for, by the endpoint the dial names ("n:<entry>" or the entry alone), so the
/// adapter can dial over iroh.
static EXPECTED: Mutex<Option<HashMap<String, [u8; 32]>>> = Mutex::new(None);

fn entry_name(endpoint: &str) -> &str {
    endpoint.strip_prefix("n:").unwrap_or(endpoint)
}

/// A dial to `endpoint` is for the device that authenticates as `identity` (when known).
pub fn expect(endpoint: &str, identity: Option<[u8; 32]>) {
    let mut slot = lock(&EXPECTED);
    let map = slot.get_or_insert_with(HashMap::new);
    match identity {
        Some(identity) => map.insert(entry_name(endpoint).to_owned(), identity),
        None => map.remove(entry_name(endpoint)),
    };
}

/// The device a dial to `endpoint` is for, when the book knows its endpoint.
pub fn expected(endpoint: &str) -> Option<book::Peer> {
    let identity = *lock(&EXPECTED).as_ref()?.get(entry_name(endpoint))?;
    book::get(&identity)
}

/// The addresses to dial `peer` at on a LAN: the entry's addresses at its `q=` port, then what the device said in
/// STATUS of its own on a private network (the entry's may be missing or stale).
pub fn lan_peer(peer: &book::Peer, entry: &[IpAddr], port: Option<u16>) -> PeerAddr {
    let mut direct: Vec<SocketAddr> = match port {
        Some(port) => entry.iter().map(|ip| SocketAddr::new(*ip, port)).collect(),
        None => Vec::new(),
    };
    for address in &peer.addrs {
        if is_local(address.ip()) && !direct.contains(address) {
            direct.push(*address);
        }
    }
    PeerAddr { id: peer.id, direct, relay: None }
}

/// A private, link-local or loopback address: a LAN or a direct link, never the Internet.
pub fn is_local(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => v4.is_private() || v4.is_link_local() || v4.is_loopback(),
        IpAddr::V6(v6) => match v6.to_ipv4_mapped() {
            Some(v4) => is_local(IpAddr::V4(v4)),
            None => v6.is_loopback() || (v6.segments()[0] & 0xffc0) == 0xfe80 || (v6.segments()[0] & 0xfe00) == 0xfc00,
        },
    }
}

/// Direct Wi-Fi links this device hosts or joined (their own addresses), so a connection over one counts as that
/// route: one address per link, its /24 (IPv4) or interface (IPv6 link-local) being the link's.
static DIRECT_LINKS: Mutex<Vec<IpAddr>> = Mutex::new(Vec::new());

/// A direct Wi-Fi link with this device's address `ip` is up (`on`) or gone.
pub fn direct_link(ip: IpAddr, on: bool) {
    let mut links = lock(&DIRECT_LINKS);
    links.retain(|l| *l != ip);
    if on {
        links.push(ip);
    }
}

fn on_direct_link(peer: SocketAddr) -> bool {
    let links = lock(&DIRECT_LINKS);
    links.iter().any(|link| match (link, peer) {
        (IpAddr::V4(link), SocketAddr::V4(peer)) => link.octets()[..3] == peer.ip().octets()[..3],
        (IpAddr::V6(_), SocketAddr::V6(peer)) => (peer.ip().segments()[0] & 0xffc0) == 0xfe80,
        _ => false,
    })
}

/// How an incoming connection counts nearby: its route, and the key its address counts under for admission.
#[cfg(feature = "quic")]
fn nearby_route(stream: &QuicStream) -> (RouteMethod, Option<String>) {
    let from = stream.remote_address();
    let scope = match from {
        SocketAddr::V6(v6) => v6.scope_id(),
        SocketAddr::V4(_) => 0,
    };
    let peer_to_peer = on_direct_link(from) || peer_to_peer_interface(&from);
    let route = if peer_to_peer { RouteMethod::PeerToPeerWifi } else { RouteMethod::Lan };
    (route, Some(admission_key(from.ip(), scope)))
}

/// A Mac's AWDL interface.
#[cfg(all(feature = "quic", target_os = "macos"))]
fn peer_to_peer_interface(from: &SocketAddr) -> bool {
    crate::macos::nearby::is_peer_to_peer(from)
}

#[cfg(all(feature = "quic", not(target_os = "macos")))]
fn peer_to_peer_interface(_from: &SocketAddr) -> bool {
    false
}

/// What takes incoming connections before the nearby admission does: the online driver, for peers it waits for.
#[cfg(feature = "quic")]
pub type Claim = Box<dyn Fn(QuicStream) -> Option<QuicStream> + Send + Sync>;
#[cfg(feature = "quic")]
static CLAIM: Mutex<Option<Arc<Claim>>> = Mutex::new(None);

/// Installs (or removes) what takes incoming connections first.
#[cfg(feature = "quic")]
pub fn set_claim(claim: Option<Claim>) {
    *lock(&CLAIM) = claim.map(Arc::new);
}

/// Reads the device's iroh secret key from its state directory, making one on a first start.
#[cfg(feature = "quic")]
fn secret_key(state_dir: &Path) -> std::io::Result<[u8; 32]> {
    let path = state_dir.join(KEY_FILE);
    if let Ok(bytes) = std::fs::read(&path) {
        if let Ok(key) = <[u8; 32]>::try_from(bytes.as_slice()) {
            return Ok(key);
        }
    }
    let mut key = [0u8; 32];
    szfriends_core::crypto::random_bytes(&mut key);
    let temporary = path.with_extension("new");
    {
        use std::io::Write;
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create(true).truncate(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        options.open(&temporary)?.write_all(&key)?;
    }
    std::fs::rename(&temporary, &path)?;
    Ok(key)
}

/// Starts the endpoint for this run: connections it takes go to `sink` as `Event::Accepted` (route by the path they
/// came on), unless the online driver claims them. `loopback`: a test home on a loopback network. The UDP port, or
/// `None` when the endpoint could not start (protocol 3 is then off for the run: no `q=`, no iroh dials).
#[cfg(feature = "quic")]
pub fn start(state_dir: &Path, loopback: bool, sink: Arc<Sink>) -> Option<u16> {
    book::load(state_dir);
    let secret = secret_key(state_dir).inspect_err(|e| crate::log!("iroh: no key ({e}): protocol 3 is off")).ok()?;
    let on_stream: szfriends_iroh::OnStream = Box::new(move |stream| {
        let claim = lock(&CLAIM).clone();
        let stream = match claim {
            Some(claim) => match claim(stream) {
                Some(stream) => stream,
                None => return,
            },
            None => stream,
        };
        let (route, address) = nearby_route(&stream);
        let listener = "iroh".to_owned();
        sink(Event::Accepted { stream: LinkStream::Quic(stream), route, public: false, listener, address });
    });
    let config = szfriends_iroh::Config { secret, port: 0, loopback, relay: None };
    match szfriends_iroh::start(config, on_stream) {
        Ok(port) => {
            crate::log!("iroh endpoint on UDP port {port}");
            Some(port)
        }
        Err(error) => {
            crate::log!("iroh: the endpoint did not start ({error}): protocol 3 is off");
            None
        }
    }
}

#[cfg(not(feature = "quic"))]
pub fn start(_state_dir: &Path, _loopback: bool, _sink: Arc<Sink>) -> Option<u16> {
    None
}

/// The endpoint's UDP port, while it runs (the entries' `q=`).
pub fn port() -> Option<u16> {
    #[cfg(feature = "quic")]
    return szfriends_iroh::port();
    #[cfg(not(feature = "quic"))]
    None
}

/// The network changed: iroh looks at its paths again at once.
pub fn network_changed() {
    #[cfg(feature = "quic")]
    szfriends_iroh::network_changed();
}

/// This device's endpoint id and direct addresses, while the endpoint runs (STATUS's tags 12 and 13).
pub fn local() -> Option<(EndpointId, Vec<SocketAddr>)> {
    #[cfg(feature = "quic")]
    {
        let id = szfriends_iroh::local_id()?;
        return Some((id, szfriends_iroh::direct_addresses()));
    }
    #[cfg(not(feature = "quic"))]
    None
}

/// Connects to the first of `tcp` that answers, or over iroh to `peer`, iroh first and TCP [`TCP_AFTER`] later (at
/// once when iroh fails sooner); the first connection wins and the other is dropped. `label` names the dial in the
/// log. `None` when neither connects.
#[cfg(feature = "quic")]
pub fn connect(tcp: Vec<SocketAddr>, peer: Option<PeerAddr>, timeout: Duration, label: &str) -> Option<LinkStream> {
    match peer.filter(|_| szfriends_iroh::running()) {
        Some(peer) => race(tcp, peer, timeout, label),
        None => tcp_only(&tcp, timeout, label),
    }
}

#[cfg(not(feature = "quic"))]
pub fn connect(tcp: Vec<SocketAddr>, _peer: Option<PeerAddr>, timeout: Duration, label: &str) -> Option<LinkStream> {
    tcp_only(&tcp, timeout, label)
}

/// Over iroh alone, within the handshake's own limit: for a platform that dials TCP itself beside it (a Mac's
/// Network.framework). `None` when it does not connect.
#[cfg(feature = "quic")]
pub fn connect_quic(peer: &PeerAddr, label: &str) -> Option<LinkStream> {
    match szfriends_iroh::connect(peer, QUIC_TIMEOUT) {
        Ok(stream) => Some(LinkStream::Quic(stream)),
        Err(error) => {
            crate::log!("{label}: iroh to {} address(es) did not connect: {error}", peer.direct.len());
            None
        }
    }
}

#[cfg(not(feature = "quic"))]
pub fn connect_quic(_peer: &PeerAddr, _label: &str) -> Option<LinkStream> {
    None
}

fn tcp_only(tcp: &[SocketAddr], timeout: Duration, label: &str) -> Option<LinkStream> {
    super::connect_first(tcp, timeout)
        .inspect_err(|error| {
            // Which kind of failure, never the address: a VPN that takes the local network shows as timeouts.
            let v6 = tcp.iter().filter(|a| a.is_ipv6()).count();
            crate::log!("{label}: {} address(es), {v6} IPv6, none answered: {error}", tcp.len());
        })
        .ok()
        .map(Into::into)
}

#[cfg(feature = "quic")]
fn race(tcp: Vec<SocketAddr>, peer: PeerAddr, timeout: Duration, label: &str) -> Option<LinkStream> {
    let (results, arrived) = channel::<(bool, Option<LinkStream>)>();
    let quic_results = results.clone();
    let quic_label = label.to_owned();
    let within = QUIC_TIMEOUT.min(timeout);
    let spawned = std::thread::Builder::new().name("szfriends-dial-iroh".into()).spawn(move || {
        let stream = match szfriends_iroh::connect(&peer, within) {
            Ok(stream) => Some(LinkStream::Quic(stream)),
            Err(error) => {
                crate::log!("{quic_label}: iroh to {} address(es) did not connect: {error}", peer.direct.len());
                None
            }
        };
        let _ = quic_results.send((true, stream));
    });
    if spawned.is_err() {
        return tcp_only(&tcp, timeout, label);
    }
    let mut tcp_started = false;
    let mut pending = 1;
    let start_tcp = |pending: &mut i32| {
        let (results, label) = (results.clone(), label.to_owned());
        let tcp = tcp.clone();
        let started = std::thread::Builder::new()
            .name("szfriends-dial".into())
            .spawn(move || {
                let _ = results.send((false, tcp_only(&tcp, timeout, &label)));
            })
            .is_ok();
        if started {
            *pending += 1;
        }
    };
    match arrived.recv_timeout(TCP_AFTER) {
        Ok((_, Some(stream))) => return Some(stream),
        Ok((_, None)) => pending -= 1,
        Err(_) => {}
    }
    if !tcp.is_empty() {
        start_tcp(&mut pending);
        tcp_started = true;
    }
    while pending > 0 {
        match arrived.recv() {
            Ok((quic, Some(stream))) => {
                if !quic && tcp_started {
                    crate::log!("{label}: TCP connected before iroh");
                }
                return Some(stream);
            }
            Ok((_, None)) => pending -= 1,
            Err(_) => break,
        }
    }
    None
}
