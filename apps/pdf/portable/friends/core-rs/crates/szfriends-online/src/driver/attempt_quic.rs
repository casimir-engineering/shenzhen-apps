//! One attempt's QUIC paths (ADR 0028 § 2, stage 2b), beside its data channels and under the same order.
//!
//! - Only toward a friend whose Hello said `QUIC`. The offerer opens a direct path once IK message 2 authenticated
//!   the friend (and again whenever the order opens direct), gathers its candidates on the path's own socket (host,
//!   the STUN servers' mappings, ports predicted from two mappings) and sends them in a QuicOffer; the answerer opens
//!   its own on that offer and answers with a QuicAnswer. Then both punch toward the other's candidates, the client
//!   dials them all and the server waits, each pinning the other's certificate from the signalling.
//! - The relay, QUIC relay to relay through the TURN server: `attempt_quic_relay.rs`.
//! - At equal rank a QUIC path wins over a data channel (`attempt_quic_beside.rs`): a data channel's stream waits
//!   while a QUIC path of its kind may connect, its failure is told to the order only if that path fails too, and it
//!   closes once a QUIC path carries. The order hears of a QUIC path once it carries the session, and when that ends.
//! - The client is the phone when exactly one side is one (only a QUIC client moves), the offerer otherwise. After a
//!   network change a client that carries moves its socket and sends its new candidates (the update flag); the
//!   server punches toward them. A server whose address went away lets its connection end, and the session resumes.

use std::net::{IpAddr, SocketAddr};
use std::sync::{mpsc, Arc};
use std::time::Duration;

use szfriends_quic::online::{Control, Events, OnlinePath, PathEvent};
use szfriends_quic::{Fingerprint, PathKind};

use super::attempt::Attempt;
use super::{Ctx, Input, Output};
use crate::quic::worker::{self, Command, Message, WorkerEvent};
use crate::quic::QuicInput;
use crate::signal::items::{self, quic_flags, quic_versions, tag, Item, ItemType};
use crate::transport::candidate::{classify_address, AddressClass};
use crate::transport::{log_line, ChannelStream, Kind, Role, Route, Technique};

#[path = "attempt_quic_beside.rs"]
mod beside;
#[path = "attempt_quic_relay.rs"]
mod relay;

/// How long a direct path's client dials (and its server waits), and a relayed one's.
const CONNECT_WITHIN: Duration = Duration::from_secs(12);
const RELAY_WITHIN: Duration = Duration::from_secs(10);
/// How long a data channel's stream waits for a QUIC path of its kind.
const HOLD: f64 = 4.0;
/// A path that has not started dialling or serving within this (no answer, no allocation, no channel) fails.
const START_WITHIN: f64 = 15.0;
/// A server punches toward a moved client's new candidates this long.
const UPDATE_PUNCH: Duration = Duration::from_secs(5);
/// Ports predicted past the second mapping when two STUN servers saw different ones.
const PREDICTED: i32 = 3;

#[derive(Debug, Default)]
pub(super) struct QuicState {
    paths: Vec<QuicPath>,
    held: Option<Held>,
    /// The friend's relayed address (and certificate and flags) that came before our own relay path.
    peer_relay: Option<(Fingerprint, u8, SocketAddr)>,
    /// Offerer: the first direct path opened (once the friend's Hello said QUIC).
    started: bool,
    /// The last path of this kind (direct, relay) failed and none is pending: data channels go on without waiting.
    given_up: [bool; 2],
    /// A data channel of this kind failed while a QUIC path of its kind was pending: the order hears of it only if
    /// that path fails too.
    deferred: [bool; 2],
}

#[derive(Debug)]
struct QuicPath {
    id: u64,
    number: u8,
    kind: Kind,
    path: Arc<OnlinePath>,
    inbox: worker::Inbox,
    client: bool,
    remote: Vec<(Technique, SocketAddr)>,
    remote_fingerprint: Option<Fingerprint>,
    remote_phone: bool,
    /// Our candidates (or relayed address) went to the friend.
    sent: bool,
    /// Dialling or serving.
    started: bool,
    /// The next gathering is a moved client's: its candidates go with the update flag.
    update: bool,
    relayed: Option<SocketAddr>,
    bound: bool,
    carries: bool,
    /// When a path that has not started fails.
    deadline: f64,
}

#[derive(Debug)]
struct Held {
    number: u8,
    kind: Kind,
    stream: ChannelStream,
    route: Route,
    until: f64,
}

