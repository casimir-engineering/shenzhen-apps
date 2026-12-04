//! The sockets of online paths (`online.rs`): QUIC to quinn, STUN, TURN and punches to the path's owner, ChannelData
//! unwrapped from the TURN server and wrapped toward a peer bound to a channel.

use std::collections::{HashMap, VecDeque};
use std::io::{self, IoSliceMut};
use std::net::{IpAddr, SocketAddr, SocketAddrV6};
use std::num::NonZeroU32;
use std::pin::Pin;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::task::{Context, Poll};

use quinn::udp::{EcnCodepoint, RecvMeta, Transmit};
use quinn::{AsyncUdpSocket, Runtime, UdpPoller};

use super::Control;
use crate::{config, PathKind, Shared};

/// The interface online paths bind to (ADR 0027 rule 6, "around" a VPN that allows it: the physical interface), by
/// index; 0 for none (the system's routes). Apple platforms only, where `IP_BOUND_IF` does it without privileges.
static BOUND_INTERFACE: AtomicU32 = AtomicU32::new(0);

/// Binds the sockets of online paths opened from now on to this interface (`None`: follow the system's routes).
pub fn set_bound_interface(index: Option<u32>) {
    BOUND_INTERFACE.store(index.unwrap_or(0), Ordering::SeqCst);
}

fn bind_interface(socket: &socket2::Socket, ipv6: bool) {
    let Some(index) = NonZeroU32::new(BOUND_INTERFACE.load(Ordering::SeqCst)) else { return };
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        let _ = if ipv6 {
            socket.bind_device_by_index_v6(Some(index))
        } else {
            socket.bind_device_by_index_v4(Some(index))
        };
    }
    let _ = (socket, ipv6, index);
}

/// IPv4-mapped IPv6 as IPv4, so one peer has one spelling.
pub fn canonical(address: SocketAddr) -> SocketAddr {
    match address {
        SocketAddr::V6(v6) => match v6.ip().to_ipv4_mapped() {
            Some(v4) => SocketAddr::new(IpAddr::V4(v4), v6.port()),
            None => address,
        },
        v4 => v4,
    }
}

/// The TURN server this path's relay goes through, and its channels by peer and by number.
#[derive(Debug, Default)]
pub(super) struct Relay {
    pub(super) server: Option<SocketAddr>,
    pub(super) channels: HashMap<SocketAddr, u16>,
    pub(super) peers: HashMap<u16, SocketAddr>,
}

/// What every socket of one path shares (a rebind keeps it).
pub(super) struct Mux {
    pub(super) control: Control,
    pub(super) relay: RwLock<Relay>,
}

/// A datagram for quinn, unwrapped or split off a batch.
struct Held {
    addr: SocketAddr,
    bytes: Vec<u8>,
    ecn: Option<EcnCodepoint>,
    dst_ip: Option<IpAddr>,
}

/// One socket of a path: QUIC to quinn, the rest to the path's owner, ChannelData both ways.
pub(super) struct PathSocket {
    inner: Arc<dyn AsyncUdpSocket>,
    mux: Arc<Mux>,
    ipv6: bool,
    relay: bool,
    pending: Mutex<VecDeque<Held>>,
}

impl std::fmt::Debug for PathSocket {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PathSocket").field("relay", &self.relay).finish()
    }
}

impl PathSocket {
    /// `address` as this socket's family writes it (IPv4 as mapped on a dual-stack socket).
    fn family(&self, address: SocketAddr) -> SocketAddr {
        match address {
            SocketAddr::V4(v4) if self.ipv6 => {
                SocketAddr::V6(SocketAddrV6::new(v4.ip().to_ipv6_mapped(), v4.port(), 0, 0))
            }
            other => other,
        }
    }

    pub(super) fn send_raw(&self, to: SocketAddr, bytes: &[u8]) -> io::Result<()> {
        let transmit =
            Transmit { destination: self.family(to), ecn: None, contents: bytes, segment_size: None, src_ip: None };
        self.inner.try_send(&transmit)
    }

    /// One received datagram: to quinn (through `pending`), to the owner, or nowhere.
    fn route(&self, relay: &Relay, from: SocketAddr, datagram: &[u8], meta: &RecvMeta, pending: &mut VecDeque<Held>) {
        let Some(&first) = datagram.first() else { return };
        let source = canonical(from);
        if Some(source) == relay.server {
            if first & 0xc0 == 0 {
                (self.mux.control)(source, datagram);
            } else if first & 0xc0 == 0x40 && datagram.len() >= 4 {
                let channel = u16::from_be_bytes([datagram[0], datagram[1]]);
                let length = usize::from(u16::from_be_bytes([datagram[2], datagram[3]]));
                if let (Some(peer), true) = (relay.peers.get(&channel), 4 + length <= datagram.len()) {
                    let bytes = datagram[4..4 + length].to_vec();
                    pending.push_back(Held { addr: self.family(*peer), bytes, ecn: meta.ecn, dst_ip: meta.dst_ip });
                }
            }
            return;
        }
        if first & 0xc0 == 0 {
            (self.mux.control)(source, datagram);
            return;
        }
        pending.push_back(Held { addr: from, bytes: datagram.to_vec(), ecn: meta.ecn, dst_ip: meta.dst_ip });
    }
}

