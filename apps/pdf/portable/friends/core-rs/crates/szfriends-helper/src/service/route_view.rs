//! What a conversation or own device shows of its routes (ADR 0027 § 2, rule 7): the routes carrying it now, fastest
//! first, and whether a VPN (ours, theirs) stands on the path. Read by the views; evaluated afresh from the planner's
//! inputs, so it is true even between two evaluations of the pair. Which of those routes moved file bytes in the last
//! moments comes from the route meter (`meter.rs`): only those are drawn in their colours.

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
    /// The routes that moved file bytes with them in the last moments (the route meter's), and which way.
    pub moving: szfriends_core::transfer::Moving,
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
        let sessions = self.sessions_of_pair(&key);
        let moving = self.meter.borrow().moving(&sessions, szfriends_core::session::monotonic_now().as_secs_f64());
        RouteView { carried: plan.carried, vpn: plan.vpn.filter(|v| v.ours || v.theirs), moving }
    }

    /// Every session with a person (their conversation) or one of our devices (`dev-` and its key), lanes included:
    /// a lane counts as its first session's.
    fn sessions_of_pair(&self, key: &str) -> Vec<u64> {
        let device = super::routes::own_device(key);
        let with = |s: &super::sessions::Session| match &device {
            Some(device) => s.channel.remote_identity() == Some(device),
            None => s.conversation.as_deref() == Some(key),
        };
        self.sessions
            .map
            .iter()
            .filter(|(id, s)| with(s) || self.sessions.map.get(&self.head_of(**id)).is_some_and(|head| with(head)))
            .map(|(id, _)| *id)
            .collect()
    }

    /// The route meter's moving set as the views' facts name the routes.
    pub(crate) fn view_moving(moving: &szfriends_core::transfer::Moving) -> szfriends_core::presentation::RouteMoving {
        szfriends_core::presentation::RouteMoving {
            methods: moving.routes.iter().map(|r| Self::view_route(*r)).collect(),
            sending: moving.sending,
            receiving: moving.receiving,
        }
    }

    /// Another of the person's own devices, by its key.
    pub(crate) fn route_view_for_device(&self, device: &[u8; 32]) -> RouteView {
        self.route_view(&super::routes::own_key(device))
    }
}
