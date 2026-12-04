//! The route planner's hold on online (ADR 0027): when a direct try toward a friend runs, and a direct try asked for
//! now.

use super::{Attempt, Driver, DriverEvent, SignalHost};

impl Driver {
    /// Tells the helper when a direct try toward `peer` starts or ends (ADR 0027).
    pub(super) fn report_direct(&mut self, peer: [u8; 32]) {
        let mine = || self.attempts.values().filter(|a| a.peer() == peer && !a.ended());
        let trying = mine().any(|a| a.order.direct_trying());
        let direct = mine().any(|a| a.order.phase() == crate::order::Phase::Direct);
        if self.direct_trying.get(&peer).copied().unwrap_or(false) != trying {
            self.direct_trying.insert(peer, trying);
            self.events.push(DriverEvent::DirectTry { friend: peer, trying, direct });
        }
    }

    /// The route planner wants a direct try toward this friend now (ADR 0027 rule 3): the attempt standing by tries at
    /// once, or a new one starts. A wait for a path that was not found ends; a wait for a friend nobody answered for
    /// stays (presence, not route choice).
    pub fn try_direct_now(&mut self, key: &[u8; 32], host: &mut dyn SignalHost) {
        if self.stopped {
            return;
        }
        if !self.backoff_nobody.contains(key) {
            self.backoff_until.remove(key);
        }
        let id = self.attempts.values().find(|a| a.peer() == *key && !a.ended()).map(|a| a.id);
        match id {
            Some(id) => self.with_attempt(id, host, Attempt::try_direct_now),
            None => self.reach_friend(key, host),
        }
    }
}