fn segments<'a>(buf: &'a [u8], meta: &RecvMeta) -> impl Iterator<Item = &'a [u8]> {
    buf[..meta.len.min(buf.len())].chunks(meta.stride.max(1))
}

/// The held datagrams into quinn's buffers, one each.
fn deliver(pending: &mut VecDeque<Held>, bufs: &mut [IoSliceMut<'_>], meta: &mut [RecvMeta]) -> usize {
    let mut count = 0;
    while count < bufs.len().min(meta.len()) {
        let Some(held) = pending.pop_front() else { break };
        let len = held.bytes.len().min(bufs[count].len());
        bufs[count][..len].copy_from_slice(&held.bytes[..len]);
        meta[count] = RecvMeta { addr: held.addr, len, stride: len, ecn: held.ecn, dst_ip: held.dst_ip };
        count += 1;
    }
    count
}

impl AsyncUdpSocket for PathSocket {
    fn create_io_poller(self: Arc<Self>) -> Pin<Box<dyn UdpPoller>> {
        self.inner.clone().create_io_poller()
    }

    fn try_send(&self, transmit: &Transmit) -> io::Result<()> {
        let bound = {
            let relay = self.mux.relay.read().unwrap_or_else(|e| e.into_inner());
            relay.server.zip(relay.channels.get(&canonical(transmit.destination)).copied())
        };
        let Some((server, channel)) = bound else { return self.inner.try_send(transmit) };
        let size = transmit.segment_size.unwrap_or(transmit.contents.len()).max(1);
        for datagram in transmit.contents.chunks(size) {
            let mut wrapped = Vec::with_capacity(4 + datagram.len());
            wrapped.extend_from_slice(&channel.to_be_bytes());
            wrapped.extend_from_slice(&(datagram.len() as u16).to_be_bytes());
            wrapped.extend_from_slice(datagram);
            let out = Transmit {
                destination: self.family(server),
                ecn: transmit.ecn,
                contents: &wrapped,
                segment_size: None,
                src_ip: transmit.src_ip,
            };
            self.inner.try_send(&out)?;
        }
        Ok(())
    }

    fn poll_recv(
        &self,
        cx: &mut Context,
        bufs: &mut [IoSliceMut<'_>],
        meta: &mut [RecvMeta],
    ) -> Poll<io::Result<usize>> {
        loop {
            {
                let mut pending = self.pending.lock().unwrap_or_else(|e| e.into_inner());
                if !pending.is_empty() {
                    return Poll::Ready(Ok(deliver(&mut pending, bufs, meta)));
                }
            }
            let count = match self.inner.poll_recv(cx, bufs, meta) {
                Poll::Ready(Ok(count)) => count,
                other => return other,
            };
            let relay = self.mux.relay.read().unwrap_or_else(|e| e.into_inner());
            // Plain QUIC from a peer, as nearly every datagram is: straight through.
            let plain = (0..count).all(|i| {
                Some(canonical(meta[i].addr)) != relay.server
                    && segments(&bufs[i], &meta[i]).all(|d| d.first().is_some_and(|b| b & 0xc0 != 0))
            });
            if plain {
                return Poll::Ready(Ok(count));
            }
            let mut pending = self.pending.lock().unwrap_or_else(|e| e.into_inner());
            for i in 0..count {
                for datagram in segments(&bufs[i], &meta[i]) {
                    self.route(&relay, meta[i].addr, datagram, &meta[i], &mut pending);
                }
            }
        }
    }

    fn local_addr(&self) -> io::Result<SocketAddr> {
        self.inner.local_addr()
    }

    fn max_transmit_segments(&self) -> usize {
        if self.relay {
            1
        } else {
            self.inner.max_transmit_segments()
        }
    }

    fn max_receive_segments(&self) -> usize {
        self.inner.max_receive_segments()
    }

    fn may_fragment(&self) -> bool {
        self.inner.may_fragment()
    }
}

pub(super) fn path_socket(
    shared: &Shared,
    bind: SocketAddr,
    kind: PathKind,
    mux: Arc<Mux>,
) -> io::Result<Arc<PathSocket>> {
    use socket2::{Domain, Protocol, Socket, Type};
    let socket = Socket::new(Domain::for_address(bind), Type::DGRAM, Some(Protocol::UDP))?;
    let ipv6 = bind.is_ipv6();
    if ipv6 && bind.ip().is_unspecified() {
        let _ = socket.set_only_v6(false);
    }
    let _ = socket.set_recv_buffer_size(config::SOCKET_BUFFER);
    let _ = socket.set_send_buffer_size(config::SOCKET_BUFFER);
    if !bind.ip().is_loopback() {
        bind_interface(&socket, ipv6);
    }
    socket.bind(&bind.into())?;
    let _context = shared.handle.enter();
    let inner = quinn::TokioRuntime.wrap_udp_socket(socket.into())?;
    #[cfg(feature = "netsim")]
    let inner = crate::netsim::wrap(inner, Some(kind));
    Ok(Arc::new(PathSocket { inner, mux, ipv6, relay: kind == PathKind::Relay, pending: Mutex::default() }))
}
