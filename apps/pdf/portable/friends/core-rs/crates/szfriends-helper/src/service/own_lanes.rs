//! Lanes with the person's own devices (ADR 0018 § 6 and § 9.6): the sync session with another of the person's
//! devices forms a group like a friend's first session (`lanes.rs`, `nearby/own.rs`), and a copy pulled over a slow
//! route gets a Bluetooth lane beside it. Either side dials it: the puller when its pull's scheduler asks for
//! Bluetooth (its holders measure under 4 MB/s together), the holder when its serve moves under 4 MB/s for 3 s, as one
//! may see the other on Bluetooth when the other cannot (a phone's scans are held in the background while its
//! advertising goes on). Bluetooth only, to where the device is seen on it; never the session race, never the sync.
//!
//! On such a lane a copy's own frames are the lane's: blocks asked there (SYNC WANT BLOCKS) are served there, by a serve
//! known by the lane, and its HAVEs reach that serve; the answer (BLOCKS FOLLOW or NONE), HASHES and PARTs that come
//! there are the lane's holder's, which the pull counts as a holder of its own. Everything else on it is handled as
//! on the sync session. The side that dialed a lane closes it once no pull and no serve used it for 30 s; the
//! session's end ends its lanes. A released helper refuses such a lane (CLOSE `LaneRefused`).

use std::time::{Duration, Instant};

use szfriends_core::store::unix_now;
use szfriends_core::transfer::scheduler::BLUETOOTH_HELPS_BELOW;
use szfriends_core::wire::{tag, CloseReason, Frame, FrameType, NoiseCipher, RouteMethod};

use super::lanes::REDIAL_SECONDS;
use super::nearby::{DialPlan, Purpose};
use super::{hex, State};
use crate::log;

/// How often the own-device groups are looked at (serves that want a lane, lanes nobody uses).
const PASS_EVERY: Duration = Duration::from_millis(250);
/// A serve's rate is weighed over this long while it has blocks to send.
const SERVE_WEIGHED_OVER: Duration = Duration::from_secs(3);
/// A lane this side dialed closes once no pull and no serve used it for this long.
const IDLE_CLOSE: Duration = Duration::from_secs(30);

impl State {
    /// The device a group is with, when it is one of the person's own devices.
    fn own_group_device(&self, head: u64) -> Option<[u8; 32]> {
        self.sessions.groups.by_head.get(&head).and_then(|g| g.device)
    }

    /// A frame on `lane` of an own-device group whose first session is `head`: `true` when it was the lane's own (a
    /// copy asked, answered or served there); `false` hands it to the session as any lane's frame.
    pub(crate) fn own_lane_frame(&mut self, head: u64, lane: u64, frame: &Frame) -> bool {
        if self.own_group_device(head).is_none() {
            return false;
        }
        match frame.frame_type {
            FrameType::Sync => self.own_device_frame_via(head, lane, frame),
            FrameType::Have => {
                let Some(transfer) = frame.get(tag::ID).map(hex) else { return false };
                self.again.serving.contains_key(&(lane, transfer)) && self.again_block_frame(lane, frame)
            }
            FrameType::Hashes if self.pulls.sent_by_holder(lane, frame) => {
                self.pull_frame(lane, frame);
                true
            }
            _ => false,
        }
    }

    /// The running pull's scheduler asked for a lane on `route`: a Bluetooth lane to each of the person's own devices
    /// that holds the file and has none. Other routes are not opened for own devices.
    pub(crate) fn pull_wants_lane(&mut self, route: RouteMethod) {
        if route != RouteMethod::Bluetooth {
            return;
        }
        for head in self.pulls.own_heads() {
            self.open_own_lane(head, "the pull's holders move under 4 MB/s");
        }
    }

    /// Dials a Bluetooth lane to the device of own-device group `head`, unless the group has one on Bluetooth (live,
    /// being dialed, or the session itself), dialed one there within the last 10 s, or the device is not seen there.
    pub(crate) fn open_own_lane(&mut self, head: u64, why: &str) -> bool {
        let route = RouteMethod::Bluetooth;
        let Some(device) = self.own_group_device(head).filter(|_| self.lanes) else { return false };
        let group = &self.sessions.groups.by_head[&head];
        let now = unix_now();
        if group.lanes.has_route(route) || group.dialed.get(&route).is_some_and(|at| now - at < REDIAL_SECONDS) {
            return false;
        }
        let name = format!("dev-{}", hex(&device));
        let who = format!("own device {}", &name[4..12]);
        let sighting = self
            .nearby
            .merger
            .candidates()
            .iter()
            .filter(|c| c.conversation_id.as_deref() == Some(name.as_str()))
            .flat_map(|c| c.sightings.iter())
            .find(|s| s.route == route && s.method == szfriends_core::nearby::Method::Bluetooth && !s.public)
            .map(|s| (s.endpoint.clone(), s.method));
        let Some((endpoint, method)) = sighting else {
            let line = format!("lane wanted on Bluetooth for {who} ({why}): not seen on Bluetooth here");
            self.trace_lane(&who, line);
            return false;
        };
        let Some(session) = self.sessions.map.get(&head) else { return false };
        let (remote_static, aes) = (session.channel.remote_static().copied(), session.channel.aes_lanes());
        let (Some(mut options), Some(remote_static)) = (self.own_device_options(&device, route), remote_static) else {
            return false;
        };
        let provisional = self.sessions.groups.provisional();
        let group = self.sessions.groups.by_head.get_mut(&head).expect("looked up");
        group.dialed.insert(route, now);
        let Some((_, token)) = group.lanes.reserve(provisional, route) else { return false };
        // The device the session is with, and no other: its static key and identity, the lane bound to the session.
        options.remote_static = Some(remote_static);
        options.expected_identity = Some(device);
        options.request_token = None;
        options.lane = Some(token);
        if aes {
            options.cipher = NoiseCipher::AesGcm;
        }
        let plan = DialPlan {
            method,
            endpoint: endpoint.clone(),
            route,
            purpose: Purpose::Lane,
            options,
            conversation: Some(name),
            probe: false,
            request_token: None,
            attempt_key: None,
            dial_key: format!("lane|{head}|{}|{endpoint}", route as u8),
            lane: Some((head, provisional)),
        };
        self.sessions.groups.head_of.insert(provisional, head);
        self.trace_lane(&who, format!("lane wanted on Bluetooth for {who} ({why}): dialing"));
        if !self.dial(plan.clone(), 0.0) {
            self.lane_dial_failed(&plan);
            return false;
        }
        true
    }

