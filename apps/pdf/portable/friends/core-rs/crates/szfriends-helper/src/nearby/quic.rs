//! QUIC beside TCP on LAN and direct Wi-Fi (ADR 0028 § 2, stage 2a; Friends protocol 3). Each TCP listener gets a
//! QUIC sibling on a UDP socket (the same port number where it is free), advertised as `q=<port>` in its DNS-SD entry,
//! so it rotates with the entry and says nothing a tracker could not already read. A peer that advertises `q=` is
//! dialled over QUIC first, over TCP 300 ms later if QUIC has not connected, and the first connection carries the
//! session; a peer without `q=` is dialled over TCP exactly as before. What arrives over QUIC meets the same admission
//! as what arrives over TCP (`Event::Accepted`).

use std::net::SocketAddr;
#[cfg(feature = "quic")]
use std::sync::mpsc::channel;
use std::time::Duration;

use super::stream::LinkStream;

/// A test home plays a helper without QUIC (protocol 2: no `q=`, no QUIC dials, no bit 10) with
/// `SZFRIENDS_TEST_QUIC=0`.
pub const ENV_TEST_QUIC: &str = "SZFRIENDS_TEST_QUIC";
/// How long a dial gives QUIC alone before TCP starts beside it.
pub const TCP_AFTER: Duration = Duration::from_millis(300);
/// A QUIC handshake to one address within this; TCP has started long before.
#[cfg(feature = "quic")]
const QUIC_TIMEOUT: Duration = Duration::from_secs(4);

/// Whether this helper speaks QUIC: built with it, and not switched off in a test home. Not on Windows yet: a UDP
/// socket there may meet a firewall prompt the TCP-only installer rule does not prevent (ADR 0015 § 15), until that
/// rule covers UDP and is checked in the Windows VM (ADR 0028, Risks).
pub fn enabled(test_home: bool) -> bool {
    cfg!(feature = "quic")
        && !cfg!(windows)
        && !(test_home && std::env::var_os(ENV_TEST_QUIC).is_some_and(|v| v == "0"))
}

/// A QUIC listener beside a TCP one.
#[cfg(feature = "quic")]
pub type QuicListener = szfriends_quic::Listener;
#[cfg(not(feature = "quic"))]
#[derive(Debug)]
pub struct QuicListener;

#[cfg(not(feature = "quic"))]
impl QuicListener {
    pub fn port(&self) -> u16 {
        0
    }
}

/// Listens for QUIC on `ip`, on `port` where it is free, else (when `any_port`) on any port; each connection whose
/// peer opened its stream goes to `accepted` with the peer's address.
#[cfg(feature = "quic")]
pub fn listen(
    ip: std::net::IpAddr,
    port: u16,
    any_port: bool,
    accepted: impl Fn(LinkStream, SocketAddr) + Send + Sync + 'static,
) -> Option<QuicListener> {
    let accepted = std::sync::Arc::new(accepted);
    let on_stream = || -> szfriends_quic::OnStream {
        let accepted = accepted.clone();
        Box::new(move |stream: szfriends_quic::QuicStream| {
            let from = stream.remote_address();
            accepted(LinkStream::Quic(stream), from);
        })
    };
    let listener = match szfriends_quic::listen(SocketAddr::new(ip, port), on_stream()) {
        Err(_) if any_port && port != 0 => szfriends_quic::listen(SocketAddr::new(ip, 0), on_stream()),
        other => other,
    };
    listener.inspect_err(|error| crate::log!("nearby listener: no QUIC beside TCP: {error}")).ok()
}

#[cfg(not(feature = "quic"))]
pub fn listen(
    _ip: std::net::IpAddr,
    _port: u16,
    _any_port: bool,
    _accepted: impl Fn(LinkStream, SocketAddr) + Send + Sync + 'static,
) -> Option<QuicListener> {
    None
}

