//! What a QUIC path does besides QUIC, on a thread of its own: the server-reflexive candidates from the host's STUN
//! servers on the path's own socket, the punches toward the peer's candidates, and over the relay the TURN client
//! (Allocate under the host's long-term credentials, ChannelBind to the peer's relayed address, Refresh while the
//! path lives, and the allocation released at the end). Answers reach it as the path's non-QUIC datagrams.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender};
use std::sync::Arc;
use std::time::{Duration, Instant};

use szfriends_quic::online::OnlinePath;

use super::turn::{self, Answer, Credentials, Transaction};

/// A STUN or TURN request goes again after these (then gives up): RFC 8489's 500 ms doubling, shortened, as a path
/// that does not answer within two seconds is no candidate worth waiting for.
const RETRIES: [Duration; 4] =
    [Duration::from_millis(250), Duration::from_millis(500), Duration::from_millis(1000), Duration::from_millis(1500)];
/// Punches: every 50 ms for the first second, then every 250 ms.
const PUNCH_FAST: Duration = Duration::from_millis(50);
const PUNCH_FAST_FOR: Duration = Duration::from_secs(1);
const PUNCH_SLOW: Duration = Duration::from_millis(250);
/// The allocation's lifetime asked for, and how long before its end it is refreshed; channels every 4 minutes
/// (they last 10, their permission 5).
const LIFETIME: u32 = 600;
const CHANNEL_REFRESH: Duration = Duration::from_secs(240);
/// The first channel number (RFC 8656 § 12: 0x4000 to 0x4fff).
pub const FIRST_CHANNEL: u16 = 0x4000;

pub enum Command {
    /// Binding requests to these STUN servers; [`WorkerEvent::Gathered`] with what they saw.
    Gather(Vec<SocketAddr>),
    /// An allocation on this TURN server ("host:port", resolved here, off the online thread);
    /// [`WorkerEvent::Allocated`].
    Allocate {
        server: String,
        username: String,
        password: String,
    },
    /// The peer's relayed address on a channel; [`WorkerEvent::Bound`].
    Bind(SocketAddr),
    /// Punches toward these for this long (replacing any running).
    Punch(Vec<SocketAddr>, Duration),
    Stop,
}

/// Names the command only: an allocation's credentials are never printed.
impl std::fmt::Debug for Command {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Gather(_) => "Gather",
            Self::Allocate { .. } => "Allocate",
            Self::Bind(_) => "Bind",
            Self::Punch(..) => "Punch",
            Self::Stop => "Stop",
        })
    }
}

#[derive(Debug)]
pub enum WorkerEvent {
    /// The server-reflexive addresses the STUN servers saw (none when none answered).
    Gathered(Vec<SocketAddr>),
    /// The relayed address (and the reflexive one the TURN server saw), or none: refused or no answer.
    Allocated(Option<(SocketAddr, Option<SocketAddr>)>),
    /// The channel to the peer is bound (or not).
    Bound(bool),
}

/// What the worker's thread reads: commands, and the path's datagrams that are not QUIC.
#[derive(Debug)]
pub enum Message {
    Command(Command),
    Datagram(SocketAddr, Vec<u8>),
}

