//! The QUIC paths of an attempt beside its data channels (`attempt_quic.rs`): a data channel's stream waits while a
//! QUIC path of its kind may still carry (until that path fails, or the friend says it has none), a data channel's
//! failure waits for that path's outcome, and what a network change does to a QUIC connection.

use super::{name, slot, Held, HOLD};
use crate::driver::attempt::Attempt;
use crate::driver::Ctx;
use crate::quic::worker::{Command, Message};
use crate::signal::items::{quic_flags, Item};
use crate::transport::{log_line, ChannelStream, Kind, Role, Route};

impl Attempt {
    /// A data channel's stream: on to the session now, or `None` while a QUIC path of its kind may still carry (it
    /// waits, at most [`HOLD`]) or when one carries already (it closes).
    pub(in crate::driver) fn quic_stream_ready(
        &mut self,
        ctx: &mut Ctx<'_>,
        number: u8,
        kind: Kind,
        stream: ChannelStream,
        route: Route,
    ) -> Option<(ChannelStream, Route)> {
        if self.quic.paths.iter().any(|p| p.kind == kind && p.carries) {
            self.close_slot(Some(number));
            stream.writer.close();
            return None;
        }
        let blocked = kind == Kind::Direct && ctx.context.direct_paths_blocked();
        let waits = self.quic_peer(ctx) && !blocked && !self.quic.given_up[slot(kind)] && kind != Kind::ProbeHandover;
        if !waits || self.quic.held.is_some() {
            return Some((stream, route));
        }
        let until = ctx.context.now() + HOLD;
        self.quic.held = Some(Held { number, kind, stream, route, until });
        None
    }

    /// A path that did not connect (its time ran out, every candidate failed, the friend has none): one kept around
    /// this side's VPN counts toward going through it, and the friend hears this side has no path (`tell`).
    pub(super) fn quic_failed(&mut self, ctx: &mut Ctx<'_>, index: usize) {
        self.quic_gone(ctx, index, true);
    }

    fn quic_gone(&mut self, ctx: &mut Ctx<'_>, index: usize, tell: bool) {
        let (kind, number) = (self.quic.paths[index].kind, self.quic.paths[index].number);
        log_line(&format!("online: attempt {}: its QUIC {} path did not connect", self.id, name(kind)));
        if tell && self.quic.paths[index].started && self.quic.paths[index].path.around().is_some() {
            szfriends_quic::online::note_around(false);
        }
        self.quic_remove(index);
        if tell {
            self.quic_send_none(ctx, kind, number);
        }
        if !self.quic.paths.iter().any(|p| p.kind == kind) {
            self.quic_give_up(ctx, kind);
            if std::mem::take(&mut self.quic.deferred[slot(kind)]) {
                let (now, random) = (ctx.context.now(), ctx.context.random());
                let actions = self.order.connection_failed(kind, now, random);
                self.perform(ctx, actions);
            }
        }
    }

    /// Tells the friend this side has no QUIC path for its connection `number` of `kind`; with none of that kind
    /// left here either, this side's data channel of that kind goes on at once too.
    pub(super) fn quic_send_none(&mut self, ctx: &mut Ctx<'_>, kind: Kind, number: u8) {
        if let Ok(fingerprint) = szfriends_quic::local_fingerprint() {
            let offer = self.role == Role::Offerer;
            self.send_items(vec![Item::quic(offer, number, kind as u8, &fingerprint, &[], quic_flags::NONE)]);
        }
        if !self.quic.paths.iter().any(|p| p.kind == kind) {
            self.quic_give_up(ctx, kind);
        }
    }

    /// No QUIC path of `kind` will carry: a data channel held for one goes on.
    fn quic_give_up(&mut self, ctx: &mut Ctx<'_>, kind: Kind) {
        self.quic.given_up[slot(kind)] = true;
        if self.quic.held.as_ref().is_some_and(|h| h.kind == kind) {
            self.quic_release(ctx);
        }
    }

