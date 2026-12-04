//! The QUIC paths of an attempt beside its data channels (`attempt_quic.rs`): a data channel's stream waits while a
//! QUIC path of its kind may still carry, a data channel's failure waits for that path's outcome, and what a network
//! change does to a QUIC connection.

use super::{slot, Held, HOLD};
use crate::driver::attempt::Attempt;
use crate::driver::Ctx;
use crate::quic::worker::{Command, Message};
use crate::transport::{log_line, ChannelStream, Kind, Route};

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
            let gone = !ctx.context.loopback_only && local.is_some_and(|ip| !ip.is_unspecified() && !own.contains(&ip));
            if gone {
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
