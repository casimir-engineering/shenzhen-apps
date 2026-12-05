//! Which congestion controller a connection's data follows (owner's rule, 2026-12-04): CUBIC on a LAN and direct
//! Wi-Fi, BBR where it helps, on Internet paths, direct and relayed. On Wi-Fi noq's BBR v3 held a tablet's uploads over
//! the LAN to 5-6 MB/s where TCP made 16 and CUBIC 17.6 (2026-12-05, Boox to Mac, 200 MB each, neither side short of
//! CPU); across the Internet, loss that is not congestion and a long round trip are what BBR is for.
//!
//! noq builds one controller per path, but its factory hears nothing about the path (only the time and the MTU), so
//! each connection gets a factory of its own, sharing one flag with the helper: whether the path the connection
//! carries its data on now is near (LAN, direct Wi-Fi) or far. Every path's controller runs both algorithms on every
//! event, so whichever the flag names is warm, and answers with that one's window and pacing. The helper sets the flag
//! from the session's selected path at once and again at every status pass (`service/routes/local.rs`), so a
//! connection that moves from Wi-Fi to cellular moves from CUBIC to BBR with it.

use std::any::Any;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use noq_proto::congestion::{Bbr3Config, Controller, ControllerFactory, ControllerMetrics, CubicConfig};
use noq_proto::RttEstimator;

/// One connection's choice: `true` while its data goes over a near path.
#[derive(Clone, Debug)]
pub struct Near(Arc<AtomicBool>);

impl Near {
    pub(crate) fn new(near: bool) -> Self {
        Self(Arc::new(AtomicBool::new(near)))
    }

    pub fn set(&self, near: bool) {
        self.0.store(near, Ordering::Relaxed);
    }

    pub fn get(&self) -> bool {
        self.0.load(Ordering::Relaxed)
    }
}

/// The factory a connection's paths build their controllers with.
#[derive(Debug)]
pub(crate) struct ByPath {
    near: Near,
    cubic: Arc<CubicConfig>,
    bbr: Arc<Bbr3Config>,
}

impl ByPath {
    pub(crate) fn new(near: Near, initial_window: u64) -> Self {
        let mut cubic = CubicConfig::default();
        cubic.initial_window(initial_window);
        let mut bbr = Bbr3Config::default();
        bbr.initial_window(initial_window);
        Self { near, cubic: Arc::new(cubic), bbr: Arc::new(bbr) }
    }
}

impl ControllerFactory for ByPath {
    fn build(self: Arc<Self>, now: Instant, current_mtu: u16) -> Box<dyn Controller> {
        Box::new(Both {
            near: self.near.clone(),
            cubic: self.cubic.clone().build(now, current_mtu),
            bbr: self.bbr.clone().build(now, current_mtu),
        })
    }
}

/// Both algorithms on one path; the flag says whose window and pacing count.
#[derive(Debug)]
struct Both {
    near: Near,
    cubic: Box<dyn Controller>,
    bbr: Box<dyn Controller>,
}

/// Test builds (`netsim`) may hold every connection to one algorithm, `SZFRIENDS_TEST_CONGESTION=cubic` or `bbr`, to
/// compare the two on a shaped path.
#[cfg(feature = "netsim")]
fn forced() -> Option<bool> {
    static FORCED: std::sync::OnceLock<Option<bool>> = std::sync::OnceLock::new();
    *FORCED.get_or_init(|| match std::env::var("SZFRIENDS_TEST_CONGESTION").as_deref() {
        Ok("cubic") => Some(true),
        Ok("bbr") => Some(false),
        _ => None,
    })
}

#[cfg(not(feature = "netsim"))]
fn forced() -> Option<bool> {
    None
}

impl Both {
    fn active(&self) -> &dyn Controller {
        if forced().unwrap_or_else(|| self.near.get()) {
            self.cubic.as_ref()
        } else {
            self.bbr.as_ref()
        }
    }
}

impl Controller for Both {
    fn on_sent(&mut self, now: Instant, bytes: u64, largest_pn: u64) {
        self.cubic.on_sent(now, bytes, largest_pn);
        self.bbr.on_sent(now, bytes, largest_pn);
    }

    fn on_packet_sent(&mut self, now: Instant, bytes: u16, pn: u64) {
        self.cubic.on_packet_sent(now, bytes, pn);
        self.bbr.on_packet_sent(now, bytes, pn);
    }

    fn on_cwnd_limited(&mut self) {
        self.cubic.on_cwnd_limited();
        self.bbr.on_cwnd_limited();
    }

    fn on_ack(&mut self, now: Instant, sent: Instant, bytes: u64, pn: u64, app_limited: bool, rtt: &RttEstimator) {
        self.cubic.on_ack(now, sent, bytes, pn, app_limited, rtt);
        self.bbr.on_ack(now, sent, bytes, pn, app_limited, rtt);
    }

    fn on_end_acks(&mut self, now: Instant, in_flight: u64, app_limited: bool, largest_acked: Option<u64>) {
        self.cubic.on_end_acks(now, in_flight, app_limited, largest_acked);
        self.bbr.on_end_acks(now, in_flight, app_limited, largest_acked);
    }

    fn on_congestion_event(
        &mut self,
        now: Instant,
        sent: Instant,
        is_persistent_congestion: bool,
        is_ecn: bool,
        lost_bytes: u64,
        largest_lost_pn: u64,
    ) {
        self.cubic.on_congestion_event(now, sent, is_persistent_congestion, is_ecn, lost_bytes, largest_lost_pn);
        self.bbr.on_congestion_event(now, sent, is_persistent_congestion, is_ecn, lost_bytes, largest_lost_pn);
    }

    fn on_packet_lost(&mut self, lost_bytes: u16, pn: u64, now: Instant) {
        self.cubic.on_packet_lost(lost_bytes, pn, now);
        self.bbr.on_packet_lost(lost_bytes, pn, now);
    }

    fn on_spurious_congestion_event(&mut self) {
        self.cubic.on_spurious_congestion_event();
        self.bbr.on_spurious_congestion_event();
    }

    fn on_mtu_update(&mut self, new_mtu: u16) {
        self.cubic.on_mtu_update(new_mtu);
        self.bbr.on_mtu_update(new_mtu);
    }

    fn on_ack_frequency_update(&mut self, ack_eliciting_threshold: u64, requested_max_ack_delay: Duration) {
        self.cubic.on_ack_frequency_update(ack_eliciting_threshold, requested_max_ack_delay);
        self.bbr.on_ack_frequency_update(ack_eliciting_threshold, requested_max_ack_delay);
    }

    fn window(&self) -> u64 {
        self.active().window()
    }

    fn metrics(&self) -> ControllerMetrics {
        self.active().metrics()
    }

    fn clone_box(&self) -> Box<dyn Controller> {
        Box::new(Both { near: self.near.clone(), cubic: self.cubic.clone_box(), bbr: self.bbr.clone_box() })
    }

    fn initial_window(&self) -> u64 {
        self.active().initial_window()
    }

    fn into_any(self: Box<Self>) -> Box<dyn Any> {
        self
    }
}
