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
/// Direct online paths' (stage 2b, measured with netsim): over 300 ms at 100 Mbit/s 2 MiB carried 38 Mbit/s and 4 MiB
/// 74 (30 instead of 24 with 1% loss); 6 and 8 MiB carried no more, and no window up to 12 MiB met "too many gaps"
/// behind netsim's drop-tail queue. 4 MiB is about 2,890 datagrams of 1,452 bytes: BBR's start-up into a full
/// drop-tail queue at 2.89 times its rate keeps about one in 2.89, about 1,000 gaps, under quinn's 1,024. The relay
/// (1,200-byte datagrams, 5 Mbit/s at most) and LAN keep 2 MiB.
const ONLINE_WINDOWS: (u32, u32, u64) = (4 * 1024 * 1024, 6 * 1024 * 1024, 8 * 1024 * 1024);
/// BBR's first window: 32 datagrams of 1,200 bytes. quinn's default (200 of them) bursts 240 kB into a phone's Wi-Fi
/// before the first round trip; RFC 9002's 10 would take a few more round trips to fill a long path.
const INITIAL_WINDOW: u64 = 32 * 1200;
pub const KEEP_ALIVE: Duration = Duration::from_secs(5);
pub const IDLE_TIMEOUT: Duration = Duration::from_secs(30);
/// The UDP socket's kernel buffers: room for a burst at LAN rates between two passes of the runtime's thread.
pub const SOCKET_BUFFER: usize = 4 * 1024 * 1024;

/// Online, a client's first round trip estimate: its Initials go again after about three of these, so a punch that
/// opened a NAT a moment after the first Initial is followed within a second (quinn's default is 333 ms).
const ONLINE_INITIAL_RTT: Duration = Duration::from_millis(100);

/// The windows: stream, connection, send. Test builds (`netsim`) take `SZFRIENDS_TEST_QUIC_WINDOWS="<stream KiB>,
/// <connection KiB>,<send KiB>"` from the environment, to measure others on shaped paths.
fn windows(online: bool) -> (u32, u32, u64) {
    #[cfg(feature = "netsim")]
    if let Ok(spec) = std::env::var("SZFRIENDS_TEST_QUIC_WINDOWS") {
        let kib: Vec<u64> = spec.split(',').filter_map(|p| p.trim().parse().ok()).collect();
        if let [stream, connection, send] = kib[..] {
            return ((stream * 1024) as u32, (connection * 1024) as u32, send * 1024);
        }
    }
    if online {
        return ONLINE_WINDOWS;
    }
    (STREAM_WINDOW, CONNECTION_WINDOW, SEND_WINDOW)
}

/// `incoming_bidi`: how many streams the peer may open (a server takes the session's one; a client none).
pub(crate) fn transport(incoming_bidi: u32) -> Arc<TransportConfig> {
    Arc::new(base(incoming_bidi, false))
}

fn base(incoming_bidi: u32, online: bool) -> TransportConfig {
    let mut config = TransportConfig::default();
    let mut bbr = BbrConfig::default();
    bbr.initial_window(INITIAL_WINDOW);
    let (stream, connection, send) = windows(online);
    config
        .congestion_controller_factory(Arc::new(bbr))
        .max_concurrent_bidi_streams(VarInt::from_u32(incoming_bidi))
        .max_concurrent_uni_streams(VarInt::from_u32(0))
        .stream_receive_window(VarInt::from_u32(stream))
        .receive_window(VarInt::from_u32(connection))
        .send_window(send)
        .keep_alive_interval(Some(KEEP_ALIVE))
        .max_idle_timeout(Some(IdleTimeout::try_from(IDLE_TIMEOUT).expect("30 s fits")))
        .datagram_receive_buffer_size(None);
    config
}

/// An online path's: as a LAN's, with a shorter first round trip estimate; over the relay without path MTU
/// discovery (each datagram carries TURN's 4-byte ChannelData header beside it, so it stays at QUIC's 1,200 bytes).
pub(crate) fn transport_online(incoming_bidi: u32, relay: bool) -> Arc<TransportConfig> {
    let mut config = base(incoming_bidi, !relay);
    config.initial_rtt(ONLINE_INITIAL_RTT);
    if relay {
        config.mtu_discovery_config(None);
    }
    Arc::new(config)
}