    fn trace_lane(&mut self, who: &str, line: String) {
        self.nearby.trace.say(&format!("lane|{who}"), line);
    }

    /// A lane of an own-device group, for the log.
    pub(crate) fn trace_own_lane(&mut self, lane: u64, what: &str) {
        let head = self.head_of(lane);
        let route = self.sessions.groups.route_of(head, lane).unwrap_or(RouteMethod::None);
        let who =
            self.own_group_device(head).map_or("own device".to_owned(), |d| format!("own device {}", &hex(&d)[..8]));
        log!("lane #{lane} ({route:?}) of {who}, session #{head}: {what}");
    }

    /// Four times a second at most: serves on a slow route ask for a Bluetooth lane, and lanes nobody uses close.
    pub(crate) fn own_lanes_pass(&mut self) {
        let now = Instant::now();
        let checked = self.sessions.groups.own_checked;
        if !self.lanes || checked.is_some_and(|at| now.duration_since(at) < PASS_EVERY) {
            return;
        }
        self.sessions.groups.own_checked = Some(now);
        self.serves_want_lanes(now);
        self.close_idle_own_lanes(now);
    }

    /// The holder's side: a copy it serves on the session with one of the person's devices, on a route other than
    /// Bluetooth, that had blocks to send for 3 s and moved under 4 MB/s, asks for a Bluetooth lane to that device.
    fn serves_want_lanes(&mut self, now: Instant) {
        let keys: Vec<(u64, String)> = self
            .again
            .serving
            .iter()
            .filter(|((id, _), s)| s.sync && self.own_group_device(*id).is_some())
            .map(|(key, _)| key.clone())
            .collect();
        for key in keys {
            let route = self.sessions.map.get(&key.0).map(|s| s.meta.race_route(&s.channel));
            let Some(route) = route.filter(|r| *r != RouteMethod::Bluetooth) else { continue };
            let Some(serving) = self.again.serving.get_mut(&key) else { continue };
            if !serving.serve.busy() {
                serving.busy_mark = None;
                continue;
            }
            let (since, bytes) = *serving.busy_mark.get_or_insert((now, serving.sent_bytes));
            let elapsed = now.duration_since(since);
            if elapsed < SERVE_WEIGHED_OVER {
                continue;
            }
            let rate = serving.sent_bytes.saturating_sub(bytes) as f64 / elapsed.as_secs_f64();
            serving.busy_mark = Some((now, serving.sent_bytes));
            if rate < BLUETOOTH_HELPS_BELOW {
                self.open_own_lane(key.0, &format!("serving {:.0} KB/s on {route:?}", rate / 1e3));
            }
        }
    }

    /// Lanes this side dialed to the person's devices close once no pull and no serve used them for 30 s.
    fn close_idle_own_lanes(&mut self, now: Instant) {
        let heads: Vec<u64> =
            self.sessions.groups.by_head.iter().filter(|(_, g)| g.device.is_some()).map(|(h, _)| *h).collect();
        let mut idle = Vec::new();
        for head in heads {
            let lanes: Vec<u64> = self.sessions.groups.by_head[&head]
                .lanes
                .live()
                .map(|(lane, ..)| lane)
                .filter(|lane| *lane != head)
                .filter(|lane| {
                    self.sessions.map.get(lane).is_some_and(|s| s.channel.is_initiator() && s.meta.our_close.is_none())
                })
                .collect();
            for lane in lanes {
                let used = self.pulls.holds(lane) || self.again.serving.keys().any(|(on, _)| *on == lane);
                let group = self.sessions.groups.by_head.get_mut(&head).expect("listed");
                let at = group.used_at.entry(lane).or_insert(now);
                if used {
                    *at = now;
                } else if now.duration_since(*at) >= IDLE_CLOSE {
                    idle.push(lane);
                }
            }
        }
        for lane in idle {
            self.trace_own_lane(lane, "closed: no copy used it for 30 s");
            self.close(lane, CloseReason::Normal);
        }
    }
}
