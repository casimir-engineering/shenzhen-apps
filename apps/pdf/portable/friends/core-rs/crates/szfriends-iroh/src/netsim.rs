//! Test builds only (feature `netsim`, behind the helper's network-conditions tool, `szfriends-helper/src/netsim`):
//! once the helper installs a [`Shaper`], the endpoint's direct paths go over a UDP socket of ours instead of iroh's
//! own (an iroh custom transport; iroh has no hook on its IP sockets), and the shaper judges each datagram, sent or
//! received: let it through, drop it (loss, a blocked route, a full queue), or hold it until an instant (rate, delay,
//! jitter). So QUIC's congestion control, loss recovery and idle timeout meet real loss and delay on real datagrams.
//!
//! The custom transport's addresses wrap socket addresses ([`custom_address`], [`address_of`]). Its one socket takes
//! both families where the system has IPv6 (as iroh's own sockets do), so two devices on one network still meet over
//! their public IPv6 addresses while their LAN is blocked. What a test build loses with it: iroh's own hole punching,
//! which works on its IP transport only; direct Internet paths then open because both sides dial each other (the
//! online driver does so anyway when no relay is configured). The relay is iroh's own transport and is not shaped.

use std::cmp::Reverse;
use std::collections::BinaryHeap;
use std::fmt;
use std::future::Future;
use std::io::{self, IoSliceMut};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicU16, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, Weak};
use std::task::{Context, Poll};
use std::time::{Duration, Instant};

use iroh::endpoint::transports::{CustomEndpoint, CustomSender, CustomTransport, RecvInfo, Transmit};
use iroh_base::CustomAddr;
use n0_watcher::Watchable;

/// What an online path carries (unused by iroh paths, kept so the helper's shaper reads the same).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PathKind {
    Internet,
    Relay,
}

/// What happens to one datagram.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Verdict {
    Pass,
    Drop,
    /// Held until then (a rate's queue, a delay).
    At(Instant),
}

/// The helper's conditions, asked about every datagram.
pub trait Shaper: Send + Sync + 'static {
    /// Whether anything is shaped now; when not, datagrams pass untouched.
    fn active(&self) -> bool;
    /// One datagram of `len` bytes to `peer` (`outgoing`) or from it; its kind follows the peer's address.
    fn datagram(&self, peer: SocketAddr, path: Option<PathKind>, outgoing: bool, len: usize) -> Verdict;
    /// `bytes` went to or came from `peer` untouched while nothing was shaped (the tool's byte counts).
    fn passed(&self, peer: SocketAddr, path: Option<PathKind>, outgoing: bool, bytes: usize);
}

static SHAPER: OnceLock<Arc<dyn Shaper>> = OnceLock::new();
/// The port the custom transport took.
static PORT: AtomicU16 = AtomicU16::new(0);
/// The custom transport's addresses now. iroh's `Endpoint::addr()` lists IP and relay addresses only, never a custom
/// transport's, so [`crate::direct_addresses`] reads them here.
static ADDRESSES: Mutex<Vec<SocketAddr>> = Mutex::new(Vec::new());

/// Installs the shaper every datagram is judged by from now on (once per process, before the endpoint starts).
pub fn install(shaper: Arc<dyn Shaper>) {
    let _ = SHAPER.set(shaper);
}

/// Whether the endpoint's direct paths go through the shaper: a shaper is installed.
pub(crate) fn enabled() -> bool {
    SHAPER.get().is_some()
}

pub(crate) fn port() -> Option<u16> {
    Some(PORT.load(Ordering::SeqCst)).filter(|p| *p != 0)
}

/// Where the custom transport can be reached now (the interfaces' addresses at its port).
pub(crate) fn addresses() -> Vec<SocketAddr> {
    ADDRESSES.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

fn set_addresses(addrs: &Watchable<Vec<CustomAddr>>, found: Vec<CustomAddr>) {
    *ADDRESSES.lock().unwrap_or_else(|e| e.into_inner()) = found.iter().filter_map(address_of).collect();
    let _ = addrs.set(found);
}

fn shaper() -> Option<&'static Arc<dyn Shaper>> {
    SHAPER.get().filter(|s| s.active())
}

fn passed(peer: SocketAddr, outgoing: bool, bytes: usize) {
    if let Some(shaper) = SHAPER.get() {
        shaper.passed(peer, None, outgoing, bytes);
    }
}

/// The custom transport's kind of address: "szfn".
const ID: u64 = 0x737a_666e;