/// One request in flight.
struct Pending {
    to: SocketAddr,
    bytes: Vec<u8>,
    sent: usize,
    next: Instant,
    purpose: Purpose,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Purpose {
    Binding,
    Allocate,
    Refresh,
    ChannelBind(u16, SocketAddr),
}

struct Allocation {
    server: SocketAddr,
    username: String,
    password: String,
    credentials: Option<Credentials>,
    relayed: Option<SocketAddr>,
    refresh_at: Option<Instant>,
    channels: Vec<(u16, SocketAddr, Instant)>,
}

struct Worker {
    path: Arc<OnlinePath>,
    report: Box<dyn Fn(WorkerEvent) + Send>,
    pending: HashMap<Transaction, Pending>,
    gathered: Vec<SocketAddr>,
    gathering: bool,
    allocation: Option<Allocation>,
    punch: Vec<SocketAddr>,
    punch_started: Instant,
    punch_until: Instant,
    next_punch: Instant,
}

/// Starts the worker of `path`; what it finds goes to `report`. It ends on [`Command::Stop`] or when `inbox`'s
/// senders are gone, releasing its allocation first.
pub fn spawn(path: Arc<OnlinePath>, inbox: Receiver<Message>, report: Box<dyn Fn(WorkerEvent) + Send>) {
    let now = Instant::now();
    let worker = Worker {
        path,
        report,
        pending: HashMap::new(),
        gathered: Vec::new(),
        gathering: false,
        allocation: None,
        punch: Vec::new(),
        punch_started: now,
        punch_until: now,
        next_punch: now,
    };
    let _ = std::thread::Builder::new().name("szfriends-quic-path".into()).spawn(move || worker.run(inbox));
}

/// The sender the path's control datagrams and the owner's commands go through.
pub type Inbox = Sender<Message>;

impl Worker {
    fn run(mut self, inbox: Receiver<Message>) {
        loop {
            let wait = self.next_deadline().saturating_duration_since(Instant::now()).min(Duration::from_secs(1));
            match inbox.recv_timeout(wait) {
                Ok(Message::Command(Command::Stop)) | Err(RecvTimeoutError::Disconnected) => break,
                Ok(Message::Command(command)) => self.command(command),
                Ok(Message::Datagram(from, bytes)) => self.datagram(from, &bytes),
                Err(RecvTimeoutError::Timeout) => {}
            }
            self.timers();
        }
        self.release();
    }

    fn next_deadline(&self) -> Instant {
        let mut next = Instant::now() + Duration::from_secs(1);
        for pending in self.pending.values() {
            next = next.min(pending.next);
        }
        if !self.punch.is_empty() {
            next = next.min(self.next_punch);
        }
        if let Some(allocation) = &self.allocation {
            if let Some(at) = allocation.refresh_at {
                next = next.min(at);
            }
            for (_, _, at) in &allocation.channels {
                next = next.min(*at);
            }
        }
        next
    }

    fn request(&mut self, to: SocketAddr, bytes: Vec<u8>, transaction: Transaction, purpose: Purpose) {
        let _ = self.path.send(to, &bytes);
        let next = Instant::now() + RETRIES[0];
        self.pending.insert(transaction, Pending { to, bytes, sent: 1, next, purpose });
    }

    fn command(&mut self, command: Command) {
        match command {
            Command::Gather(servers) => {
                self.gathered.clear();
                self.pending.retain(|_, p| p.purpose != Purpose::Binding);
                self.gathering = !servers.is_empty();
                for server in servers {
                    let transaction = turn::transaction();
                    self.request(server, turn::binding_request(&transaction), transaction, Purpose::Binding);
                }
                if !self.gathering {
                    (self.report)(WorkerEvent::Gathered(Vec::new()));
                }
            }
            Command::Allocate { server, username, password } => {
                let Some(server) = self.resolve(&server) else {
                    (self.report)(WorkerEvent::Allocated(None));
                    return;
                };
                self.path.set_relay_server(server);
                self.allocation = Some(Allocation {
                    server,
                    username,
                    password,
                    credentials: None,
                    relayed: None,
                    refresh_at: None,
                    channels: Vec::new(),
                });
                let transaction = turn::transaction();
                self.request(server, turn::allocate(&transaction, None), transaction, Purpose::Allocate);
            }
            Command::Bind(peer) => self.bind(peer),
            Command::Punch(targets, length) => {
                let now = Instant::now();
                self.punch = targets;
                self.punch_started = now;
                self.punch_until = now + length;
                self.next_punch = now;
            }
            Command::Stop => {}
        }
    }

    /// The TURN server's address in a family this path's socket reaches (IPv4 first on a dual-stack one).
    fn resolve(&self, server: &str) -> Option<SocketAddr> {
        use std::net::ToSocketAddrs;
        let ipv6_only = self.path.local_address().is_ok_and(|a| a.is_ipv6() && !a.ip().is_unspecified());
        let mut addresses: Vec<SocketAddr> = server.to_socket_addrs().ok()?.collect();
        addresses.sort_by_key(SocketAddr::is_ipv6);
        let ipv4_only = self.path.local_address().is_ok_and(|a| a.is_ipv4());
        addresses.into_iter().find(|a| (!ipv4_only || a.is_ipv4()) && (!ipv6_only || a.is_ipv6()))
    }

