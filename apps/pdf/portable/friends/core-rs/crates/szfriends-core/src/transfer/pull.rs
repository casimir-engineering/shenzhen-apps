//! Fetching one file's blocks from several sources at once (ADR 0018 § 9.6, WP6), sans-IO: the same file (the same
//! tree root) held by several devices, the friend's or this person's own, asked for in parts so that each block
//! crosses one route about once and every holder serves at its own speed. It applies where the receiver asks for
//! blocks itself: Get again (AGAIN 4 and 5), copies between one person's devices (SYNC 7 and 8), and the person's other
//! devices filling from the one that accepted a friend's file and from the friend.
//!
//! The receiver drives WP2's scheduler with each source as a lane: a block the scheduler gives a lane is asked of that
//! source (WANT BLOCKS, then the source's HASHES and PARTs as for an offer); a block that completes is credited to
//! the source whose part completed it, which measures each source's rate; a copy the scheduler cancels (the block
//! arrived from elsewhere) is reported to that source as a HAVE, so it stops. A source that closes or falls silent
//! gives its blocks back to the others, and the endgame asks a second source for a block only when it would finish
//! it sooner. Every part written to the copy is reported too ([`Pull::part_arrived`]): it keeps a source whose blocks
//! take many seconds from looking silent, and measures a slow one within a second. The scheduler's request for a
//! Bluetooth lane reaches the driver ([`PullAction::OpenLane`]), which may dial one to a holder that is one of the
//! person's own devices; the lane then joins the pull as a source of its own. Nothing here is on the wire: WANT
//! BLOCKS, HAVE and PART are the ADR's.

use std::collections::{BTreeMap, BTreeSet};
use std::time::Duration;

use szfriends_wire::RouteMethod;

use super::geometry::Geometry;
use super::scheduler::{Action, Config, Scheduler};
use crate::session::lanes::{LaneEvent, LaneRequest};

/// A source: a session with a device that holds the file, as the driver names it.
pub type SourceId = u64;

const KEY: u64 = 0;

/// What to tell a source.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PullAction {
    /// Ask for these blocks (WANT BLOCKS, or WANT on a session that already serves the file).
    Want { source: SourceId, ranges: Vec<(u32, u32)> },
    /// These blocks arrived from elsewhere: a HAVE, so the source drops what it has not sent of them.
    Have { source: SourceId, ranges: Vec<(u32, u32)> },
    /// The scheduler asks for a lane on this route (Bluetooth beside slow sources): the driver may open one to a
    /// holder it can reach there, and adds it as a source once it serves.
    OpenLane { route: RouteMethod },
}

#[derive(Debug)]
pub struct Pull {
    scheduler: Scheduler,
    geometry: Geometry,
    /// What each source was asked for and has not delivered or been told about.
    asked: BTreeMap<SourceId, BTreeSet<u32>>,
    /// When each block was asked of each source: its arrival then measures that source's round trip, asking included.
    /// Credited at arrival alone, every round trip read 0 and the lane stayed at its floor of 8 blocks in flight; by
    /// block alone, a block asked again of a second source (the endgame) credited the first with the second's time.
    asked_at: BTreeMap<(u32, SourceId), Duration>,
    now: Duration,
    next_index: u8,
    /// The blocks to fetch, wanted of the scheduler once the first source is up: wanted with no lane at all, the
    /// scheduler would ask for Bluetooth at once (nothing measured, so nothing beside it is fast).
    pending: Option<Vec<(u32, u32)>>,
    /// Blocks a source was asked for before it came up that nobody wants any more: it hears so in a HAVE.
    not_wanted: Vec<(SourceId, u32)>,
    /// When each source last completed a block: a block asked meanwhile waited behind it there.
    done_at: BTreeMap<SourceId, Duration>,
}

fn ranges(blocks: &BTreeSet<u32>) -> Vec<(u32, u32)> {
    let mut out: Vec<(u32, u32)> = Vec::new();
    for &block in blocks {
        match out.last_mut() {
            Some((first, count)) if *first + *count == block => *count += 1,
            _ => out.push((block, 1)),
        }
    }
    out
}

