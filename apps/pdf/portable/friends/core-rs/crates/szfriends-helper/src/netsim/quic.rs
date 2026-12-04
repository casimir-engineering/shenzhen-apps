//! What QUIC's sockets ask about each datagram (`szfriends-quic`'s `netsim`): its kind from its peer's address, then
//! that kind's conditions in its direction.

use std::net::SocketAddr;
use std::sync::Arc;

use szfriends_quic::netsim::{Shaper, Verdict};

use super::{count, datagram, kind_of_address, Dir};

struct Conditions;

impl Shaper for Conditions {
    fn active(&self) -> bool {
        super::active()
    }

    fn datagram(&self, peer: SocketAddr, outgoing: bool, len: usize) -> Verdict {
        let dir = if outgoing { Dir::Up } else { Dir::Down };
        match datagram(kind_of_address(peer), dir, len) {
            super::Verdict::Pass => Verdict::Pass,
            super::Verdict::Drop => Verdict::Drop,
            super::Verdict::At(at) => Verdict::At(at),
        }
    }

    fn passed(&self, peer: SocketAddr, outgoing: bool, bytes: usize) {
        count(kind_of_address(peer), if outgoing { Dir::Up } else { Dir::Down }, bytes);
    }
}

pub(super) fn install() {
    szfriends_quic::netsim::install(Arc::new(Conditions));
}