    fn bind(&mut self, peer: SocketAddr) {
        let Some(allocation) = self.allocation.as_mut() else {
            (self.report)(WorkerEvent::Bound(false));
            return;
        };
        let Some(credentials) = allocation.credentials.clone() else {
            (self.report)(WorkerEvent::Bound(false));
            return;
        };
        let channel = allocation
            .channels
            .iter()
            .find(|(_, p, _)| *p == peer)
            .map(|(c, _, _)| *c)
            .unwrap_or(FIRST_CHANNEL + allocation.channels.len() as u16);
        let server = allocation.server;
        let transaction = turn::transaction();
        let bytes = turn::channel_bind(&transaction, channel, peer, &credentials);
        self.request(server, bytes, transaction, Purpose::ChannelBind(channel, peer));
    }

    fn datagram(&mut self, from: SocketAddr, bytes: &[u8]) {
        let Some(answer) = turn::parse(bytes) else { return };
        let Some(pending) = self.pending.get(&answer.transaction).filter(|p| p.to == from) else { return };
        let purpose = pending.purpose;
        self.pending.remove(&answer.transaction);
        match purpose {
            Purpose::Binding => {
                if let Some(mapped) = answer.mapped.filter(|_| answer.success()) {
                    if !self.gathered.contains(&mapped) {
                        self.gathered.push(mapped);
                    }
                }
                self.binding_done();
            }
            Purpose::Allocate => self.allocate_answer(&answer, bytes),
            Purpose::Refresh => {
                if answer.failure() && answer.error == 438 {
                    self.renew_nonce(&answer);
                    self.refresh(LIFETIME);
                }
            }
            Purpose::ChannelBind(channel, peer) => self.bind_answer(&answer, bytes, channel, peer),
        }
    }

    fn binding_done(&mut self) {
        if self.gathering && !self.pending.values().any(|p| p.purpose == Purpose::Binding) {
            self.gathering = false;
            (self.report)(WorkerEvent::Gathered(self.gathered.clone()));
        }
    }

    fn renew_nonce(&mut self, answer: &Answer) {
        let Some(allocation) = self.allocation.as_mut() else { return };
        let realm = answer.realm.clone().or_else(|| allocation.credentials.as_ref().map(|c| c.realm.clone()));
        if let (Some(realm), Some(nonce)) = (realm, answer.nonce.as_deref()) {
            allocation.credentials = Some(Credentials::new(&allocation.username, &allocation.password, &realm, nonce));
        }
    }

    fn allocate_answer(&mut self, answer: &Answer, bytes: &[u8]) {
        let Some(keyed) = self.allocation.as_ref().map(|a| a.credentials.is_some()) else { return };
        if answer.failure() && (answer.error == 401 || answer.error == 438) && answer.nonce.is_some() {
            // The first answer names the realm and nonce; a second 401 means the credentials were refused.
            if !(keyed && answer.error == 401) {
                self.renew_nonce(answer);
                let credentials = self.allocation.as_ref().and_then(|a| a.credentials.clone());
                if let (Some(credentials), Some(server)) = (credentials, self.allocation.as_ref().map(|a| a.server)) {
                    let transaction = turn::transaction();
                    let request = turn::allocate(&transaction, Some(&credentials));
                    self.request(server, request, transaction, Purpose::Allocate);
                    return;
                }
            }
        }
        let Some(allocation) = self.allocation.as_mut() else { return };
        let verified = allocation.credentials.as_ref().is_some_and(|c| answer.verified(bytes, c));
        match answer.relayed.filter(|_| answer.success() && verified) {
            Some(relayed) => {
                allocation.relayed = Some(relayed);
                let lifetime = u64::from(answer.lifetime.unwrap_or(LIFETIME).max(60));
                allocation.refresh_at = Some(Instant::now() + Duration::from_secs(lifetime * 3 / 4));
                (self.report)(WorkerEvent::Allocated(Some((relayed, answer.mapped))));
            }
            None => {
                self.allocation = None;
                (self.report)(WorkerEvent::Allocated(None));
            }
        }
    }

