//! An attempt's QUIC relay path (`attempt_quic.rs`): with the sid's relay credentials each side allocates on the TURN
//! server from its relay path, sends its relayed address, binds a channel to the friend's, and QUIC runs relay to relay.

use std::net::SocketAddr;

use szfriends_quic::Fingerprint;

use crate::driver::attempt::Attempt;
use crate::driver::Ctx;
use crate::quic::worker::{Command, Message};
use crate::signal::items::quic_flags;
use crate::transport::{Kind, RelayCredentials, Role, Technique};

/// "host:port" of a TURN URI ("turn:host[:port][?transport=udp]").
fn turn_server(uri: &str) -> Option<String> {
    let rest = uri.strip_prefix("turn:")?;
    let host_port = rest.split('?').next()?;
    let has_port = host_port
        .rsplit_once(':')
        .is_some_and(|(host, port)| port.parse::<u16>().is_ok() && (!host.contains(':') || host.ends_with(']')));
    Some(if has_port { host_port.to_owned() } else { format!("{host_port}:3478") })
}

impl Attempt {
    pub(super) fn quic_peer_relay(&mut self, fingerprint: Fingerprint, flags: u8, relayed: SocketAddr) {
        let Some(index) = self.quic.paths.iter().position(|p| p.kind == Kind::Relay && !p.started) else {
            self.quic.peer_relay = Some((fingerprint, flags, relayed));
            return;
        };
        let path = &mut self.quic.paths[index];
        path.remote = vec![(Technique::Relay, relayed)];
        path.remote_fingerprint = Some(fingerprint);
        path.remote_phone = flags & quic_flags::PHONE != 0;
        if path.relayed.is_some() {
            let _ = path.inbox.send(Message::Command(Command::Bind(relayed)));
        }
    }

    /// The sid's relay credentials: a relay path beside the data channel's, on its own allocation.
    pub(in crate::driver) fn quic_relay(&mut self, ctx: &mut Ctx<'_>, credentials: Option<&RelayCredentials>) {
        let Some(credentials) = credentials.filter(|_| !self.ended && self.quic_peer(ctx)) else { return };
        let Some(server) = turn_server(&credentials.turn_uri) else { return };
        if self.quic.paths.iter().any(|p| p.kind == Kind::Relay) {
            return;
        }
        let number = if self.role == Role::Offerer { self.take_number() } else { Some(0) };
        if !number.is_some_and(|number| self.quic_open(ctx, Kind::Relay, number)) {
            return;
        }
        let id = self.quic.paths[self.quic.paths.len() - 1].id;
        let (username, password) = (credentials.username.clone(), credentials.credential.clone());
        self.quic_command(id, Command::Allocate { server, username, password });
        if let Some((fingerprint, flags, relayed)) = self.quic.peer_relay.take() {
            self.quic_peer_relay(fingerprint, flags, relayed);
        }
    }
}
