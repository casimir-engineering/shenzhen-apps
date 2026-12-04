//! How a connection is tuned: for throughput on a LAN and on long paths (receive windows of a few MB, BBR), one
//! bidirectional stream per connection, keep-alives while it lives and a 30 s idle timeout (ADR 0028 § 2, Risks).

use std::sync::Arc;
use std::time::Duration;

use quinn::congestion::BbrConfig;
use quinn::{IdleTimeout, TransportConfig, VarInt};

/// One stream's receive window, which bounds what a sender keeps in flight. quinn gives up on a stream whose received
/// data holds more than 1,024 gaps ("too many gaps in stream buffer"): a lossy path or a drop-tail queue that drops
/// every other packet during BBR's start-up, with a 12 MB window, ended the connection within a second on a 100 ms
/// path. 2 MiB is at most about 1,750 packets in flight, so fewer than 1,024 gaps; it still carries 2 GB/s at 1 ms,
/// 200 MB/s on a 10 ms Wi-Fi path and 14 MB/s over 150 ms.
const STREAM_WINDOW: u32 = 2 * 1024 * 1024;
/// The connection's, a little more than its one stream's.
const CONNECTION_WINDOW: u32 = 3 * 1024 * 1024;
/// What this side keeps unacknowledged in flight at most.
const SEND_WINDOW: u64 = 4 * 1024 * 1024;
/// BBR's first window: 32 datagrams of 1,200 bytes. quinn's default (200 of them) bursts 240 kB into a phone's Wi-Fi
/// before the first round trip; RFC 9002's 10 would take a few more round trips to fill a long path.
const INITIAL_WINDOW: u64 = 32 * 1200;
pub const KEEP_ALIVE: Duration = Duration::from_secs(5);
pub const IDLE_TIMEOUT: Duration = Duration::from_secs(30);
/// The UDP socket's kernel buffers: room for a burst at LAN rates between two passes of the runtime's thread.
pub const SOCKET_BUFFER: usize = 4 * 1024 * 1024;

/// `incoming_bidi`: how many streams the peer may open (a server takes the session's one; a client none).
pub(crate) fn transport(incoming_bidi: u32) -> Arc<TransportConfig> {
    let mut config = TransportConfig::default();
    let mut bbr = BbrConfig::default();
    bbr.initial_window(INITIAL_WINDOW);
    config
        .congestion_controller_factory(Arc::new(bbr))
        .max_concurrent_bidi_streams(VarInt::from_u32(incoming_bidi))
        .max_concurrent_uni_streams(VarInt::from_u32(0))
        .stream_receive_window(VarInt::from_u32(STREAM_WINDOW))
        .receive_window(VarInt::from_u32(CONNECTION_WINDOW))
        .send_window(SEND_WINDOW)
        .keep_alive_interval(Some(KEEP_ALIVE))
        .max_idle_timeout(Some(IdleTimeout::try_from(IDLE_TIMEOUT).expect("30 s fits")))
        .datagram_receive_buffer_size(None);
    Arc::new(config)
}
