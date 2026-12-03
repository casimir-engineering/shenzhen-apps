//! Dials that only repeat a session already live (`refuseRepeatedDialOnLink:` in the Mac helper's +Backoff.m).
//!
//! A helper that dials a device again and again while a session with it is live (an older one comparing that device's
//! route with a session it keeps with another of the person's devices, ADR 0016) redials at once after each superseded
//! close: 25 dials a second, for hours. CLOSE superseded never backs it off and any other reason does, so from the
//! third such dial the new session closes with `RepeatedDial` and the session already live carries on.

use szfriends_core::session::monotonic_now;
use szfriends_core::wire::CloseReason;

use crate::service::State;

/// The first two dials beside a live session settle as the race says (two crossing dials are normal); every later one
/// is refused until this long has passed without one.
const SETTLED: u32 = 2;
const MEMORY_SECONDS: f64 = 600.0;

impl State {
    /// Whether link `id`, which lost the race to (or doubled) `current`, a live session with the same device, was one
    /// dial too many from them and is closed here.
    pub(crate) fn refuse_repeated_dial(&mut self, id: u64, current: u64) -> bool {
        let Some(session) = self.sessions.map.get(&id) else { return false };
        let Some(device) = session.channel.remote_identity().copied() else { return false };
        if session.channel.is_initiator() {
            return false;
        }
        let now = monotonic_now().as_secs_f64();
        let before = self.nearby.repeated_dials.get(&device).copied().filter(|(_, at)| now - at < MEMORY_SECONDS);
        let count = before.map_or(0, |(count, _)| count) + 1;
        self.nearby.repeated_dials.insert(device, (count, now));
        if count <= SETTLED {
            return false;
        }
        let since = before.map_or(0.0, |(_, at)| now - at);
        let who = super::trace::who(session.meta.purpose, session.conversation.as_deref());
        let line = format!(
            "race {who}: #{id} against #{current}: refused: their dial {count} beside it, {since:.1} s after the last \
             (they back off)"
        );
        self.nearby.trace.say(&format!("refused|{}", hex::encode(device)), line);
        if let Some(session) = self.sessions.map.get_mut(&id) {
            session.meta.superseded = true; // our decision, never a failure of theirs to reach
            session.meta.adopted = false;
        }
        self.close(id, CloseReason::RepeatedDial);
        true
    }

    /// Whether live session `id` is with another device than `device` (the one a dial or a candidate is for).
    pub(crate) fn with_other_device(&self, id: u64, device: Option<&[u8; 32]>) -> bool {
        let remote = self.sessions.map.get(&id).and_then(|s| s.channel.remote_identity());
        matches!((remote, device), (Some(remote), Some(device)) if remote != device)
    }
}
