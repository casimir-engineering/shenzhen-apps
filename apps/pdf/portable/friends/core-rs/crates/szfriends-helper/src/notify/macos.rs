//! macOS: the notification centre under the helper's bundle, as the Objective-C helper's SZFriendsNotifySystemPoster
//! posts (szfriends-helper-sys's notify.m). Never in a test home, which gets the [`super::FileSink`]; a helper that is
//! not inside a bundle has nothing to post under and posts nothing.

use super::{Notifier, Open, Permission, Request, Responder, Response};

#[derive(Debug)]
pub struct CenterNotifier;

impl CenterNotifier {
    /// None when this process has no bundle to post under.
    pub fn start(responder: Responder) -> Option<Self> {
        use szfriends_helper_sys::macos::notify;
        let on_response = Box::new(move |key: String, action: &str, text: Option<String>| {
            let response = match (action, text) {
                ("reply", Some(text)) if !text.is_empty() => Response::Reply { key, text },
                ("open", _) => Response::Open { key },
                _ => return,
            };
            responder(response);
        });
        // Settings reads the answer again each time it is built (at most every 5 s from the system).
        notify::start(on_response, Box::new(|| {})).then_some(Self)
    }
}

impl Notifier for CenterNotifier {
    fn post(&self, request: &Request) {
        szfriends_helper_sys::macos::notify::post(&request.to_json().to_string());
    }
    fn withdraw(&self, thread: &str) {
        szfriends_helper_sys::macos::notify::withdraw(thread);
    }
    fn permission(&self) -> Permission {
        match szfriends_helper_sys::macos::notify::permission() {
            2 => Permission::Granted,
            1 => Permission::Denied,
            _ => Permission::NotAsked,
        }
    }
    fn ask(&self) {
        szfriends_helper_sys::macos::notify::ask();
    }
    fn open(&self, open: &Open) {
        szfriends_helper_sys::macos::notify::open(&open.url, open.app_path.as_deref());
    }
}
