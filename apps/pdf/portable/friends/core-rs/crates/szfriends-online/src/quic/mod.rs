//! QUIC paths online (ADR 0028 § 2, stage 2b), what the driver needs beside `szfriends-quic`'s [`OnlinePath`]: the
//! STUN and TURN messages ([`turn`]) and the thread that sends them on a path's own socket ([`worker`]).
//!
//! [`OnlinePath`]: szfriends_quic::online::OnlinePath

mod md5;
pub mod turn;
pub mod worker;

pub use szfriends_quic::online::PathEvent;
pub use worker::WorkerEvent;

/// What a QUIC path reports back to the online thread.
#[derive(Debug)]
pub enum QuicInput {
    Worker(WorkerEvent),
    Path(PathEvent),
}