impl Pull {
    /// A pull of the blocks `missing` names (all of them for a new copy; what the map lacks when resuming).
    pub fn new(geometry: Geometry, missing: &[(u32, u32)], config: Config, now: Duration) -> Self {
        let mut scheduler = Scheduler::new(config);
        scheduler.add_transfer(KEY, geometry);
        let pending = Some(missing.to_vec());
        Self {
            scheduler,
            geometry,
            asked: BTreeMap::new(),
            asked_at: BTreeMap::new(),
            now,
            next_index: 0,
            pending,
            not_wanted: Vec::new(),
            done_at: BTreeMap::new(),
        }
    }

    pub fn geometry(&self) -> &Geometry {
        &self.geometry
    }

    /// A source is ready to serve (its BLOCKS FOLLOW arrived, and its leaves checked against the root).
    pub fn source_up(&mut self, source: SourceId, route: RouteMethod, now: Duration) {
        self.source_up_asked(source, route, None, now);
    }

    /// The same for a source already asked for one block (`asked`: the block and when), the ask that brought its
    /// tree: it holds that block first, and it is not asked for it again (asked twice, a holder sends it twice, the
    /// second time from its start: dec2's slow first block, asked again while it still arrived at 25 KB/s). When
    /// nobody wants that block any more, the source hears so.
    pub fn source_up_asked(
        &mut self,
        source: SourceId,
        route: RouteMethod,
        asked: Option<(u32, Duration)>,
        now: Duration,
    ) {
        if self.asked.contains_key(&source) {
            return;
        }
        let asked = asked.filter(|(block, _)| *block < self.geometry.blocks);
        let mut set = BTreeSet::new();
        if let Some((block, at)) = asked {
            set.insert(block);
            self.asked_at.insert((block, source), at);
        }
        self.asked.insert(source, set);
        let index = self.next_index;
        self.next_index = self.next_index.saturating_add(1);
        match self.pending.take() {
            Some(missing) => {
                self.scheduler.lane_event(LaneEvent::Up { lane: source, index, route }, now);
                // That block first, so it is the lane's oldest, then the rest.
                let first =
                    asked.map(|(block, _)| block).filter(|b| missing.iter().any(|&(f, c)| (f..f + c).contains(b)));
                if let Some(block) = first {
                    let _ = self.scheduler.want(KEY, &[(block, 1)], now);
                    let rest: BTreeSet<u32> =
                        missing.iter().flat_map(|&(f, c)| f..f + c).filter(|b| *b != block).collect();
                    let _ = self.scheduler.want(KEY, &ranges(&rest), now);
                } else {
                    let _ = self.scheduler.want(KEY, &missing, now);
                }
            }
            None => {
                self.scheduler.lane_up_asked(source, index, route, asked.map(|(block, _)| (KEY, block)), now);
            }
        }
        if let Some((block, _)) = asked {
            if !self.scheduler.holds(source, KEY, block) {
                self.asked.get_mut(&source).expect("inserted").remove(&block);
                self.asked_at.remove(&(block, source));
                self.not_wanted.push((source, block));
            }
        }
    }

    /// A source's session ended: what it was asked for and did not deliver goes to the others.
    pub fn source_down(&mut self, source: SourceId, now: Duration) {
        if self.asked.remove(&source).is_some() {
            self.scheduler.lane_event(LaneEvent::Down { lane: source }, now);
        }
        self.asked_at.retain(|(_, asked_of), _| *asked_of != source);
        self.done_at.remove(&source);
    }

    /// Something arrived from a source (any part, any frame): it is alive.
    pub fn heard(&mut self, source: SourceId, now: Duration) {
        self.now = now;
        self.scheduler.heard(source, now);
    }

    /// Whether `source` was asked for blocks that have not arrived: its session is watched for silence.
    pub fn awaits(&self, source: SourceId) -> bool {
        self.asked.get(&source).is_some_and(|asked| !asked.is_empty())
    }