fn slot(kind: Kind) -> usize {
    usize::from(kind == Kind::Relay)
}

fn name(kind: Kind) -> &'static str {
    ["direct", "relay"][slot(kind)]
}

impl Attempt {
    /// The Hello's `QUIC` for this side.
    pub(super) fn quic_version(&self, ctx: &Ctx<'_>) -> u8 {
        if ctx.context.quic.enabled {
            quic_versions::V1
        } else {
            0
        }
    }

    pub(super) fn quic_peer(&self, ctx: &Ctx<'_>) -> bool {
        ctx.context.quic.enabled && self.session.as_ref().is_some_and(|s| s.remote_quic & quic_versions::V1 != 0)
    }

    /// After every input: the offerer's first direct path, once the friend's Hello said QUIC.
    pub(super) fn quic_poll(&mut self, ctx: &mut Ctx<'_>) {
        if self.ended || self.quic.started || self.role != Role::Offerer || !self.answered || !self.quic_peer(ctx) {
            return;
        }
        self.quic.started = true;
        if !ctx.context.direct_paths_blocked() && self.order.direct_trying() {
            if let Some(number) = self.take_number() {
                self.quic_open(ctx, Kind::Direct, number);
            }
        }
    }

    /// The order opens direct again (a retry, a network change): a new direct path beside the data channel.
    pub(super) fn quic_open_direct(&mut self, ctx: &mut Ctx<'_>) {
        if self.role != Role::Offerer || !self.quic.started || ctx.context.direct_paths_blocked() {
            return;
        }
        if self.quic.paths.iter().any(|p| p.kind == Kind::Direct && p.carries) {
            return;
        }
        self.quic_close(Kind::Direct);
        if let Some(number) = self.take_number() {
            self.quic_open(ctx, Kind::Direct, number);
        }
    }

    /// The order closes a kind: a direct path that does not carry, any relay path.
    pub(super) fn quic_close(&mut self, kind: Kind) {
        while let Some(index) =
            self.quic.paths.iter().position(|p| p.kind == kind && (kind == Kind::Relay || !p.carries))
        {
            self.quic_remove(index);
        }
    }

    pub(super) fn quic_close_all(&mut self) {
        while !self.quic.paths.is_empty() {
            self.quic_remove(0);
        }
        if let Some(held) = self.quic.held.take() {
            held.stream.writer.close();
        }
    }

    fn quic_remove(&mut self, index: usize) {
        let path = self.quic.paths.remove(index);
        let _ = path.inbox.send(Message::Command(Command::Stop));
        path.path.close();
    }

    pub(super) fn quic_open(&mut self, ctx: &mut Ctx<'_>, kind: Kind, number: u8) -> bool {
        let id = ctx.context.next_connection_id();
        let (inbox, receiver) = mpsc::channel::<Message>();
        let datagrams = inbox.clone();
        let control: Control = Arc::new(move |from, bytes: &[u8]| {
            let _ = datagrams.send(Message::Datagram(from, bytes.to_vec()));
        });
        let sink = ctx.context.inbox.clone();
        let events: Events = Arc::new(move |event| sink(Input::Quic(id, QuicInput::Path(event))));
        let path_kind = if kind == Kind::Relay { PathKind::Relay } else { PathKind::Internet };
        let any4 = SocketAddr::from(([0, 0, 0, 0], 0));
        let bind = if ctx.context.loopback_only {
            SocketAddr::from(([127, 0, 0, 1], 0))
        } else {
            "[::]:0".parse().unwrap_or(any4)
        };
        let opened = OnlinePath::open(path_kind, bind, control.clone(), events.clone())
            .or_else(|_| OnlinePath::open(path_kind, any4, control, events));
        let Ok(path) = opened else {
            log_line(&format!("online: attempt {} could not open a QUIC {} path", self.id, name(kind)));
            return false;
        };
        let path = Arc::new(path);
        let sink = ctx.context.inbox.clone();
        worker::spawn(path.clone(), receiver, Box::new(move |event| sink(Input::Quic(id, QuicInput::Worker(event)))));
        ctx.context.connections.insert(id, (self.id, number));
        self.quic.given_up[slot(kind)] = false;
        self.quic.paths.push(QuicPath {
            id,
            number,
            kind,
            path,
            inbox,
            client: false,
            remote: Vec::new(),
            remote_fingerprint: None,
            remote_phone: false,
            sent: false,
            started: false,
            update: false,
            relayed: None,
            bound: false,
            carries: false,
            deadline: ctx.context.now() + START_WITHIN,
        });
        if kind == Kind::Direct {
            let servers = [ctx.context.stun_primary, ctx.context.stun_secondary].into_iter().flatten().collect();
            self.quic_command(id, Command::Gather(servers));
        }
        log_line(&format!("online: attempt {} opens a QUIC {} path", self.id, name(kind)));
        true
    }

