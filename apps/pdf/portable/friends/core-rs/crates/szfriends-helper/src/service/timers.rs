//! When the service looks at its sessions again, and the periodic work it does then (split from `sessions.rs`).

use std::time::{Duration, Instant};

use szfriends_core::session::monotonic_now;
use szfriends_core::store::unix_now;

use super::State;

impl State {
    /// The next time the service should look at its sessions.
    pub fn next_wakeup(&self) -> Duration {
        let now = monotonic_now();
        let timers = self.sessions.map.values().filter_map(|s| s.channel.poll_timeout()).chain(self.pull_due()).min();
        let flush = self
            .sessions
            .map
            .values()
            .filter_map(|s| s.flush_due)
            .chain(self.store.block_flush_due())
            .chain(self.finishing_due())
            .min();
        let mut wait = timers.map_or(Duration::from_millis(250), |at| at.saturating_sub(now));
        if let Some(at) = flush {
            wait = wait.min(at.saturating_duration_since(Instant::now()));
        }
        let devices = [self.devices.capture_at, self.devices.code_deadline.map(|(_, at)| at), self.devices.refresh_at];
        if let Some(at) = devices.into_iter().flatten().min_by(f64::total_cmp) {
            wait = wait.min(Duration::from_secs_f64((at - unix_now()).max(0.0)));
        }
        if let Some(at) = self.nearby_wakeup() {
            wait = wait.min(Duration::from_secs_f64((at - unix_now()).max(0.0)));
        }
        if let Some(routes) = self.routes_wakeup() {
            wait = wait.min(routes);
        }
        wait
    }

    /// Periodic work: nearby's timers, friends online could reach, and what waited too long in the outbox.
    pub fn tick(&mut self) {
        self.nearby_tick();
        self.probes_tick();
        self.boost_tick();
        self.direct_wifi_tick();
        self.lane_health_tick();
        self.reconsider_pulls();
        self.serving_tick();
        self.join_tick(unix_now());
        self.sync_tick(unix_now());
        self.reach_online();
        #[cfg(feature = "online")]
        self.sweep_links();
        #[cfg(feature = "online")]
        self.offer_join_online();
        if let Ok(expired) = self.store.expire_outbox(unix_now()) {
            if !expired.is_empty() {
                self.changed();
            }
        }
    }
}
