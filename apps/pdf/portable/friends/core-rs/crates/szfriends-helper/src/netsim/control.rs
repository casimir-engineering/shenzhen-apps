//! The control listener: TCP on 127.0.0.1 only, one command per line, one reply line (`command.rs`), for
//! `tools/netsim` on the Mac. A desktop helper listens on `$SZFRIENDS_NETSIM_PORT`, or on any free port it writes to
//! `netsim.port` in its state directory; a phone on [`PHONE_PORT`], which the Mac reaches with
//! `adb -s <serial> forward tcp:47300 tcp:47300`. One listener per process: a service started again (Reset Friends)
//! takes over the network-change hook.

use std::io::{BufRead, BufReader, Write};
use std::net::{Ipv4Addr, TcpListener, TcpStream};
use std::path::Path;
use std::sync::{Mutex, OnceLock};

use crate::log;

/// A desktop helper's port, when set.
pub const ENV_PORT: &str = "SZFRIENDS_NETSIM_PORT";
/// The file in the state directory that names a desktop helper's port.
pub const PORT_FILE: &str = "netsim.port";
/// A phone's fixed port.
pub const PHONE_PORT: u16 = 47300;

const PHONE: bool = cfg!(any(target_os = "android", target_os = "ios"));

type Hook = Box<dyn Fn() + Send>;
type Cellular = Box<dyn Fn(bool) -> Result<String, String> + Send>;

/// What fires the service's network-change path, as a system notification does.
static NETWORK_CHANGED: Mutex<Option<Hook>> = Mutex::new(None);
/// The platform's real cellular network (Android test builds: the plugin's `netsimCellular`).
static CELLULAR: Mutex<Option<Cellular>> = Mutex::new(None);
static LISTENING: OnceLock<u16> = OnceLock::new();

/// The plugin's hook for `cellular on|off`: binds this process to the phone's cellular network, or unbinds it.
pub fn set_cellular(handler: Cellular) {
    *CELLULAR.lock().unwrap_or_else(|e| e.into_inner()) = Some(handler);
}

pub(super) fn cellular(on: bool) -> Result<String, String> {
    match CELLULAR.lock().unwrap_or_else(|e| e.into_inner()).as_ref() {
        Some(handler) => handler(on),
        None => Err("cellular: not on this platform (Android test builds only)".into()),
    }
}

fn network_changed() {
    if let Some(hook) = NETWORK_CHANGED.lock().unwrap_or_else(|e| e.into_inner()).as_ref() {
        hook();
    }
}

/// Starts the listener once per process (later calls only replace the hook) and says so in the log.
pub fn start(state_dir: &Path, on_network_change: Hook) {
    *NETWORK_CHANGED.lock().unwrap_or_else(|e| e.into_inner()) = Some(on_network_change);
    if LISTENING.get().is_some() {
        return;
    }
    super::install();
    let port = if PHONE { PHONE_PORT } else { std::env::var(ENV_PORT).ok().and_then(|p| p.parse().ok()).unwrap_or(0) };
    let listener = match TcpListener::bind((Ipv4Addr::LOCALHOST, port)) {
        Ok(listener) => listener,
        Err(error) => {
            log!("netsim compiled in (test build): no control on 127.0.0.1:{port}: {error}");
            return;
        }
    };
    let port = listener.local_addr().map(|a| a.port()).unwrap_or(port);
    let _ = LISTENING.set(port);
    if !PHONE {
        let _ = std::fs::write(state_dir.join(PORT_FILE), format!("{port}\n"));
    }
    log!("netsim compiled in (test build, never a release): control on 127.0.0.1:{port}");
    let _ = std::thread::Builder::new().name("szfriends-netsim".into()).spawn(move || {
        for stream in listener.incoming().flatten() {
            let _ = std::thread::Builder::new().name("szfriends-netsim-client".into()).spawn(move || serve(stream));
        }
    });
}

fn serve(stream: TcpStream) {
    let Ok(mut out) = stream.try_clone() else { return };
    for line in BufReader::new(stream).lines().map_while(Result::ok) {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let reply = match super::command::run(line) {
            Ok((said, effect)) => {
                if line != "status" {
                    log!("netsim: {line}: {said}");
                }
                if effect.network_changed {
                    network_changed();
                }
                format!("ok {said}\n")
            }
            Err(why) => format!("error {why}\n"),
        };
        if out.write_all(reply.as_bytes()).is_err() {
            return;
        }
    }
}
