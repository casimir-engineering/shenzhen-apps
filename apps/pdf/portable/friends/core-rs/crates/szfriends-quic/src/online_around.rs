//! Around this side's VPN (ADR 0027 rule 6; ADR 0011 § VPN and tunnels, Revised): while a VPN or TUN proxy holds the
//! route toward the Internet and the physical interface beneath it keeps a route of its own (the helper names it,
//! [`set_around_interface`]), a direct online path's socket is bound to that interface (`IP_BOUND_IF`, Apple
//! platforms only), so STUN, punches and QUIC leave there and the friend learns this network's own public address.
//! Once going around failed twice since the planner's inputs last changed ([`note_around`], [`around_failures`],
//! [`forget_around_failures`]), paths follow the default route through the VPN. The relay always does.
//!
//! The host addresses a direct path offers ([`host_addresses`]) follow the data channel's rule: around a VPN, the
//! bound interface's own; otherwise the default route's source address of each family, unless a tunnel or another
//! interface that never offers holds that route ([`set_route_holders`]; its address would describe a private network
//! to the friend).

use std::net::{IpAddr, SocketAddr};
use std::num::NonZeroU32;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};

/// The interface to go around on, by index; 0 for none.
static AROUND: AtomicU32 = AtomicU32::new(0);
/// Direct paths kept around that did not connect, since the last success or forgetting.
static FAILURES: AtomicU32 = AtomicU32::new(0);
/// Failures around after which paths go through the VPN (ADR 0027 rule 6).
const FAILURES_MAX: u32 = 2;

/// Whether each family (IPv4, IPv6) offers its default route's source address: an interface that may offer host
/// candidates holds that family's route toward the Internet, or nobody said otherwise.
static OFFERS: [AtomicBool; 2] = [AtomicBool::new(true), AtomicBool::new(true)];

/// Interfaces whose addresses are never offered (`SZFriendsOnlineInterfaceMayOfferHostCandidates`, and Linux's
/// tunnel names): loopback, peer-to-peer Wi-Fi, tunnels, virtual and overlay networks.
const REFUSED: &[&str] = &[
    "lo",
    "awdl",
    "llw",
    "utun",
    "ipsec",
    "ppp",
    "gif",
    "stf",
    "tun",
    "tap",
    "wg",
    "feth",
    "bridge",
    "vmenet",
    "anpi",
    "zt",
    "tailscale",
    "nordlynx",
    "proton",
    "singbox",
];

/// Whether an interface's addresses may be offered as host candidates.
pub fn interface_may_offer(name: &str) -> bool {
    !name.is_empty() && !REFUSED.iter().any(|prefix| name.starts_with(prefix))
}

/// The physical interface direct paths go around this side's VPN on, by index (`None`: no VPN to go around, or one
/// that leaves no such interface). Read again for each socket opened from now on.
pub fn set_around_interface(index: Option<u32>) {
    AROUND.store(index.unwrap_or(0), Ordering::SeqCst);
}

/// The interfaces holding each family's route toward the Internet (`None`: unknown, or no such route): a family
/// whose route a tunnel holds offers no host address unless the path goes around it.
pub fn set_route_holders(ipv4: Option<&str>, ipv6: Option<&str>) {
    for (offers, holder) in OFFERS.iter().zip([ipv4, ipv6]) {
        offers.store(holder.is_none_or(interface_may_offer), Ordering::SeqCst);
    }
}

/// Direct paths kept around the VPN that did not connect since going around last worked or was forgotten.
pub fn around_failures() -> u32 {
    FAILURES.load(Ordering::SeqCst)
}

/// The planner's inputs changed (another network, or its rule 6 says around again): around is tried afresh.
pub fn forget_around_failures() {
    FAILURES.store(0, Ordering::SeqCst);
}

/// A direct path kept around the VPN connected, or did not.
pub fn note_around(connected: bool) {
    if connected {
        FAILURES.store(0, Ordering::SeqCst);
    } else {
        FAILURES.fetch_add(1, Ordering::SeqCst);
    }
}

/// The interface a direct path's new socket is bound to now, if any.
pub(super) fn around_index() -> Option<NonZeroU32> {
    NonZeroU32::new(AROUND.load(Ordering::SeqCst)).filter(|_| around_failures() < FAILURES_MAX)
}

/// Binds `socket` to interface `index`; `false` where this platform cannot.
pub(super) fn bind(socket: &socket2::Socket, ipv6: bool, index: NonZeroU32) -> bool {
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        let bound = if ipv6 {
            socket.bind_device_by_index_v6(Some(index))
        } else {
            socket.bind_device_by_index_v4(Some(index))
        };
        bound.is_ok()
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios")))]
    {
        let _ = (socket, ipv6, index);
        false
    }
}

/// The host addresses a direct path may offer: for each family (IPv6 only on an IPv6 socket), the source address the
/// system picks toward the Internet, on interface `bound` when the path's socket is bound there (nothing is sent).
pub fn host_addresses(bound: Option<NonZeroU32>, ipv6: bool) -> Vec<IpAddr> {
    let probes: [(&str, &str); 2] = [("0.0.0.0:0", "192.0.2.1:9"), ("[::]:0", "[2001:db8::1]:9")];
    probes
        .iter()
        .take(if ipv6 { 2 } else { 1 })
        .filter_map(|(from, to)| {
            use socket2::{Domain, Protocol, Socket, Type};
            let (from, to): (SocketAddr, SocketAddr) = (from.parse().ok()?, to.parse().ok()?);
            let socket = Socket::new(Domain::for_address(from), Type::DGRAM, Some(Protocol::UDP)).ok()?;
            if let Some(index) = bound {
                if !bind(&socket, from.is_ipv6(), index) {
                    return None;
                }
            }
            socket.bind(&from.into()).ok()?;
            socket.connect(&to.into()).ok()?;
            let ip = super::canonical(socket.local_addr().ok()?.as_socket()?).ip();
            let offers = bound.is_some() || OFFERS[usize::from(ip.is_ipv6())].load(Ordering::SeqCst);
            (!ip.is_unspecified() && offers).then_some(ip)
        })
        .collect()
}