    pub(super) fn quic_command(&self, id: u64, command: Command) {
        if let Some(path) = self.quic.paths.iter().find(|p| p.id == id) {
            let _ = path.inbox.send(Message::Command(command));
        }
    }

    fn quic_index(&self, id: u64) -> Option<usize> {
        self.quic.paths.iter().position(|p| p.id == id)
    }

    fn quic_send(&mut self, ctx: &Ctx<'_>, index: usize, endpoints: Vec<(u8, String)>) {
        let Ok(fingerprint) = szfriends_quic::local_fingerprint() else { return };
        let path = &mut self.quic.paths[index];
        let flags = if ctx.context.quic.phone { quic_flags::PHONE } else { 0 }
            | if path.update { quic_flags::UPDATE } else { 0 };
        let item =
            Item::quic(self.role == Role::Offerer, path.number, path.kind as u8, &fingerprint, &endpoints, flags);
        path.sent = true;
        path.update = false;
        self.send_items(vec![item]);
    }

    // --- What the friend sends ----------------------------------------------------------------------------------

    /// A QuicOffer or QuicAnswer from the friend (authenticated: it came through the signalling session).
    pub(super) fn quic_item(&mut self, ctx: &mut Ctx<'_>, item: &Item) {
        let offer = item.kind == ItemType::QuicOffer;
        // An offer is the offerer's to send, an answer the answerer's; QUIC only where both sides take it.
        if !self.quic_peer(ctx) || offer != (self.role == Role::Answerer) {
            return;
        }
        let Some(kind) = Kind::from_byte(item.byte(tag::KIND)).filter(|k| *k != Kind::ProbeHandover) else { return };
        let Some(fingerprint) = item.data(tag::FINGERPRINT).and_then(|f| Fingerprint::try_from(f).ok()) else { return };
        let flags = item.byte(tag::QUIC_FLAGS);
        let remote = self.quic_remote(ctx, item, kind);
        if kind == Kind::Direct && ctx.context.direct_paths_blocked() {
            return;
        }
        if flags & quic_flags::UPDATE != 0 {
            self.quic_update(remote);
            return;
        }
        if kind == Kind::Relay {
            if let Some(&(_, relayed)) = remote.first() {
                self.quic_peer_relay(fingerprint, flags, relayed);
            }
            return;
        }
        let number = item.byte(tag::CONNECTION);
        let index = if offer {
            // The answerer's path for this offer; one that did not carry gives way to it.
            self.quic_close(Kind::Direct);
            if !self.quic_open(ctx, Kind::Direct, number) {
                return;
            }
            self.quic.paths.len() - 1
        } else {
            match self.quic.paths.iter().position(|p| p.kind == Kind::Direct && p.number == number && !p.started) {
                Some(index) => index,
                None => return,
            }
        };
        let path = &mut self.quic.paths[index];
        path.remote = remote;
        path.remote_fingerprint = Some(fingerprint);
        path.remote_phone = flags & quic_flags::PHONE != 0;
        self.quic_start(ctx, index);
    }

    /// The candidates of `item` this side may reach: loopback only in tests, never an unusable address.
    fn quic_remote(&self, ctx: &Ctx<'_>, item: &Item, kind: Kind) -> Vec<(Technique, SocketAddr)> {
        let Some(entries) = item.data(tag::ENDPOINTS).and_then(items::endpoints) else { return Vec::new() };
        let mut out: Vec<(Technique, SocketAddr)> = Vec::new();
        for (technique, text) in entries {
            let Ok(address) = text.parse::<SocketAddr>() else { continue };
            let allowed = match classify_address(address.ip()) {
                AddressClass::Loopback => ctx.context.loopback_only,
                AddressClass::Unusable => false,
                _ => address.port() != 0,
            };
            let technique = Technique::from_byte(technique).unwrap_or(Technique::None);
            if allowed
                && (kind == Kind::Relay) == (technique == Technique::Relay)
                && !out.iter().any(|(_, a)| *a == address)
            {
                out.push((technique, address));
            }
        }
        out
    }