/// A socket address as the custom transport's address.
pub(crate) fn custom_address(address: SocketAddr) -> CustomAddr {
    let mut data = Vec::with_capacity(19);
    match address.ip() {
        IpAddr::V4(ip) => {
            data.push(4);
            data.extend_from_slice(&ip.octets());
        }
        IpAddr::V6(ip) => {
            data.push(6);
            data.extend_from_slice(&ip.octets());
        }
    }
    data.extend_from_slice(&address.port().to_be_bytes());
    CustomAddr::from_parts(ID, &data)
}

/// The socket address a custom transport's address wraps.
pub fn address_of(custom: &CustomAddr) -> Option<SocketAddr> {
    if custom.id() != ID {
        return None;
    }
    let data = custom.data();
    let (ip, port) = match data.first()? {
        4 if data.len() == 7 => (IpAddr::V4(Ipv4Addr::from(<[u8; 4]>::try_from(&data[1..5]).ok()?)), &data[5..7]),
        6 if data.len() == 19 => (IpAddr::V6(Ipv6Addr::from(<[u8; 16]>::try_from(&data[1..17]).ok()?)), &data[17..19]),
        _ => return None,
    };
    Some(SocketAddr::new(ip, u16::from_be_bytes([port[0], port[1]])))
}

/// How often the sending line looks again while datagrams wait (tokio's timers count milliseconds).
const LINE_TICK: Duration = Duration::from_millis(1);
/// How long an idle line waits for a datagram before checking its socket still exists.
const LINE_IDLE: Duration = Duration::from_secs(1);
/// How often the interfaces' addresses are read again.
const ADDRESSES_EVERY: Duration = Duration::from_secs(5);

/// One held datagram, in the order it is due (then the order it came).
struct Held {
    at: Instant,
    seq: u64,
    peer: SocketAddr,
    bytes: Vec<u8>,
}

impl PartialEq for Held {
    fn eq(&self, other: &Self) -> bool {
        (self.at, self.seq) == (other.at, other.seq)
    }
}
impl Eq for Held {}
impl PartialOrd for Held {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}
impl Ord for Held {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        (self.at, self.seq).cmp(&(other.at, other.seq))
    }
}

/// Datagrams waiting to be sent, and the wake-up for the task that sends them.
#[derive(Default)]
struct Line {
    queue: Mutex<BinaryHeap<Reverse<Held>>>,
    wake: tokio::sync::Notify,
}

/// Received datagrams waiting to be handed to iroh, and the timer that wakes it for the next one.
#[derive(Default)]
struct Arrivals {
    queue: BinaryHeap<Reverse<Held>>,
    timer: Option<Pin<Box<tokio::time::Sleep>>>,
}

/// The factory iroh binds the transport through.
#[derive(Debug)]
struct Transport {
    loopback: bool,
    port: u16,
}

/// The endpoint's custom transport: `loopback`, 127.0.0.1 only; `port`, where it is free.
pub(crate) fn transport(loopback: bool, port: u16) -> io::Result<Arc<dyn CustomTransport>> {
    Ok(Arc::new(Transport { loopback, port }))
}

impl CustomTransport for Transport {
    fn bind(&self) -> io::Result<Box<dyn CustomEndpoint>> {
        let socket = if self.loopback {
            let ip = Ipv4Addr::LOCALHOST;
            std::net::UdpSocket::bind((ip, self.port)).or_else(|_| std::net::UdpSocket::bind((ip, 0)))?
        } else {
            // Both families on one socket (the system's default dual stack), else IPv4 alone.
            let any =
                |ip: IpAddr| std::net::UdpSocket::bind((ip, self.port)).or_else(|_| std::net::UdpSocket::bind((ip, 0)));
            any(Ipv6Addr::UNSPECIFIED.into()).or_else(|_| any(Ipv4Addr::UNSPECIFIED.into()))?
        };
        socket.set_nonblocking(true)?;
        let dual = socket.local_addr()?.is_ipv6();
        let socket = Arc::new(tokio::net::UdpSocket::from_std(socket)?);
        let port = socket.local_addr()?.port();
        PORT.store(port, Ordering::SeqCst);
        let addrs = Watchable::new(Vec::new());
        if self.loopback {
            set_addresses(&addrs, vec![custom_address(SocketAddr::from((Ipv4Addr::LOCALHOST, port)))]);
        } else {
            tokio::spawn(read_addresses(addrs.clone(), Arc::downgrade(&socket), port, dual));
        }
        let shared = Arc::new(Shared {
            socket,
            dual,
            line: Arc::default(),
            line_started: AtomicBool::new(false),
            seq: AtomicU64::new(0),
        });
        Ok(Box::new(Endpoint { shared, addrs, arrivals: Mutex::default(), scratch: vec![0; 65_536] }))
    }
}