    /// Bytes from `source` reached this side (any, before a part is whole): it is alive and moving, see
    /// [`Scheduler::moving`]. `true` when it was silent (the planner may have something to ask).
    pub fn bytes_from(&mut self, source: SourceId, now: Duration) -> bool {
        self.now = now;
        self.scheduler.moving(source, now)
    }

    /// `bytes` of a PART from `source` were written to the copy (the receiver's write completion), or arrived for a
    /// block already complete (`late`): see [`Scheduler::arrived`].
    pub fn part_arrived(&mut self, source: SourceId, bytes: u64, late: bool, now: Duration) {
        self.now = now;
        self.scheduler.arrived(source, bytes, !late, now);
    }

    /// A block completed, checked and written; the part that completed it came from `source`.
    pub fn arrived(&mut self, source: SourceId, block: u32, now: Duration) {
        if block >= self.geometry.blocks || self.scheduler.is_done(KEY) {
            return;
        }
        self.now = now;
        if let Some(asked) = self.asked.get_mut(&source) {
            asked.remove(&block);
        }
        // Credited to that source as a copy sent whole: its rate and round trip are measured this way. The round trip
        // is from the ask (or the source's previous block, which it waited behind) to the block, less the block's own
        // time on the route at the source's rate: at 25 KB/s a 1 MiB block takes 40 s, and Bluetooth's second block
        // waits 13 s behind its first; counted as round trip, they doubled that source's expected time per block.
        let asked_at = self.asked_at.remove(&(block, source)).unwrap_or(now);
        let started = self.done_at.insert(source, now).map_or(asked_at, |done| asked_at.max(done));
        let rate = self.scheduler.lane_stats(source).map_or(f64::INFINITY, |l| l.rate);
        let carried = Duration::from_secs_f64((self.geometry.span(block).1 as f64 / rate).min(1e6));
        let sent = (started + carried).min(now);
        self.forget_asked(block);
        self.scheduler.sent_at(source, KEY, block, sent, now);
        let _ = self.scheduler.have(KEY, &[(block, 1)], now);
    }

    /// When `block` was asked of each source: forgotten once it arrived or failed.
    fn forget_asked(&mut self, block: u32) {
        let asked: Vec<(u32, SourceId)> =
            self.asked_at.range((block, 0)..=(block, SourceId::MAX)).map(|(k, _)| *k).collect();
        for key in asked {
            self.asked_at.remove(&key);
        }
    }

    /// A block failed its leaf: asked for again, alone.
    pub fn failed(&mut self, block: u32, now: Duration) {
        for asked in self.asked.values_mut() {
            asked.remove(&block);
        }
        self.forget_asked(block);
        let _ = self.scheduler.want(KEY, &[(block, 1)], now);
    }

    pub fn tick(&mut self, now: Duration) {
        self.now = now;
        self.scheduler.tick(now);
    }

    pub fn next_timer(&self) -> Option<Duration> {
        self.scheduler.next_timer()
    }

    /// What the planner makes of `source`, for the log: its rate, round trip, what it was asked, its cap.
    pub fn describe_source(&self, source: SourceId) -> String {
        let Some(l) = self.scheduler.lane_stats(source) else { return "no lane".into() };
        let cap = self.scheduler.lane_cap(source, self.geometry.block_bytes());
        format!(
            "lane {:.3} MB/s, rtt {} ms, {:.1} MB asked, cap {:.1} MB{}",
            l.rate / 1e6,
            l.rtt.as_millis(),
            l.in_flight as f64 / 1e6,
            cap as f64 / 1e6,
            if l.silent { ", silent" } else { "" }
        )
    }

    /// Every block arrived.
    pub fn is_done(&self) -> bool {
        self.pending.as_ref().is_none_or(|missing| missing.is_empty()) && self.scheduler.is_done(KEY)
    }

