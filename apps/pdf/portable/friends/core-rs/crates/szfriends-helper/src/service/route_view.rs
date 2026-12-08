//! What a conversation or own device shows of its routes (ADR 0027 § 2, rule 7): the routes carrying it now, fastest
//! first, and whether a VPN (ours, theirs) stands on the path. Read by the views; evaluated afresh from the planner's
//! inputs, so it is true even between two evaluations of the pair. Which of those routes moved file bytes in the last
//! moments comes from the route meter (`meter.rs`): only those are drawn in their colours. Beside them, every link up
//! with the person or device (`live`): the carrying session's, its lanes', the sessions standing by with their other
//! devices; each carrying while file bytes or their acknowledgements crossed it in the last 2 s, idle otherwise. A dial
//! still running is never one of them, so attempts change nothing drawn.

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
    /// Every route a link is up on now, each once, and whether it carried file bytes or acknowledgements in the last
    /// 2 s (`transfer::meter::CARRYING_SECONDS`); in no particular order (the views put them in the route order).
    pub live: Vec<(RouteMethod, bool)>,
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
        let now = szfriends_core::session::monotonic_now().as_secs_f64();
        let moving = self.moving_by_paths(&sessions, now);
        let links = self.live_links(&key, context.head, context.own);
        let carrying = self.meter.borrow().carrying(&links, now);
        let mut live: Vec<(RouteMethod, bool)> = Vec::new();
        for (id, route) in &links {
            // An iroh session draws each of its paths by where it runs; any other link its route.
            let paths = self.path_routes(*id);
            let drawn = if paths.is_empty() { vec![(*route, carrying.contains(route))] } else { paths };
            for (route, carries) in drawn {
                match live.iter_mut().find(|(r, _)| *r == route) {
                    Some(entry) => entry.1 |= carries,
                    None => live.push((route, carries)),
                }
            }
        }
        RouteView { carried: plan.carried, vpn: plan.vpn.filter(|v| v.ours || v.theirs), moving, live }
    }

    /// The route meter's moving set, with an iroh session's route replaced by the paths of it that carry (when it
    /// moved file bytes and a path carried them).
    fn moving_by_paths(&self, sessions: &[u64], now: f64) -> szfriends_core::transfer::Moving {
        let meter = self.meter.borrow();
        let (iroh, other): (Vec<u64>, Vec<u64>) = sessions.iter().partition(|id| !self.path_routes(**id).is_empty());
        let mut moving = meter.moving(&other, now);
        let by_iroh = meter.moving(&iroh, now);
        if by_iroh.routes.is_empty() {
            return meter.moving(sessions, now);
        }
        let carrying: Vec<RouteMethod> =
            iroh.iter().flat_map(|id| self.path_routes(*id)).filter(|(_, c)| *c).map(|(r, _)| r).collect();
        let routes = if carrying.is_empty() { by_iroh.routes } else { carrying };
        for route in routes {
            if !moving.routes.contains(&route) {
                moving.routes.push(route);
            }
        }
        // The meter's order: the LAN, direct Wi-Fi, the Internet, Bluetooth, the relay.
        let order = [RouteMethod::Lan, RouteMethod::PeerToPeerWifi, RouteMethod::Internet, RouteMethod::Bluetooth];
        moving.routes.sort_by_key(|r| order.iter().position(|o| o == r).unwrap_or(order.len()));
        moving.sending |= by_iroh.sending;
        moving.receiving |= by_iroh.receiving;
        moving
    }

    /// Every link up now with a person (their conversation) or one of our devices (`own`), each with its route: the
    /// session carrying it (`head`), the live lanes of its group, and a person's sessions standing by with their other
    /// devices with those sessions' lanes. A dial still running, a lane being opened and a session not established
    /// yet are none of them.
    fn live_links(&self, key: &str, head: Option<u64>, own: bool) -> Vec<(u64, RouteMethod)> {
        let up = |id: &u64| self.sessions.map.get(id).filter(|s| s.channel.is_established() && !s.channel.is_closed());
        let mut firsts: Vec<u64> = head.into_iter().collect();
        if !own {
            firsts.extend(self.sessions.open_for(key).into_iter().filter(|id| Some(*id) != head));
        }
        let mut links: Vec<(u64, RouteMethod)> = Vec::new();
        for first in firsts {
            let lanes = self.sessions.groups.by_head.get(&first).into_iter().flat_map(|g| g.lanes.live());
            let ids = std::iter::once(first).chain(lanes.map(|(lane, ..)| lane).filter(|lane| *lane != first));
            for id in ids {
                if let Some(s) = up(&id).filter(|_| !links.iter().any(|(l, _)| *l == id)) {
                    // The route the meter counts it by.
                    links.push((id, s.meta.race_route(&s.channel)));
                }
            }
        }
        links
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

    /// Every live route as the views' facts name them.
    pub(crate) fn view_live(live: &[(RouteMethod, bool)]) -> Vec<szfriends_core::presentation::LiveRoute> {
        let view = |(method, carrying): &(RouteMethod, bool)| szfriends_core::presentation::LiveRoute {
            method: Self::view_route(*method),
            carrying: *carrying,
        };
        live.iter().map(view).collect()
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
