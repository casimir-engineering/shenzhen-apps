//! A second session with the same device (links.rs, and own.rs for the person's own devices), where both sides run
//! every route at once (capability bit 11): it joins the group of the one it met (`lanes_members.rs`), and nothing is
//! replaced because it ranks lower.

use super::*;

impl State {
    /// Whether a new session `id` and `current`, with the same device, both run every route at once (bit 11).
    pub(in crate::service::nearby) fn all_routes_with(&self, id: u64, current: u64) -> bool {
        let head = self.head_of(current);
        let both = |s: u64| self.sessions.map.get(&s).is_some_and(|s| s.channel.all_routes());
        self.lanes && both(id) && both(head) && self.sessions.groups.by_head.contains_key(&head)
    }

    /// A new session beside `current` with the same device, both running every route at once: a member of its group
    /// (`lanes.rs`). A duplicate on a route the group already has live is settled as the race settles one route: one
    /// side dialed twice, so that initiator closes the newer and the other waits for its CLOSE; or both dialed at once,
    /// so both close the one whose initiator's key is higher (`session_a_wins` at equal rank), and both sides keep the
    /// same one. When that is the older, the newer joins first and the older closes as a member would: the group goes
    /// on, nothing restarts.
    pub(in crate::service::nearby) fn beside(&mut self, id: u64, current: u64) {
        let head = self.head_of(current);
        let route = self.sessions.map.get(&id).map(|s| s.meta.race_route(&s.channel)).unwrap_or(RouteMethod::None);
        let existing = self.sessions.groups.by_head.get(&head).and_then(|g| g.lanes.live_on(route, id));
        let Some(existing) = existing else {
            self.trace_race(id, Some(current), "both stay: it joins the group (every route at once)");
            if !self.join_group(id, head) {
                self.trace_race(id, Some(current), "could not join the group: it stands by");
            }
            return;
        };
        match self.race(id, existing) {
            Some(true) => {
                self.trace_race(id, Some(existing), "both dialed this route: the other one closes, this one joins");
                // The newer joins before the older goes, so the group always has the route; the older's end hands its
                // blocks (or, the first session, the conversation) over as any end does (`lane_closed`).
                self.join_group_over(id, head, Some(existing));
                self.close(existing, CloseReason::Superseded);
            }
            Some(false) | None if self.refuse_repeated_dial(id, existing) => {}
            Some(false) => {
                self.trace_race(id, Some(existing), "a duplicate on this route: the older one stays, this one closes");
                self.supersede(id);
            }
            None => self.trace_race(id, Some(existing), "a duplicate on this route: waits for the initiator's close"),
        }
    }
}
