//! macOS (ADR 0028 § 1, stage 1a): the Objective-C helper's lock, socket, peer checks, signing policy and Keychain
//! item, so this helper serves the apps' C client unchanged. The Apple calls are `szfriends-helper-sys::macos`'s
//! (Objective-C glue); the rules are here.

pub mod ipc;
pub mod keystore;
pub mod nearby;
mod radio;
pub mod signing;
mod streams;