    /// What to send to whom, one WANT and one HAVE per source at most.
    pub fn take_actions(&mut self) -> Vec<PullAction> {
        let mut wants: BTreeMap<SourceId, BTreeSet<u32>> = BTreeMap::new();
        let mut haves: BTreeMap<SourceId, BTreeSet<u32>> = BTreeMap::new();
        let mut opens: Vec<RouteMethod> = Vec::new();
        for (source, block) in std::mem::take(&mut self.not_wanted) {
            haves.entry(source).or_default().insert(block);
        }
        for action in self.scheduler.take_actions() {
            match action {
                Action::Send { lane, block, .. } => {
                    // Not asked again of a source asked already (its first ask, before it came up).
                    if let Some(asked) = self.asked.get_mut(&lane).filter(|asked| !asked.contains(&block)) {
                        asked.insert(block);
                        self.asked_at.insert((block, lane), self.now);
                        wants.entry(lane).or_default().insert(block);
                        haves.entry(lane).or_default().remove(&block);
                    }
                }
                Action::Cancel { lane, block, .. } => {
                    if self.asked.get_mut(&lane).is_some_and(|asked| asked.remove(&block)) {
                        haves.entry(lane).or_default().insert(block);
                    }
                    self.asked_at.remove(&(block, lane));
                    if let Some(wanted) = wants.get_mut(&lane) {
                        wanted.remove(&block);
                    }
                }
                // A lane to a holder: the driver's to open (it becomes a source of its own once it serves). Closing a
                // silent source is the session's own liveness, not the pull's.
                Action::Lane(LaneRequest::Open { route } | LaneRequest::OpenBeside { route, .. }) => {
                    if !opens.contains(&route) {
                        opens.push(route);
                    }
                }
                Action::Lane(LaneRequest::Close { .. }) => {}
            }
        }
        let mut out = Vec::new();
        for (source, blocks) in wants.into_iter().filter(|(_, b)| !b.is_empty()) {
            out.push(PullAction::Want { source, ranges: ranges(&blocks) });
        }
        for (source, blocks) in haves.into_iter().filter(|(_, b)| !b.is_empty()) {
            out.push(PullAction::Have { source, ranges: ranges(&blocks) });
        }
        out.extend(opens.into_iter().map(|route| PullAction::OpenLane { route }));
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::{HashMap, VecDeque};

    const MIB: u64 = 1 << 20;

    /// A source serving what it was asked in order at `rate` bytes per second, after `delay` each way; `lost_at`
    /// ends its session.
    struct Source {
        route: RouteMethod,
        rate: f64,
        delay: Duration,
        queue: VecDeque<u32>,
        busy_until: Duration,
        serving: Option<u32>,
        lost_at: Option<Duration>,
        served: u64,
    }

    /// Runs a pull in virtual time; returns (seconds, blocks each source delivered, blocks delivered twice).
    fn simulate(size: u64, mut sources: Vec<Source>) -> (f64, Vec<u64>, u64) {
        let geometry = Geometry::for_size(size).unwrap();
        let mut now = Duration::ZERO;
        let mut pull = Pull::new(geometry, &[(0, geometry.blocks)], Config::default(), now);
        for (id, source) in sources.iter().enumerate() {
            pull.source_up(id as u64, source.route, now);
        }
        let mut have = vec![false; geometry.blocks as usize];
        let mut twice = 0;
        // Requests in flight toward each source: (arrives at, Want or Have).
        let mut requests: Vec<(Duration, PullAction)> = Vec::new();
        let step = Duration::from_millis(1);
        let mut live: HashMap<u64, bool> = (0..sources.len() as u64).map(|id| (id, true)).collect();
        while !pull.is_done() {
            assert!(now < Duration::from_secs(600), "the pull never finished");
            for action in pull.take_actions() {
                let source = match &action {
                    PullAction::Want { source, .. } | PullAction::Have { source, .. } => *source,
                    PullAction::OpenLane { .. } => continue,
                };
                requests.push((now + sources[source as usize].delay, action));
            }
            requests.retain(|(at, action)| {
                if *at > now {
                    return true;
                }
                match action {
                    PullAction::Want { source, ranges } => {
                        let queue = &mut sources[*source as usize].queue;
                        queue.extend(ranges.iter().flat_map(|&(f, c)| f..f + c));
                    }
                    PullAction::Have { source, ranges } => {
                        let queue = &mut sources[*source as usize].queue;
                        queue.retain(|b| !ranges.iter().any(|&(f, c)| (f..f + c).contains(b)));
                    }
                    PullAction::OpenLane { .. } => {}
                }
                false
            });
            for (id, source) in sources.iter_mut().enumerate() {
                let id = id as u64;
                if !live[&id] {
                    continue;
                }
                if source.lost_at.is_some_and(|at| now >= at) {
                    live.insert(id, false);
                    pull.source_down(id, now);
                    continue;
                }
                if let Some(block) = source.serving {
                    if now >= source.busy_until + source.delay {
                        source.serving = None;
                        source.served += 1;
                        pull.heard(id, now);
                        if have[block as usize] {
                            twice += 1;
                        } else {
                            have[block as usize] = true;
                            pull.arrived(id, block, now);
                        }
                    }
                }
                if source.serving.is_none() {
                    if let Some(block) = source.queue.pop_front() {
                        let bytes = geometry.span(block).1 as f64;
                        source.busy_until = now + Duration::from_secs_f64(bytes / source.rate);
                        source.serving = Some(block);
                    }
                } else if now.as_millis() % 500 == 0 {
                    pull.heard(id, now); // its pings
                }
            }
            pull.tick(now);
            now += step;
        }
        (now.as_secs_f64(), sources.iter().map(|s| s.served).collect(), twice)
    }

    fn source(route: RouteMethod, megabytes_per_second: f64, delay_ms: u64) -> Source {
        Source {
            route,
            rate: megabytes_per_second * 1e6,
            delay: Duration::from_millis(delay_ms),
            queue: VecDeque::new(),
            busy_until: Duration::ZERO,
            serving: None,
            lost_at: None,
            served: 0,
        }
    }

    #[test]
    fn three_holders_fill_one_copy_at_about_their_sum() {
        // The friend's Mac on the LAN, the person's own Mac that already took it, the friend's phone on the LAN.
        let sources = vec![
            source(RouteMethod::Lan, 40.0, 2),
            source(RouteMethod::Lan, 20.0, 2),
            source(RouteMethod::Lan, 10.0, 3),
        ];
        let (seconds, served, twice) = simulate(256 * MIB, sources);
        let alone = 256.0 * MIB as f64 / 40e6;
        let together = 256.0 * MIB as f64 / 70e6;
        eprintln!("three holders: {seconds:.2} s (sum {together:.2} s, fastest alone {alone:.2} s), {served:?}, {twice} twice");
        assert!(seconds < together * 1.15, "{seconds:.2} s against {together:.2} s at the sum ({alone:.2} s alone)");
        assert!(served.iter().all(|&n| n > 0), "every holder served: {served:?}");
        assert!(twice <= 4, "at most the endgame's duplicates: {twice}");
    }

    #[test]
    fn a_holder_that_leaves_half_way_costs_only_its_share() {
        let mut sources = vec![source(RouteMethod::Lan, 40.0, 2), source(RouteMethod::Lan, 40.0, 2)];
        sources[1].lost_at = Some(Duration::from_secs(1));
        let (seconds, served, _) = simulate(256 * MIB, sources);
        let alone = 256.0 * MIB as f64 / 40e6;
        eprintln!("one of two leaves at 1 s: {seconds:.2} s (one alone {alone:.2} s), {served:?}");
        assert!(seconds < alone, "{seconds:.2} s, alone {alone:.2} s");
        assert!(served.iter().sum::<u64>() >= 256);
    }

    #[test]
    fn a_slow_holder_never_holds_up_the_end() {
        // A friend's phone over Bluetooth beside a Mac on a slow network: it helps while much is left, and the last
        // blocks come from the Mac.
        let sources = vec![source(RouteMethod::Lan, 2.0, 2), source(RouteMethod::Bluetooth, 0.17, 30)];
        let (seconds, served, _) = simulate(32 * MIB, sources);
        let alone = 32.0 * MIB as f64 / 2e6;
        eprintln!("slow network and Bluetooth: {seconds:.2} s (the Mac alone {alone:.2} s), {served:?}");
        assert!(seconds <= alone + 1.0, "{seconds:.2} s, the Mac alone {alone:.2} s, served {served:?}");
    }
}