    fn bind_answer(&mut self, answer: &Answer, bytes: &[u8], channel: u16, peer: SocketAddr) {
        let Some(allocation) = self.allocation.as_mut() else { return };
        if answer.failure() && answer.error == 438 {
            self.renew_nonce(answer);
            self.bind(peer);
            return;
        }
        let ok = answer.success() && allocation.credentials.as_ref().is_some_and(|c| answer.verified(bytes, c));
        if ok {
            let refresh = Instant::now() + CHANNEL_REFRESH;
            match allocation.channels.iter_mut().find(|(c, _, _)| *c == channel) {
                Some(entry) => entry.2 = refresh,
                None => {
                    allocation.channels.push((channel, peer, refresh));
                    self.path.bind_channel(peer, channel);
                    (self.report)(WorkerEvent::Bound(true));
                }
            }
        } else if !allocation.channels.iter().any(|(c, _, _)| *c == channel) {
            (self.report)(WorkerEvent::Bound(false));
        }
    }

    fn refresh(&mut self, lifetime: u32) {
        let Some(allocation) = self.allocation.as_mut() else { return };
        let Some(credentials) = allocation.credentials.clone() else { return };
        allocation.refresh_at =
            (lifetime > 0).then(|| Instant::now() + Duration::from_secs(u64::from(lifetime) * 3 / 4));
        let server = allocation.server;
        let transaction = turn::transaction();
        let bytes = turn::refresh(&transaction, lifetime, &credentials);
        self.request(server, bytes, transaction, Purpose::Refresh);
    }

    fn timers(&mut self) {
        let now = Instant::now();
        let due: Vec<Transaction> = self.pending.iter().filter(|(_, p)| p.next <= now).map(|(t, _)| *t).collect();
        for transaction in due {
            let Some(pending) = self.pending.get_mut(&transaction) else { continue };
            if pending.sent < RETRIES.len() {
                let _ = self.path.send(pending.to, &pending.bytes);
                pending.next = now + RETRIES[pending.sent];
                pending.sent += 1;
                continue;
            }
            let purpose = pending.purpose;
            self.pending.remove(&transaction);
            match purpose {
                Purpose::Binding => self.binding_done(),
                Purpose::Allocate => {
                    self.allocation = None;
                    (self.report)(WorkerEvent::Allocated(None));
                }
                Purpose::ChannelBind(channel, _) => {
                    let bound =
                        self.allocation.as_ref().is_some_and(|a| a.channels.iter().any(|(c, _, _)| *c == channel));
                    if !bound {
                        (self.report)(WorkerEvent::Bound(false));
                    }
                }
                Purpose::Refresh => {}
            }
        }
        if !self.punch.is_empty() && self.next_punch <= now {
            if now >= self.punch_until {
                self.punch.clear();
            } else {
                let punch = turn::punch();
                for target in &self.punch {
                    let _ = self.path.send(*target, &punch);
                }
                let gap = if now - self.punch_started < PUNCH_FAST_FOR { PUNCH_FAST } else { PUNCH_SLOW };
                self.next_punch = now + gap;
            }
        }
        let refresh_due = self.allocation.as_ref().and_then(|a| a.refresh_at).is_some_and(|at| at <= now);
        if refresh_due {
            self.refresh(LIFETIME);
        }
        let channels: Vec<SocketAddr> = self
            .allocation
            .as_ref()
            .map(|a| a.channels.iter().filter(|(_, _, at)| *at <= now).map(|(_, p, _)| *p).collect())
            .unwrap_or_default();
        for peer in channels {
            if let Some(entry) =
                self.allocation.as_mut().and_then(|a| a.channels.iter_mut().find(|(_, p, _)| *p == peer))
            {
                entry.2 = now + CHANNEL_REFRESH;
            }
            self.bind(peer);
        }
    }

    /// The allocation goes at once (lifetime 0), so the host's quota frees.
    fn release(&mut self) {
        let Some(allocation) = self.allocation.as_ref().filter(|a| a.relayed.is_some()) else { return };
        let Some(credentials) = allocation.credentials.clone() else { return };
        let transaction = turn::transaction();
        let _ = self.path.send(allocation.server, &turn::refresh(&transaction, 0, &credentials));
    }
}