/// Keeps the transport's addresses to the interfaces' (every regular address at the socket's port).
async fn read_addresses(addrs: Watchable<Vec<CustomAddr>>, socket: Weak<tokio::net::UdpSocket>, port: u16, dual: bool) {
    while socket.strong_count() > 0 {
        let state = netwatch::interfaces::State::new().await;
        let mut found: Vec<CustomAddr> = state
            .local_addresses
            .regular
            .iter()
            .filter(|ip| match ip {
                IpAddr::V4(_) => true,
                // Link-local needs a scope a socket address here does not carry.
                IpAddr::V6(v6) => dual && !v6.is_unicast_link_local(),
            })
            .map(|ip| custom_address(SocketAddr::new(*ip, port)))
            .collect();
        found.sort_by_key(CustomAddr::to_vec);
        if addrs.get() != found {
            set_addresses(&addrs, found);
        }
        tokio::time::sleep(ADDRESSES_EVERY).await;
    }
}

struct Shared {
    socket: Arc<tokio::net::UdpSocket>,
    /// The socket takes both families: an IPv4 peer is written to as its IPv4-mapped IPv6 address.
    dual: bool,
    line: Arc<Line>,
    line_started: AtomicBool,
    seq: AtomicU64,
}

impl Shared {
    /// Where a datagram to `peer` goes on this socket.
    fn wire(&self, peer: SocketAddr) -> SocketAddr {
        match peer {
            SocketAddr::V4(v4) if self.dual => SocketAddr::new(v4.ip().to_ipv6_mapped().into(), v4.port()),
            other => other,
        }
    }

    fn next_seq(&self) -> u64 {
        self.seq.fetch_add(1, Ordering::Relaxed)
    }

    /// Queues one datagram for its time; the line's task sends it.
    fn send_later(&self, at: Instant, peer: SocketAddr, bytes: &[u8]) {
        let held = Held { at, seq: self.next_seq(), peer: self.wire(peer), bytes: bytes.to_vec() };
        self.line.queue.lock().unwrap_or_else(|e| e.into_inner()).push(Reverse(held));
        self.line.wake.notify_one();
        if !self.line_started.swap(true, Ordering::SeqCst) {
            tokio::spawn(run_line(Arc::downgrade(&self.line), Arc::downgrade(&self.socket)));
        }
    }
}

/// Sends each queued datagram when it is due; ends once its socket is gone.
async fn run_line(line: Weak<Line>, socket: Weak<tokio::net::UdpSocket>) {
    loop {
        let Some(line) = line.upgrade() else { return };
        let wait = {
            let mut queue = line.queue.lock().unwrap_or_else(|e| e.into_inner());
            let now = Instant::now();
            while queue.peek().is_some_and(|Reverse(held)| held.at <= now) {
                let Some(Reverse(held)) = queue.pop() else { break };
                let Some(socket) = socket.upgrade() else { return };
                // A full socket buffer drops the datagram, as a full queue would.
                let _ = socket.try_send_to(&held.bytes, held.peer);
            }
            match queue.peek() {
                Some(Reverse(held)) => held.at.saturating_duration_since(now).clamp(LINE_TICK, LINE_IDLE),
                None => LINE_IDLE,
            }
        };
        let _ = tokio::time::timeout(wait, line.wake.notified()).await;
    }
}

struct Endpoint {
    shared: Arc<Shared>,
    addrs: Watchable<Vec<CustomAddr>>,
    arrivals: Mutex<Arrivals>,
    scratch: Vec<u8>,
}

impl fmt::Debug for Endpoint {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("NetsimEndpoint")
    }
}

#[derive(Debug)]
struct Sender {
    shared: Arc<Shared>,
}

impl fmt::Debug for Shared {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("NetsimSocket")
    }
}

impl CustomSender for Sender {
    fn is_valid_send_addr(&self, addr: &CustomAddr) -> bool {
        address_of(addr).is_some()
    }

    fn poll_send(
        &self,
        cx: &mut Context,
        dst: &CustomAddr,
        _src: Option<&CustomAddr>,
        transmit: &Transmit<'_>,
    ) -> Poll<io::Result<()>> {
        let Some(peer) = address_of(dst) else {
            return Poll::Ready(Err(io::Error::new(io::ErrorKind::InvalidInput, "not a netsim address")));
        };
        let size = transmit.segment_size.unwrap_or(transmit.contents.len()).max(1);
        let shaper = shaper();
        for (index, datagram) in transmit.contents.chunks(size).enumerate() {
            let verdict = shaper.map_or(Verdict::Pass, |s| s.datagram(peer, None, true, datagram.len()));
            match verdict {
                Verdict::Drop => {}
                Verdict::At(at) => self.shared.send_later(at, peer, datagram),
                Verdict::Pass => match self.shared.socket.poll_send_to(cx, datagram, self.shared.wire(peer)) {
                    Poll::Ready(_) => {
                        if shaper.is_none() {
                            passed(peer, true, datagram.len());
                        }
                    }
                    // Nothing went yet: iroh tries again when woken. Later datagrams of a batch are lost, as a full
                    // queue would lose them.
                    Poll::Pending if index == 0 => return Poll::Pending,
                    Poll::Pending => break,
                },
            }
        }
        Poll::Ready(Ok(()))
    }
}