    /// The friend moved: a server punches toward where its client is now (the client's next datagram from there
    /// moves the connection); a client whose server moved lets its connection end.
    fn quic_update(&mut self, remote: Vec<(Technique, SocketAddr)>) {
        let Some(path) = self.quic.paths.iter_mut().find(|p| p.kind == Kind::Direct && p.carries && !p.client) else {
            return;
        };
        let targets = remote.iter().map(|(_, a)| *a).collect();
        path.remote = remote;
        let _ = path.inbox.send(Message::Command(Command::Punch(targets, UPDATE_PUNCH)));
        log_line(&format!("online: attempt {} punches toward its friend's new QUIC candidates", self.id));
    }

    // --- What a path reports --------------------------------------------------------------------------------------

    pub(super) fn quic_input(&mut self, ctx: &mut Ctx<'_>, id: u64, input: QuicInput) {
        let Some(index) = self.quic_index(id).filter(|_| !self.ended) else { return };
        match input {
            QuicInput::Worker(WorkerEvent::Gathered(mapped)) => self.quic_gathered(ctx, index, mapped),
            QuicInput::Worker(WorkerEvent::Allocated(Some((relayed, _)))) => {
                let path = &mut self.quic.paths[index];
                path.relayed = Some(relayed);
                if let Some(&(_, peer)) = path.remote.first() {
                    let _ = path.inbox.send(Message::Command(Command::Bind(peer)));
                }
                let endpoint = (Technique::Relay as u8, relayed.to_string());
                self.quic_send(ctx, index, vec![endpoint]);
            }
            QuicInput::Worker(WorkerEvent::Bound(true)) => {
                self.quic.paths[index].bound = true;
                self.quic_start(ctx, index);
            }
            QuicInput::Worker(WorkerEvent::Allocated(None) | WorkerEvent::Bound(false))
            | QuicInput::Path(PathEvent::Failed) => self.quic_failed(ctx, index),
            QuicInput::Path(PathEvent::Stream(stream)) => self.quic_stream(ctx, index, stream),
            QuicInput::Path(PathEvent::Closed) => self.quic_closed(ctx, index),
            QuicInput::Path(PathEvent::PeerMoved) => {
                log_line(&format!("online: attempt {}: the friend moved and its QUIC connection followed", self.id));
            }
        }
    }

    /// This side's candidates: its host addresses, the STUN servers' mappings, and ports predicted from two of them.
    fn quic_gathered(&mut self, ctx: &mut Ctx<'_>, index: usize, mapped: Vec<SocketAddr>) {
        let Ok(local) = self.quic.paths[index].path.local_address() else { return self.quic_failed(ctx, index) };
        let mut endpoints: Vec<(Technique, SocketAddr)> = Vec::new();
        let hosts: Vec<IpAddr> = if ctx.context.loopback_only {
            vec![IpAddr::from([127, 0, 0, 1])]
        } else {
            crate::nat::endpoint::own_addresses().into_iter().filter(|ip| local.is_ipv6() || ip.is_ipv4()).collect()
        };
        for ip in hosts {
            let technique = if ip.is_ipv6() { Technique::HostIpv6 } else { Technique::HostPrivate };
            endpoints.push((technique, SocketAddr::new(ip, local.port())));
        }
        for address in &mapped {
            endpoints.push((Technique::ServerReflexive, *address));
        }
        if let [first, second] = mapped.as_slice() {
            let step = i32::from(second.port()) - i32::from(first.port());
            if first.ip() == second.ip() && step != 0 && step.abs() < 64 {
                for k in 1..=PREDICTED {
                    if let Ok(port) = u16::try_from(i32::from(second.port()) + step * k) {
                        endpoints.push((Technique::PredictedPort, SocketAddr::new(second.ip(), port)));
                    }
                }
            }
        }
        let mut sent: Vec<(u8, String)> = Vec::new();
        for (technique, address) in endpoints {
            let text = address.to_string();
            if !sent.iter().any(|(_, t)| *t == text) {
                self.order.note_technique_tried(technique);
                sent.push((technique as u8, text));
            }
        }
        let started = self.quic.paths[index].started;
        self.quic_send(ctx, index, sent);
        if !started {
            self.quic_start(ctx, index);
        }
    }

