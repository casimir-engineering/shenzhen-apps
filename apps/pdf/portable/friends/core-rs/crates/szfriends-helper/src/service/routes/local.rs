//! This device's own STATUS (ADR 0027 § 1): what the phone's platform says (`nearby::platform_status`) or what a
//! desktop can read (`nearby::netinfo`), read at most once a second and at once after a network change; and at every
//! pass the Bluetooth adapter's state, whether the Friends host is checked in, the NAT class, port step and public
//! IPv4 address the online driver measured, and the owner's direct Wi-Fi rule. What
//! nobody can say stays out, and a reach nobody can say is counted as there (the planner reads a missing flag as
//! "no", so an unknown Internet or radio would block a route that works).

use std::time::{Duration, Instant};

use szfriends_core::nearby::Method;
use szfriends_core::presentation::AdapterState;
use szfriends_core::wire::status::{flag, vpn_flag, Status, Vpn};

use crate::nearby::platform_status::PlatformStatus;
use crate::service::State;

/// How often this device's status is read while nothing says the network changed.
const GATHER_EVERY: Duration = Duration::from_secs(1);
/// A move the phone's own status shows this soon after the system said the network changed is that same change,
/// which the system event handled already (the Friends host checked, the online driver gathering, the LAN restarted).
const SYSTEM_EVENT_COVERS: Duration = Duration::from_secs(3);

const PHONE: bool = cfg!(any(target_os = "android", target_os = "ios"));

impl State {
    /// Reads this device's status when due; a change of any field is an input change for every pair.
    pub(super) fn gather_local_status(&mut self, now: Instant) {
        let routes = &self.routes;
        let first = routes.gathered_at.is_none();
        if routes.network_dirty || routes.gathered_at.is_none_or(|at| now.duration_since(at) >= GATHER_EVERY) {
            self.routes.gathered_at = Some(now);
            self.routes.network_dirty = false;
            self.routes.platform = crate::nearby::platform::installed()
                .and_then(|platform| platform.route_status())
                .or_else(crate::nearby::netinfo::read)
                .unwrap_or_default();
        }
        let platform = self.routes.platform.clone();
        let checked_in = self.online.as_ref().is_some_and(|o| o.is_available());
        let set = |on: Option<bool>, bit: u32| if on == Some(true) { bit } else { 0 };
        let mut flags = set(platform.wifi, flag::WIFI)
            | set(platform.ethernet, flag::ETHERNET)
            | set(platform.validated.map(|v| v || checked_in).or(Some(true)), flag::INTERNET)
            | set(platform.metered, flag::METERED)
            | set(platform.cellular, flag::CELLULAR)
            | set(platform.low_power, flag::LOW_POWER)
            | set(platform.background, flag::BACKGROUND)
            | set(platform.charging, flag::CHARGING);
        let bluetooth = self.nearby.state_of(Method::Bluetooth);
        if !matches!(bluetooth, AdapterState::RadioOff | AdapterState::Denied | AdapterState::Unavailable) {
            flags |= flag::BT_ON | flag::BT_ADV;
            // A phone in the background has its scans held: the other side dials.
            if !(PHONE && platform.background == Some(true)) {
                flags |= flag::BT_SCAN;
                // A phone's own dial gets a 15 ms connection interval, a computer's 30 ms: the phone dials lanes.
                if PHONE {
                    flags |= flag::BT_DIALS;
                }
            }
        }
        if self.direct_wifi_capability() != 0 {
            flags |= flag::DIRECT_WIFI;
        }
        // The NAT as the online driver measured it on this network, and the address it was seen from (tags 7, 8).
        let (nat, public4) = self.online.as_ref().map(|o| o.nat()).unwrap_or_default();
        let status = Status {
            flags,
            nat,
            public4,
            vpn: self.around_vpn(&platform),
            battery: platform.battery,
            vpn_interfaces: platform.vpn_interfaces,
            ..Status::default()
        };
        // Whether this side goes around its VPN is no move: going through after two failures must not forget them.
        let bare = |vpn: Option<Vpn>| vpn.map(|v| Vpn { flags: v.flags & !vpn_flag::AROUND, ..v });
        let network_moved = platform.network != self.routes.network
            || (status.flags ^ self.routes.local.flags) & (flag::WIFI | flag::ETHERNET | flag::CELLULAR) != 0
            || bare(status.vpn) != bare(self.routes.local.vpn)
            || status.vpn_interfaces != self.routes.local.vpn_interfaces;
        if status != self.routes.local || network_moved {
            if network_moved {
                self.routes.network_generation += 1;
                #[cfg(feature = "quic")]
                szfriends_quic::online::forget_around_failures();
            }
            // A phone gets no network events (a desktop's come from the system): this status is how it learns its
            // network moved, and it does what a desktop does then. The Friends host connection is checked at once
            // and the online driver gathers again, so the Internet route comes back within seconds.
            let handled =
                self.routes.system_network_at.is_some_and(|at| now.saturating_duration_since(at) < SYSTEM_EVENT_COVERS);
            if network_moved && PHONE && !first && !handled {
                crate::log!("this phone's network changed: checking the Friends host and gathering again");
                if let Some(online) = &self.online {
                    online.network_changed();
                }
                self.restart_lan_after_network_move();
            }
            self.routes.local = status;
            self.routes.network = platform.network;
            self.routes.background = platform.background == Some(true);
            self.routes.events += 1;
        }
    }

    /// The VPN as STATUS says it, and what the QUIC paths do about it (ADR 0027 rule 6): around it on the physical
    /// interface where the platform says this app may bind it, until that failed twice since the planner's inputs
    /// changed; host addresses only from an interface that may offer them.
    fn around_vpn(&self, platform: &PlatformStatus) -> Option<Vpn> {
        #[cfg(feature = "quic")]
        {
            use szfriends_quic::online;
            let holders = &platform.route_holders;
            online::set_route_holders(holders[0].as_deref(), holders[1].as_deref());
            let bypassable = platform.vpn.is_some_and(|v| v.active() && v.has(vpn_flag::BYPASSABLE));
            let index = platform.around_index.filter(|_| bypassable);
            online::set_around_interface(index);
            let around = index.is_some() && online::around_failures() < 2;
            if around != self.routes.local.vpn.is_some_and(|v| v.has(vpn_flag::AROUND)) {
                crate::log!("direct QUIC paths {} this device's VPN", if around { "go around" } else { "go through" });
            }
            platform.vpn.map(|v| Vpn { flags: v.flags | if around { vpn_flag::AROUND } else { 0 }, ..v })
        }
        #[cfg(not(feature = "quic"))]
        {
            // Nothing here can bind an interface: nothing goes around.
            platform.vpn.map(|v| Vpn { flags: v.flags & !vpn_flag::BYPASSABLE, ..v })
        }
    }
}
