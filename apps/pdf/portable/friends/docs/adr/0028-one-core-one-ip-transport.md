# ADR 0028: One core, one IP transport

Status: Accepted (the owner's decision, 2026-12-04). Date: 2026-12-04.
Supersedes ADR 0015 § 2 (the Objective-C helper on macOS) once stage 1 lands, and, at stage 4 only, the transports
of ADR 0009 (WebRTC data channels), ADR 0020's TURN-through-WebRTC relay and ADR 0026 (BBR in usrsctp). Builds on
ADR 0001 (Noise sessions, the session race, resume), ADR 0011 (NAT traversal), ADR 0024 (protocol 1 and 2) and
ADR 0027 (the route planner, STATUS). Areas: `service/` (all of it), `core-rs/` (new crate `szfriends-quic`, since 2026-12-05 `szfriends-iroh`,
`szfriends-helper` gains `macos`), `friends.mk` and the app bundles' helper, `deps/datachannel.mk` and `ext/` at the
end. Client contract (PROTOCOL.md): none; the views keep route names and icons.

## Context

Every Friends fix takes several rounds, for two reasons the owner named on 2026-12-04:

1. **The protocol is implemented twice.** The Mac helper (`service/`, about 131,000 lines of Objective-C and C) and
   the Rust core (`core-rs/`, about 115,000 lines, the helper of Android, iOS, Windows and Linux) implement the same
   sessions, store, sync, transfers, nearby, online and planner. Each change lands twice and the two drift; the
   interop harness and the vectors catch some of it after the fact.
2. **Too many transports, each with its own congestion control and failure modes.** LAN and direct Wi-Fi are raw
   TCP (the kernel's CUBIC). The Internet direct route and the relay are WebRTC data channels: libdatachannel,
   libjuice (ICE, TURN), usrsctp (SCTP, our own BBR patch, ADR 0026) and DTLS over Mbed TLS. Bluetooth is L2CAP with
   our framing. An SCTP association is bound to its ICE pair: when the phone leaves Wi-Fi for cellular the
   association dies and a new peer connection needs the host's signalling, a fresh ICE run and a new Noise session
   ("I have internet but no p2p").

The owner: "take the 3 good ideas and fix the tech stack". The ideas come from Reticulum; we take ideas only, no
Reticulum code or dependency (its licence does not suit us).

## Decision

### 1. One implementation: the Rust core, on the Mac too

The Mac helper becomes `szfriends-helper` (the Rust desktop helper that already serves Linux and Windows) built for
macOS, plus a small Objective-C glue library for what only Apple's frameworks do. Everything the protocol says is
Rust. What stays Objective-C on the Mac:

| Glue (stays Objective-C, behind a C interface) | Replaces in `service/` | Rust side it plugs into |
|---|---|---|
| CoreBluetooth radio (L2CAP channels, advertising, scans) | `discovery/SZFriendsCoreBluetoothRadio*.m`, `+Advertising.m` | `nearby::bluetooth::Radio`, platform streams |
| Bonjour and AWDL listeners and connections (Network.framework, as on iOS) | `discovery/SZFriendsNetworkAdapter*.m`, `+PeerToPeer.m` | `nearby::platform::PlatformDiscovery` (`owns_connections`, the iOS shape) |
| Network path, Wi-Fi facts (NWPathMonitor, CoreWLAN SSID), sleep and wake (IOKit) | `SZFriendsCoreWLANWiFi.m`, `SZFriendsLocalStatus.m`, `SZFriendsWakeMonitor.m` | `events`, `service::routes::local` |
| Keychain item (the same 133-byte secret, same service and account) | `identity/SZFriendsKeychainKeyStore.m` | `szfriends_identity::keystore::KeyStore` |
| Notifications (UNUserNotificationCenter, from the helper bundle) | `notify/SZFriendsNotifySystemPoster.m` | `notify` |
| Thumbnails (ImageIO, QuickLook) | `thumbnails/SZFriendsThumbnailMaker.m` | the presentation's preview hook |
| The socket's peer check (code signature of the connecting app) | `helper/SZFriendsPeerCheck.m` | `transport::Listener` |

The socket server, lock, lifecycle, handover by build, intents, snapshots, store (same schema, v14 on both sides,
same file in `~/Library/Application Support/Shenzhen Friends`), sessions, transfers, sync, links, online, planner:
the Rust code that already runs on the phones. `paths::state_dir` returns that directory on macOS. The helper
bundle keeps its name, bundle id and signing, so the apps' spawn (`client/szfriends_spawn.c`), the client's signature
check and the Keychain item's access list see the same helper.

**Why the whole helper and not subsystem by subsystem inside the Objective-C process.** The Rust copy of every
subsystem already exists and already talks to the Objective-C one on every route (the interop suite, the field).
Calling Rust from the Objective-C helper one subsystem at a time would build a FFI for each seam (session ↔ store ↔
transfer ↔ nearby are one object graph in `SZFriendsNearbyService`), all of it thrown away at the end. So the
moves are by Mac glue, each checked on its own behind the Rust helper in a test home, and the Objective-C service is
deleted in one step when the Rust helper ships in the apps (stage 1d). Until that step nothing changes for the
person.

**Parity gaps to close in Rust first** (they help the phones too): `search_messages`, `set_picture`,
`accept_key_change`, `retry_item`, `dismiss_banner` and Reset Friends (refused as `unavailable` today,
`service/intents.rs`), previews from thumbnails, and the Mac-only rules now in Objective-C (`+PhoneDials`, the
Mac's 30 ms Bluetooth dial, AWDL per ADR 0021 and 0022).

### 2. One transport for every IP path: QUIC

**Amended 2026-12-05 (the owner's decision): iroh replaces our own QUIC and TURN below.** One iroh 1.6 endpoint per
helper run (crate `szfriends-iroh`, tls-ring, ALPN `szf/3`; CUBIC on near paths, BBR on far ones) carries every IP path
of protocol 3: LAN, direct Wi-Fi, Internet direct (iroh's hole punching) and the relay (our own `iroh-relay` beside the
host, named by the signed host list's `hosts[].iroh_relay`), with QUIC multipath moving a connection between paths.
Still one bidirectional stream per session under the same Noise session. Each device keeps an iroh secret key with its
state; its EndpointId goes in STATUS (inner tags 12 and 13 with its addresses) and is bound per identity: a connection
whose iroh peer is not the one bound to the identity it authenticated as is closed. Addresses come only from DNS-SD
(`q=<port>`), STATUS and the host's signalling, which gains one item, `Iroh` (type 14: endpoint id, direct addresses,
relay, flags) in place of `QuicOffer`/`QuicAnswer` below; the Hello's `QUIC` bit 2 means iroh. No n0 DNS or pkarr; n0's
public relays only in netsim test builds. Gone: `szfriends-quic` (quinn), the certificate fingerprints, our TURN client
for QUIC and VPN-around binding. Direct Wi-Fi boost lanes stay on TCP (iroh picks one path per peer). The text below is
the original decision, kept for its reasoning.

**Amended 2026-12-07 (the owner's design): every path at once.** A connection's LAN, direct Internet and relay paths
stay open together and all carry its data: noq sends on each up to its congestion window, so blocks are striped by what
each delivers. When one dies its share moves to the others within a round trip or two, on the same connection and the
same session; what was in flight on it is resent from what the receiver acknowledged. At a network change iroh abandons
at once the paths whose interface went, without waiting for loss detection. A session's 8 s silence limit never ends it
while any path of its connection, or any other session or lane of the same peer, still delivers. Congestion control is
chosen per path: CUBIC once a path's shortest round trip is under 10 ms, BBR otherwise (noq tells a controller nothing
of its path). iroh 1.6 sends on one selected path per peer, so we build it and noq-proto from `core-rs/vendor` with a
few marked changes (`vendor/iroh/src/szf.rs`): several selected paths; a dead path's in-flight data declared lost when
the path is abandoned, not three PTOs later (that wait stalled a stream 3.8 s with its window full); and for test
builds a shaper on iroh's own IP sockets, so netsim keeps iroh's hole punching. Measured on 2026-12-07 before the change: a dropped Wi-Fi mid-transfer stalled 13 s and ended
the session as silent.

**Amended 2026-12-07, later: quiet paths and the hole-punch pace.** Two more marked changes. A path that goes quiet
(another usable path heard from the peer later than it by more than its base PTO, at least 100 ms; once a PTO has fired
only ACKs count) carries no data, ACKs or flow control, and at each of its PTOs its in-flight data is declared lost
and its backoff held at one PTO; while the connection is busy a quiet path with nothing in flight is pinged, so it is
used again as soon as it answers. This is what keeps a blocked path from holding a share of the stream until the idle
timeout, with no network change to tell iroh. Second, while a peer is reachable only through the relay, iroh retries
hole punching at the route planner's pace for that friend instead of its fixed 60 s: every 1 s while data moves, every
5 s while a conversation with them is open, otherwise iroh's own interval (so a friend behind a symmetric NAT does not
keep phones awake). Measured 2026-12-07 at helper build 26120454 and APK 2266, Mac to tablet, 50 MB, progress sampled
every 0.25 s: Wi-Fi dropped mid-transfer, longest pause 0.5 s, same session, done 3.4 s after the drop; LAN, Bluetooth
and Internet blocked for 5 s with the relay open, longest pause 1.0 s, then direct Internet carrying again 0.8 s after
it was unblocked, same session; the Mac helper idles at 0.6% CPU with a relay-only friend.

A new crate `szfriends-quic`: quinn (quinn-proto with quinn's runtime on one tokio thread inside the crate, so the
rest of the core stays on its threads and channels), rustls with ring, quinn's CUBIC controller. A session runs over
one bidirectional QUIC stream exactly as over TCP today: the Noise session, the frames, lanes, the scheduler and the
session race (ADR 0001) do not change. `LinkStream` gains `Quic`.

- **LAN and direct Wi-Fi.** The helper's listener also takes QUIC on a UDP port it advertises in its DNS-SD entry
  (`q=<port>`; every released parser skips unknown keys). A dialler that sees `q` and whose peer set protocol 3 dials
  QUIC first and TCP 300 ms later if QUIC has not answered (the race keeps the first). Bluetooth stays L2CAP.
- **Internet direct.** Our own hole punching through our existing rendezvous: signalling gains two item types,
  `QuicOffer` and `QuicAnswer` (type 12 and 13: connection, certificate fingerprint, candidates as `host:port`
  with technique), sent beside the WebRTC description to a peer whose Hello carried the new tag `QUIC` (unknown items
  and tags are skipped by every released helper). Candidates come from the STUN classifier, port prediction and the
  birthday prober we already run (ADR 0011) on the QUIC socket itself; both sides send QUIC Initial packets and
  punch packets at every candidate pair; the first validated pair carries the connection. The session race keeps the
  first Noise session up; at equal rank a QUIC route wins over a data channel. A direct data channel never waits for
  iroh and never gives way to iroh's relay (2026-12-05: it lost to the relay at startup): it carries at once, iroh's
  connection on the relay stands by beside it carrying nothing, joins as a session of its own once its path is direct,
  and carries if the data channel ends.
- **Relay.** QUIC over a TURN allocation on our existing coturn (`ChannelData` datagrams; a small TURN client of our
  own over the STUN code we have: Allocate, CreatePermission, ChannelBind, Refresh). The host and coturn do not
  change. Still the last resort (ADR 0020).
- **Network change.** The side whose network changes (usually a phone) rebinds its QUIC socket; QUIC's path
  validation moves the same connection to the new address, so the Noise session and the transfer go on without a new
  handshake. When the other side's NAT filters the new address, the moving side sends its new candidates in a STATUS
  over any live route, or through the host's signalling when none is left, and both punch again while the connection
  waits (idle timeout 30 s). The phone is the QUIC client when there is one (it moves more often; QUIC v1 lets only
  the client migrate); a server that moves ends the connection and the session resumes on a new one (ADR 0001).
- **Identity stays above.** QUIC is a pipe. Each helper run makes a self-signed certificate; no WebPKI, ALPN
  `szf/1`. Online, its SHA-256 fingerprint goes in the authenticated signalling (as the DTLS fingerprint does today)
  so nobody else can take the connection; on a LAN the certificate is not checked, as TCP has none. Peers are
  authenticated by the Noise handshake above, with the same keys, payloads and admission on every path; changing a
  transport never touches security.

### 3. One link layer and one planner (the three ideas)

- **a. Peers by key hash.** A `PeerId` is the first 16 bytes of BLAKE2b-256 of a device's static public key (the key
  its Noise sessions prove). The planner's pair records, the path table and the QUIC connections are keyed by it,
  never by an address or a device name; a friend is the same `PeerId` on every route.
- **b. One link layer, announces.** Every interface (QUIC on LAN, direct Wi-Fi, Internet, relay; Bluetooth) reports
  paths to the same table: `PeerId`, route, state, measured rate and round trip. STATUS (ADR 0027 § 1) becomes the
  announce: new inner tags 12 `quic` (the UDP endpoints this side listens on: LAN addresses and server-reflexive ones,
  so a peer reached over Bluetooth can punch QUIC without the host) and 13 `stack` (protocol 3, QUIC versions). Older
  helpers skip unknown inner tags.
- **c. Security above transports.** As § 2: transports carry Noise bytes; admission, identity and the handshake hash
  are the session's.

The planner (ADR 0027) reads that table and decides; QUIC paths and Bluetooth are routes of the same kind to it. With
QUIC, an upgrade from the relay to a direct path, or from cellular to Wi-Fi, is a path change of a live connection
where possible, and a new route won by the session race where not; the scheduler moves blocks across routes as today.

### 4. Compatibility: Friends protocol 3

Protocol 3 = handshake capability bit 10 (`CAPABILITY_PROTOCOL_3`): this side takes QUIC on its advertised port and in
signalling, and reads STATUS tags 12 and 13. A protocol 3 helper keeps every protocol 1 and 2 path:

| Peer | LAN | Internet direct | Relay | Bluetooth |
|---|---|---|---|---|
| Protocol 3 | QUIC, TCP fallback | QUIC, data channel fallback | QUIC over TURN, data channel fallback | L2CAP |
| Protocol 1 or 2 (Mac 26.12.4-1, Android 2176, 3D 0.2.12) | TCP | data channel | data channel | L2CAP |

A peer is treated as protocol 3 only after it said so (bit 10 in a handshake, `QUIC` in a Hello, `q=` in its entry);
before that everything goes as today. The old transports stay until the owner says the old versions can go.

### 5. What goes at the end (stage 4, only on the owner's word)

`ext/libdatachannel`, `ext/libjuice`, `ext/usrsctp` (with `ext/_patches/usrsctp-bbr.patch`), Mbed TLS,
`deps/datachannel.mk`, `szfriends-datachannel-sys`, `szfriends-online/src/transport/` (descriptions, SDP), the TCP
listeners and dialers of `nearby`, the WebRTC items in signalling, ADR 0026's bench; `service/` is gone at stage 1d
except the glue; `tools/objc-vectors` and `tools/objc-session-peer` become the frozen released helper (vectors stay
committed; interop runs against a released binary). Every such path gets the tag `FRIENDS-STACK-OLD: remove at
stage 4`.

## Stages and effort

Each stage ships on its own, is checked on real devices, merged to main and numbered (MAC_BUILD, versionCode).

| Stage | What | Effort |
|---|---|---|
| 0 | This record | done |
| 1a | `szfriends-helper` on macOS in a test home: lock, socket and peer check, Keychain store, events, state dir, log, bundle | 2 days |
| 1b | Mac glue for nearby: Bonjour and AWDL via the iOS-shaped `PlatformDiscovery`, CoreBluetooth radio, Wi-Fi facts | 3 days |
| 1c | Parity gaps (§ 1), notifications and thumbnails on the Mac | 3 days |
| 1d | Switch: the apps embed the Rust helper; handover from the Objective-C helper by build; the person's real store and key opened by it (copy first); `service/` deleted but the glue | 2 days |
| 2a | `szfriends-quic`, LAN and direct Wi-Fi QUIC, `q=` and bit 10 | 2 days |
| 2b | Internet: QuicOffer/Answer, hole punching on the QUIC socket, relay over TURN | 3 days |
| 2c | Migration on network change, STATUS tags 12 and 13 | 2 days |
| 3 | Path table by `PeerId`; the planner over it; mid-transfer path upgrades | 3 days |
| 4 | Remove the old transports (§ 5) | 2 days |

Stages 1 and 2 are independent in code (2 is new Rust; the phones get QUIC first); they merge in order.

## Risks

- **The person's data on the switch.** Same schema and same Keychain item, but a new binary opens them. Stage 1d
  first runs the Rust helper on a copy of the store, then hands over by build number; the Objective-C helper of
  26.12.4-1 stays installable. A Keychain prompt at the switch would mean the access list differs: stop and ask.
- **Phones in the background.** iOS suspends sockets of a backgrounded app; Android may hold UDP in Doze. QUIC's
  idle timeout (30 s) and keep-alives while a transfer runs; after that the session resumes on wake (ADR 0001), as
  today. No change to what the phone's foreground service does.
- **NATs hole punching cannot open** (both sides per-destination mapping, some CGNATs): the relay, now QUIC over
  TURN; the data channel stays as fallback until stage 4.
- **UDP blocked** (some VPNs, proxy TUNs, corporate networks): TCP on the LAN and the data channel (which can use
  TURN over TCP) remain until stage 4; before removing them, TURN over TCP for the QUIC relay path.
- **quinn on Windows:** works on its standard UDP socket; the firewall rule the installer adds (ADR 0015 § 15) must
  cover UDP on the helper. Checked in the Windows VM before 2a merges. (2026-12-05, iroh: the installers add a UDP
  rule beside the TCP one, and the Windows helper speaks protocol 3 only where such a rule exists, ADR 0015 § 15.)
- **Binary size.** quinn, rustls and ring add roughly 1.0 to 1.5 MB per architecture before the WebRTC stack
  (about 1.7 MB) leaves at stage 4. The phone budget is 5 MB per ABI (ADR 0015 § 12); `tools/embedded-size.sh` is the
  gate of 2a; if it does not fit, the Android build drops zstd first (it uses LZ4 already).
- **quinn's BBR is younger than its CUBIC.** Each wins where the other loses, so a connection runs the one its data's
  path calls for (owner's rule, 2026-12-04; `szfriends-iroh/src/congestion.rs`): CUBIC on a LAN and direct Wi-Fi, where
  noq's BBR v3 held a tablet's uploads over the LAN to 5-6 MB/s where TCP made 16 and CUBIC 17.6 (2026-12-05); BBR on
  the Internet and the relay, where with 80 ms each way and 1% loss it carried 0.84 MB/s and CUBIC 0.13 (2026-12-05,
  netsim, one run each). noq builds a controller per path without saying which path, so every path runs both on every
  event and its own round trips say whose window and pacing count: CUBIC once its shortest is under 10 ms
  (2026-12-07; before, one flag per connection followed the path the data took, which striping made meaningless).
