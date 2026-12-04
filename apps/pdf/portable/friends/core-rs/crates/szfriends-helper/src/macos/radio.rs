//! The CoreBluetooth radio (bluetooth.m) as the core's [`Radio`], and what it reports, for `macos::nearby`.

use serde_json::Value;
use szfriends_core::nearby::Permission;
use szfriends_helper_sys::macos::nearby::{self as glue, kind, Authorization};

use super::nearby::{hex_decode, lock, Shared};
use crate::nearby::bluetooth::Radio;
use crate::nearby::radio::{Power, RadioEvent, RadioReports};
use crate::nearby::stream::LinkStream;
use std::sync::Arc;

impl Shared {
    pub(super) fn radio_report(&self, kind: i32, id: u64, text: &str, json: Value) {
        let Some(reports) = self.radio() else {
            if matches!(kind, kind::BT_ACCEPTED) {
                let mut stream = self.stream(id);
                (stream.outgoing)(None);
            }
            return;
        };
        let event = match kind {
            kind::BT_POWER => RadioEvent::Power(match id {
                1 => Power::On,
                2 => Power::Off,
                3 => Power::Unauthorized,
                4 => Power::Unsupported,
                _ => Power::Unknown,
            }),
            kind::BT_DISCOVERED => RadioEvent::Discovered { peripheral: text.to_owned(), public: id == 1 },
            kind::BT_READ => RadioEvent::Read {
                peripheral: json["peripheral"].as_str().unwrap_or_default().to_owned(),
                value: json["value"].as_str().and_then(hex_decode),
                public_value: json["public"].as_str().and_then(hex_decode),
            },
            kind::BT_PUBLISHED => RadioEvent::Published { psm: u16::try_from(id).unwrap_or(0), public: text == "1" },
            kind::BT_ACCEPTED => RadioEvent::Accepted {
                stream: LinkStream::Platform(self.stream(id)),
                public: json["public"].as_bool().unwrap_or(false),
                peer: json["peer"].as_str().filter(|p| !p.is_empty()).map(str::to_owned),
            },
            kind::BT_OPENED => {
                let stream = text.parse::<u64>().ok().filter(|s| *s != 0).map(|s| LinkStream::Platform(self.stream(s)));
                return reports.opened(id, stream);
            }
            _ => return,
        };
        reports.report(event);
    }
}

/// The CoreBluetooth radio (bluetooth.m).
pub(super) struct MacRadio {
    pub(super) shared: Arc<Shared>,
}

impl Radio for MacRadio {
    fn permission(&self) -> Permission {
        match glue::bt_authorization() {
            Authorization::Allowed => Permission::Allowed,
            Authorization::Denied | Authorization::Restricted => Permission::Denied,
            Authorization::NotDetermined => Permission::NotDetermined,
        }
    }

    fn power_up(&mut self, reports: RadioReports) {
        *lock(&self.shared.radio) = Some(reports);
        glue::bt_power_up();
    }

    fn power_down(&mut self) {
        glue::bt_power_down();
        *lock(&self.shared.radio) = None;
    }

    fn start_scanning(&mut self) {
        glue::bt_scan(true);
    }

    fn stop_scanning(&mut self) {
        glue::bt_scan(false);
    }

    fn advertise(&mut self, presence: &[u8], public: Option<&[u8]>) {
        glue::bt_advertise(presence, public);
    }

    fn stop_advertising(&mut self) {
        glue::bt_stop_advertising();
    }

    fn publish_channel(&mut self, public: bool) {
        glue::bt_publish(public);
    }

    fn unpublish_channel(&mut self, psm: u16) {
        glue::bt_unpublish(psm);
    }

    fn read_presence(&mut self, peripheral: &str, public: bool) {
        glue::bt_read(peripheral, public);
    }

    fn open_channel(&mut self, peripheral: &str, psm: u16, dial: u64) {
        glue::bt_open(peripheral, psm, dial);
    }
}