/// Connects to the first of `tcp` that answers, or over QUIC to the first of `quic` that answers, QUIC first and TCP
/// [`TCP_AFTER`] later (at once when QUIC fails sooner); the first connection wins and the other is dropped. `label`
/// names the dial in the log. `None` when neither connects.
pub fn connect(tcp: Vec<SocketAddr>, quic: Vec<SocketAddr>, timeout: Duration, label: &str) -> Option<LinkStream> {
    #[cfg(feature = "quic")]
    if !quic.is_empty() {
        return race(tcp, quic, timeout, label);
    }
    let _ = &quic;
    tcp_only(&tcp, timeout, label)
}

/// QUIC alone to the first of `quic` that answers, each within the handshake's own limit: for a platform that dials
/// TCP itself beside it (a Mac's Network.framework). `None` when none connects, or without QUIC.
pub fn connect_quic(quic: &[SocketAddr], label: &str) -> Option<LinkStream> {
    #[cfg(feature = "quic")]
    {
        let mut last = None;
        for address in quic {
            match szfriends_quic::connect(*address, None, QUIC_TIMEOUT) {
                Ok(stream) => return Some(LinkStream::Quic(stream)),
                Err(error) => last = Some(error),
            }
        }
        let why = last.map_or_else(|| "no address".to_owned(), |e| e.to_string());
        crate::log!("{label}: QUIC to {} address(es) did not connect: {why}", quic.len());
    }
    let _ = (quic, label);
    None
}

fn tcp_only(tcp: &[SocketAddr], timeout: Duration, label: &str) -> Option<LinkStream> {
    super::connect_first(tcp, timeout)
        .inspect_err(|error| {
            // Which kind of failure, never the address: a VPN that takes the local network shows as timeouts.
            let v6 = tcp.iter().filter(|a| a.is_ipv6()).count();
            crate::log!("{label}: {} address(es), {v6} IPv6, none answered: {error}", tcp.len());
        })
        .ok()
        .map(Into::into)
}

#[cfg(feature = "quic")]
fn race(tcp: Vec<SocketAddr>, quic: Vec<SocketAddr>, timeout: Duration, label: &str) -> Option<LinkStream> {
    let (results, arrived) = channel::<(bool, Option<LinkStream>)>();
    let quic_results = results.clone();
    let quic_label = label.to_owned();
    let spawned = std::thread::Builder::new().name("szfriends-dial-quic".into()).spawn(move || {
        let mut last = None;
        for address in &quic {
            match szfriends_quic::connect(*address, None, QUIC_TIMEOUT.min(timeout)) {
                Ok(stream) => {
                    let _ = quic_results.send((true, Some(LinkStream::Quic(stream))));
                    return;
                }
                Err(error) => last = Some(error),
            }
        }
        let why = last.map_or_else(|| "no address".to_owned(), |e| e.to_string());
        crate::log!("{quic_label}: QUIC to {} address(es) did not connect: {why}", quic.len());
        let _ = quic_results.send((true, None));
    });
    if spawned.is_err() {
        return tcp_only(&tcp, timeout, label);
    }
    let mut tcp_started = false;
    let mut pending = 1;
    let start_tcp = |pending: &mut i32| {
        let (results, label) = (results.clone(), label.to_owned());
        let tcp = tcp.clone();
        let started = std::thread::Builder::new()
            .name("szfriends-dial".into())
            .spawn(move || {
                let _ = results.send((false, tcp_only(&tcp, timeout, &label)));
            })
            .is_ok();
        if started {
            *pending += 1;
        }
    };
    match arrived.recv_timeout(TCP_AFTER) {
        Ok((_, Some(stream))) => return Some(stream),
        Ok((_, None)) => pending -= 1,
        Err(_) => {}
    }
    if !tcp.is_empty() {
        start_tcp(&mut pending);
        tcp_started = true;
    }
    while pending > 0 {
        match arrived.recv() {
            Ok((quic, Some(stream))) => {
                if !quic && tcp_started {
                    crate::log!("{label}: TCP connected before QUIC");
                }
                return Some(stream);
            }
            Ok((_, None)) => pending -= 1,
            Err(_) => break,
        }
    }
    None
}