impl CustomEndpoint for Endpoint {
    fn watch_local_addrs(&self) -> n0_watcher::Direct<Vec<CustomAddr>> {
        self.addrs.watch()
    }

    fn create_sender(&self) -> Arc<dyn CustomSender> {
        Arc::new(Sender { shared: self.shared.clone() })
    }

    fn poll_recv(
        &mut self,
        cx: &mut Context,
        bufs: &mut [IoSliceMut<'_>],
        metas: &mut [noq_udp::RecvMeta],
        recv_infos: &mut [RecvInfo],
    ) -> Poll<io::Result<usize>> {
        let mut arrivals = self.arrivals.lock().unwrap_or_else(|e| e.into_inner());
        let shaper = shaper();
        // Everything the socket holds now, judged into the arrivals queue (a bounded number at a time).
        let mut drained = false;
        for _ in 0..64 {
            let mut read = tokio::io::ReadBuf::new(&mut self.scratch);
            let peer = match self.shared.socket.poll_recv_from(cx, &mut read) {
                // An IPv4 peer on the dual-stack socket arrives IPv4-mapped: it is the IPv4 address iroh knows.
                Poll::Ready(Ok(peer)) => SocketAddr::new(peer.ip().to_canonical(), peer.port()),
                Poll::Ready(Err(error)) if arrivals.queue.is_empty() => return Poll::Ready(Err(error)),
                Poll::Ready(Err(_)) => break,
                Poll::Pending => {
                    drained = true;
                    break;
                }
            };
            let datagram = read.filled();
            let now = Instant::now();
            let at = match shaper.map(|s| s.datagram(peer, None, false, datagram.len())) {
                Some(Verdict::Drop) => continue,
                Some(Verdict::At(at)) => at,
                Some(Verdict::Pass) => now,
                None => {
                    passed(peer, false, datagram.len());
                    now
                }
            };
            let seq = self.shared.next_seq();
            arrivals.queue.push(Reverse(Held { at, seq, peer, bytes: datagram.to_vec() }));
        }
        deliver(&mut arrivals, cx, bufs, metas, recv_infos, drained)
    }
}

/// Hands iroh the held datagrams that are due, one per buffer; otherwise sets the timer for the next one.
/// `drained`: the socket said it has nothing more (so its waker is registered); else iroh is asked to poll again.
fn deliver(
    arrivals: &mut Arrivals,
    cx: &mut Context,
    bufs: &mut [IoSliceMut<'_>],
    metas: &mut [noq_udp::RecvMeta],
    recv_infos: &mut [RecvInfo],
    drained: bool,
) -> Poll<io::Result<usize>> {
    let now = Instant::now();
    let mut count = 0;
    while count < bufs.len().min(metas.len()).min(recv_infos.len()) {
        if arrivals.queue.peek().is_none_or(|Reverse(held)| held.at > now) {
            break;
        }
        let Some(Reverse(held)) = arrivals.queue.pop() else { break };
        let len = held.bytes.len().min(bufs[count].len());
        bufs[count][..len].copy_from_slice(&held.bytes[..len]);
        let mut meta = noq_udp::RecvMeta::default();
        (meta.addr, meta.len, meta.stride) = (held.peer, len, len);
        metas[count] = meta;
        recv_infos[count] = RecvInfo::new(custom_address(held.peer), None);
        count += 1;
    }
    if count > 0 {
        return Poll::Ready(Ok(count));
    }
    if !drained {
        cx.waker().wake_by_ref();
        return Poll::Pending;
    }
    if let Some(at) = arrivals.queue.peek().map(|Reverse(held)| held.at) {
        let deadline = tokio::time::Instant::from_std(at);
        let timer = arrivals.timer.get_or_insert_with(|| Box::pin(tokio::time::sleep_until(deadline)));
        timer.as_mut().reset(deadline);
        if timer.as_mut().poll(cx).is_ready() {
            cx.waker().wake_by_ref();
        }
    }
    Poll::Pending
}