    /// The friend has no QUIC path for its connection `number` of `kind`: ours goes (a relay's numbers differ by side,
    /// so any relay path that does not carry), and a data channel held for it goes on at once.
    pub(super) fn quic_friend_has_none(&mut self, ctx: &mut Ctx<'_>, kind: Kind, number: u8) {
        log_line(&format!("online: attempt {}: the friend has no QUIC {} path", self.id, name(kind)));
        let ours = |p: &super::QuicPath| p.kind == kind && !p.carries && (kind == Kind::Relay || p.number == number);
        match self.quic.paths.iter().position(ours) {
            Some(index) => self.quic_gone(ctx, index, false),
            None if !self.quic.paths.iter().any(|p| p.kind == kind) => self.quic_give_up(ctx, kind),
            None => {}
        }
    }

    pub(super) fn quic_release(&mut self, ctx: &mut Ctx<'_>) {
        let Some(held) = self.quic.held.take() else { return };
        let current = [self.direct, self.relay].contains(&Some(held.number));
        if current && !self.ended {
            self.deliver_stream(ctx, held.number, held.kind, held.stream, held.route);
        } else {
            held.stream.writer.close();
        }
    }

    pub(in crate::driver) fn quic_deadline(&self) -> f64 {
        let paths = self.quic.paths.iter().map(|p| p.deadline).fold(f64::INFINITY, f64::min);
        self.quic.held.as_ref().map_or(paths, |h| h.until.min(paths))
    }

    pub(in crate::driver) fn quic_timers(&mut self, ctx: &mut Ctx<'_>) {
        let now = ctx.context.now();
        while let Some(index) = self.quic.paths.iter().position(|p| p.deadline <= now) {
            self.quic_failed(ctx, index);
        }
        if self.quic.held.as_ref().is_some_and(|h| h.until <= now) {
            self.quic_release(ctx);
        }
    }

    // --- Network changes --------------------------------------------------------------------------------------------

    /// A client that carries moves to a new socket and sends its new candidates; a server whose address went away
    /// lets its connection end (the session resumes on the next attempt).
    pub(in crate::driver) fn quic_network_changed(&mut self, ctx: &mut Ctx<'_>) {
        let own = if ctx.context.loopback_only { Vec::new() } else { crate::nat::endpoint::own_addresses() };
        let mut index = 0;
        while index < self.quic.paths.len() {
            let path = &mut self.quic.paths[index];
            if !path.carries || path.kind != Kind::Direct {
                index += 1;
                continue;
            }
            if path.client {
                if path.path.rebind().is_ok() {
                    path.update = true;
                    let servers =
                        [ctx.context.stun_primary, ctx.context.stun_secondary].into_iter().flatten().collect();
                    let _ = path.inbox.send(Message::Command(Command::Gather(servers)));
                    log_line(&format!("online: attempt {} moves its QUIC connection to a new socket", self.id));
                }
                index += 1;
                continue;
            }
            let local = path.path.connection_addresses().and_then(|(_, local)| local);
            let around = szfriends_quic::online::host_addresses(path.path.around(), true);
            // Gone: no longer this computer's at all (a deprecated IPv6 privacy address still carries the connection).
            let gone = local
                .filter(|ip| !ctx.context.loopback_only && !ip.is_unspecified())
                .filter(|ip| !own.contains(ip) && !around.contains(ip) && !crate::nat::endpoint::still_assigned(*ip));
            if let Some(ip) = gone {
                let family = if ip.is_ipv6() { "IPv6" } else { "IPv4" };
                log_line(&format!(
                    "online: attempt {}: this side's {family} address on its QUIC path is gone",
                    self.id
                ));
                self.quic_closed(ctx, index);
                continue;
            }
            index += 1;
        }
    }

    /// A data channel of `kind` failed while a QUIC path of its kind may still connect (the friend closes its data
    /// channel once QUIC carries on its side, a moment before ours does): `true` when the order hears of it later.
    pub(in crate::driver) fn quic_defers_failure(&mut self, kind: Kind) -> bool {
        let pending = self.quic.paths.iter().any(|p| p.kind == kind);
        if pending {
            self.quic.deferred[slot(kind)] = true;
        }
        pending
    }
}
