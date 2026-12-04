//! What a conversation or own device shows of its routes (ADR 0027 § 2, rule 7): the routes carrying it now, fastest
//! first, and whether a VPN (ours, theirs) stands on the path. Read by the views; evaluated afresh from the planner's
//! inputs, so it is true even between two evaluations of the pair.

use szfriends_core::routes::{evaluate, Work};
use szfriends_core::wire::RouteMethod;

pub(crate) use szfriends_core::routes::RouteVpn;

use super::State;

/// The routes a conversation or own device is carried by, and whose VPN stands on the path.
#[derive(Clone, Debug, Default, PartialEq)]
pub(crate) struct RouteView {
    /// The routes carrying it now (the session and its lanes), fastest first; empty when nothing does.
    pub carried: Vec<RouteMethod>,
    /// Whose VPN is on: absent when neither side's is, or nothing is known yet.
    pub vpn: Option<RouteVpn>,
}

impl State {
    /// `conversation_or_device`: a friend's conversation id, an own device's pair key (`dev-` and its key in hex) or
    /// the device key in hex.
    pub(crate) fn route_view(&self, conversation_or_device: &str) -> RouteView {
        let key = match conversation_or_device {
            key if super::routes::own_device(key).is_some() => key.to_owned(),
            hex if hex.len() == 64 => match super::unhex(hex).and_then(|d| <[u8; 32]>::try_from(d).ok()) {
                Some(device) if self.is_own_device(&device) => super::routes::own_key(&device),
                _ => hex.to_owned(),
            },
            conversation => conversation.to_owned(),
        };
        let Some(context) = self.pair_context(&key) else { return RouteView::default() };
        let input = self.planner_input(&key, &context, Work::Idle, std::time::Instant::now());
        let plan = evaluate(&input);
        RouteView { carried: plan.carried, vpn: plan.vpn.filter(|v| v.ours || v.theirs) }
    }

    /// Another of the person's own devices, by its key.
    pub(crate) fn route_view_for_device(&self, device: &[u8; 32]) -> RouteView {
        self.route_view(&super::routes::own_key(device))
    }
}
