//! What QUIC's sockets ask about each datagram (`szfriends-quic`'s `netsim`): its kind (an online path's own, else
//! from its peer's address), then that kind's conditions in its direction.

use std::net::SocketAddr;
use std::sync::Arc;

use szfriends_quic::netsim::{PathKind, Shaper, Verdict};

use super::{count, datagram, kind_of_address, Dir, Kind};

struct Conditions;

impl Shaper for Conditions {
    fn active(&self) -> bool {
        super::active()
    }

    fn datagram(&self, peer: SocketAddr, path: Option<PathKind>, outgoing: bool, len: usize) -> Verdict {
        let dir = if outgoing { Dir::Up } else { Dir::Down };
        match datagram(kind_of(peer, path), dir, len) {
            super::Verdict::Pass => Verdict::Pass,
            super::Verdict::Drop => Verdict::Drop,
            super::Verdict::At(at) => Verdict::At(at),
        }
    }

    fn passed(&self, peer: SocketAddr, path: Option<PathKind>, outgoing: bool, bytes: usize) {
        count(kind_of(peer, path), if outgoing { Dir::Up } else { Dir::Down }, bytes);
    }
}

/// An online path's socket is its own kind (a loopback test's Internet and relay paths share one address); a LAN
/// socket's datagram takes its peer's.
fn kind_of(peer: SocketAddr, path: Option<PathKind>) -> Kind {
    match path {
        Some(PathKind::Internet) => Kind::Internet,
        Some(PathKind::Relay) => Kind::Relay,
        None => kind_of_address(peer),
    }
}

pub(super) fn install() {
    szfriends_quic::netsim::install(Arc::new(Conditions));
}