    /// Dial or serve, once both sides' candidates (or the relay's channel) and the friend's certificate are known.
    fn quic_start(&mut self, ctx: &mut Ctx<'_>, index: usize) {
        let role = self.role;
        let path = &mut self.quic.paths[index];
        let relay = path.kind == Kind::Relay;
        let ready = path.sent && !path.remote.is_empty() && (!relay || path.bound);
        let Some(fingerprint) = path.remote_fingerprint.filter(|_| ready && !path.started) else { return };
        path.client = match (ctx.context.quic.phone, path.remote_phone) {
            (true, false) => true,
            (false, true) => false,
            _ => role == Role::Offerer,
        };
        path.started = true;
        path.deadline = f64::INFINITY;
        let targets: Vec<SocketAddr> = path.remote.iter().map(|(_, a)| *a).collect();
        let within = if relay { RELAY_WITHIN } else { CONNECT_WITHIN };
        if !relay {
            let _ = path.inbox.send(Message::Command(Command::Punch(targets.clone(), within)));
        }
        let started = if path.client {
            path.path.dial(&targets, fingerprint, within)
        } else {
            path.path.serve(fingerprint, within)
        };
        log_line(&format!(
            "online: attempt {} QUIC {} path {}s, {} candidate(s)",
            self.id,
            name(path.kind),
            if path.client { "dial" } else { "serve" },
            targets.len()
        ));
        if started.is_err() {
            self.quic_failed(ctx, index);
        }
    }

    pub(super) fn quic_failed(&mut self, ctx: &mut Ctx<'_>, index: usize) {
        let kind = self.quic.paths[index].kind;
        log_line(&format!("online: attempt {}: its QUIC {} path did not connect", self.id, name(kind)));
        self.quic_remove(index);
        if !self.quic.paths.iter().any(|p| p.kind == kind) {
            self.quic.given_up[slot(kind)] = true;
            if self.quic.held.as_ref().is_some_and(|h| h.kind == kind) {
                self.quic_release(ctx);
            }
            if std::mem::take(&mut self.quic.deferred[slot(kind)]) {
                let (now, random) = (ctx.context.now(), ctx.context.random());
                let actions = self.order.connection_failed(kind, now, random);
                self.perform(ctx, actions);
            }
        }
    }

    /// The session's stream on a QUIC path: it carries, unless a data channel of its kind already does.
    fn quic_stream(&mut self, ctx: &mut Ctx<'_>, index: usize, stream: szfriends_quic::QuicStream) {
        let kind = self.quic.paths[index].kind;
        let current = if kind == Kind::Relay { self.relay } else { self.direct };
        if current.and_then(|n| self.slots.get(&n)).is_some_and(|s| s.open_streams > 0) {
            log_line(&format!("online: attempt {}: a data channel carries already; its QUIC path goes", self.id));
            drop(stream);
            self.quic_remove(index);
            return;
        }
        let route = self.quic_route(index);
        self.quic.paths[index].carries = true;
        self.quic.deferred[slot(kind)] = false;
        if let Some(held) = self.quic.held.take_if(|h| h.kind == kind) {
            held.stream.writer.close();
        }
        // The data channel of this kind is no longer needed: forgotten first, so its end reports nothing.
        self.close_slot(current);
        self.connected = true;
        let initiator = self.role == Role::Offerer;
        ctx.out.push(Output::QuicStream { attempt: self.id, friend: self.peer(), stream, route, initiator });
        log_line(&format!(
            "online: attempt {} carries the session over QUIC on a {} path (technique {})",
            self.id,
            name(kind),
            route.technique as u8
        ));
        let (now, random) = (ctx.context.now(), ctx.context.random());
        let actions = self.order.stream_opened(kind, route, now, random);
        self.perform(ctx, actions);
    }

    fn quic_route(&self, index: usize) -> Route {
        let path = &self.quic.paths[index];
        if path.kind == Kind::Relay {
            return Route { technique: Technique::Relay, ipv6: false };
        }
        let Some((remote, _)) = path.path.connection_addresses() else { return Route::NONE };
        let technique = path.remote.iter().find(|(_, a)| *a == remote).map_or(Technique::PeerReflexive, |(t, _)| *t);
        Route { technique, ipv6: remote.is_ipv6() }
    }

    fn quic_closed(&mut self, ctx: &mut Ctx<'_>, index: usize) {
        let (kind, carried) = (self.quic.paths[index].kind, self.quic.paths[index].carries);
        log_line(&format!("online: attempt {}: its QUIC {} connection ended", self.id, name(kind)));
        self.quic_remove(index);
        if carried {
            let actions = self.order.stream_closed(kind);
            self.perform(ctx, actions);
        }
    }
}
