//! What the views show of a pair's routes (ADR 0027 rule 7, `SZFriendsNearbyService+RouteView.m`): the routes
//! carrying data now, the session's first, then its lanes', and whether a carried Internet or relay route goes through
//! this side's VPN or the other side's. A stub until the route planner lands: the live session's route and its group's
//! live lanes, and no VPN.

use szfriends_core::presentation::RouteVpn;
use szfriends_core::wire::RouteMethod;

use super::State;

/// `SZFriendsRouteView`.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RouteView {
    /// The session's route first, then its lanes', each once; empty without a live session.
    pub carried: Vec<RouteMethod>,
    /// None when no carried Internet or relay route goes through a VPN.
    pub vpn: Option<RouteVpn>,
}

impl State {
    /// A friend's conversation.
    pub(crate) fn route_view(&self, conversation_id: &str) -> RouteView {
        let Some(id) = self.sessions.live_for(conversation_id) else { return RouteView::default() };
        self.session_route_view(id, self.sessions.map[&id].channel.initiator_route())
    }

    /// Another of the person's own devices, by its key.
    pub(crate) fn route_view_for_device(&self, device: &[u8; 32]) -> RouteView {
        let Some(id) = self.own_device_live_link(device) else { return RouteView::default() };
        let session = &self.sessions.map[&id];
        self.session_route_view(id, session.meta.race_route(&session.channel))
    }

    fn session_route_view(&self, id: u64, route: RouteMethod) -> RouteView {
        let head = self.head_of(id);
        let mut carried = vec![route];
        if let Some(group) = self.sessions.groups.by_head.get(&head) {
            for (lane, _, route) in group.lanes.live() {
                if lane != id && lane != head && !carried.contains(&route) {
                    carried.push(route);
                }
            }
        }
        carried.retain(|r| *r != RouteMethod::None);
        RouteView { carried, vpn: None }
    }
}
