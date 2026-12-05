# ADR 0027: The route planner

Status: Accepted (the owner's rule). Date: 2026-12-04.
Amends ADR 0011 § The direct phase (step 4 and the Standby retries), § VPN and tunnels (Revised 2026-11-27, the
early end of c134e42d and f411d3f5), ADR 0018 § 6 (when lanes are dialled), ADR 0020 § 2 (the relay probe becomes
one case of the planner) and ADR 0025 § 1 (10 s between dials). Builds on ADR 0001 (PING, the session race,
resume), ADR 0004 (sightings), ADR 0009 (the online stack), ADR 0022 (direct Wi-Fi), ADR 0026 (BBR). Areas: both
helpers' nearby service, online driver and order, lanes, presentation; the wire (`szfriends-wire`,
`service/session`); the phone platform layer (Shenzhen 3D's Kotlin and Swift plugins); the views (Shenzhen 3D,
the Mac panel, Files' GTK views). Fixtures: `friends/fixtures/routes/planner.json`. Client contract: PROTOCOL.md
§ Shared objects, Route (`carried`, `vpn`).

## Context

The owner, 2026-12-04, after a fix round answered a routing problem with "a retry" and another blamed his VPN for a
slow direct route:

> "there should be a thread running, at high refresh rate (at least 1/s) to check if a better transfer solution is
> available (unless on wifi same network). The 2 devices should share their status (wifi ssid, if they have
> internet, if bt is enabled...) to logically find the best connection. Have a real freakin strategy. Also, … A VPN
> IS NOT AN EXCUSE FOR LACK OF P2P, WebRTC calls work in it so p2p is possible."
> "You can inform the user that the connection goes through a VPN though, with icons."

Route choice today is spread over timers that each side runs blind:

| Mechanism | Today | What it cannot know |
|---|---|---|
| Nearby dial backoff | per person 1 s doubling to 300 s, per endpoint 2 s doubling to 900 s | that the friend's phone just joined our Wi-Fi |
| Online Standby retry | 30 s doubling to 300 s while another route carries the session | that a direct path would now beat the Bluetooth carrying a 300 MB copy |
| Relay probe | 1 s, only while the relay carries the session | everything else that is worse than it could be |
| Lane redial | 10 s, and a one-off 2 s redial after a quick Bluetooth failure (cd53dd6e) | whether the other side is dialling, or has Bluetooth on |
| VPN early end | a connection kept around this Mac's VPN ends after 5 s when the friend's host address lies inside the VPN's subnet, unless the friend offered a public address (c134e42d, f411d3f5) | that the friend is behind a full tunnel that keeps apps off the LAN, and where its exit is |

The owner's phone (AmneziaWG, a full tunnel that is not bypassable, so apps cannot reach the LAN) and Mac (Hiddify
or AmneziaWG) on the same Wi-Fi showed every flaw at once: the LAN was never possible and nothing knew it, the direct
Internet route was abandoned for Bluetooth and retried minutes later, and when it did form it was slow.

## Decision

**One planner per pair of devices with work between them, fed by both sides' status, deciding which routes to bring
up and keep; retries and timeouts are consequences of its plan.**

### 1. STATUS: what the two devices tell each other

**Wire.** A PING frame may carry field 57, STATUS: a nested tag-length-value list in the same encoding as frame
fields (`tag:u8 len:u16be value`; its own tag space; unknown inner tags skipped, duplicates refused), at most 512
bytes. PING defines no fields, and both helpers' decoders skip fields a frame does not define, so every released helper
(Friends protocol 1 and 2) reads such a PING as a PING. No capability bit, no new frame, no minor version. Like
every frame it travels inside the Noise session, so it is authenticated and confidential.

A helper sends STATUS on a person's or device's first session (never on lanes): once when the session is adopted,
then whenever any field below changes (coalesced over 250 ms), and with fresh measurements at most once a second while
a transfer moves. The receiver keeps the newest by `seq` per session and drops it when the session ends.

| Tag | Field | Size | Sent to |
|---|---|---|---|
| 1 | `seq`: increases with every STATUS of this helper process | u32 | all |
| 2 | `flags` (below) | u32 | all |
| 3 | `wifi`: HMAC-SHA-256(h, "szf-net-wifi" ‖ SSID), first 8 bytes; absent when the SSID cannot be read | 8 | all |
| 4 | `lan`: HMAC(h, "szf-net-lan" ‖ the Wi-Fi or Ethernet interface's IPv4 network address ‖ prefix length ‖ gateway address), 8 bytes | 8 | all |
| 5 | `lan6`: HMAC(h, "szf-net-lan6" ‖ the first global /64 of that interface), 8 bytes | 8 | all |
| 6 | `vpn`: kind u8 (0 none, 1 full tunnel, 2 split tunnel, 3 proxy TUN such as sing-box) ‖ flags u8 (bit 0 bypassable by this app, bit 1 keeps this app off the LAN, bit 2 the session's carrying Internet or relay path goes around it, bit 3 this app is excluded from it) | 2 | all |
| 7 | `nat`: class u8 (0 unknown, 1 endpoint-independent, 2 per destination) ‖ step i16 | 3 | all |
| 8 | `public4`: the server-reflexive IPv4 address of the direct path this side would use (around its VPN when it goes around) | 4 | own devices |
| 9 | `measured`: up to 6 × (route u8 wire class, bytes per second u32 sent, bytes per second u32 received, round trip ms u16), the scheduler's last 10 s | ≤ 66 | all |
| 10 | `battery`: percent u8 (255 unknown) | 1 | own devices |
| 11 | `vpn_interfaces`: interface names joined by commas | ≤ 64 | own devices |

**Byte layout** (both helpers, checked against the same bytes in `friends/fixtures/routes/status-vectors.json`):
inner fields in ascending tag order, `tag:u8 len:u16be value`; integers big-endian (`seq` u32, `flags` u32, `nat` class
u8 then step i16, each `measured` entry route u8 (wire class 1 to 5), sent u32, received u32, round trip u16, where a
round trip of 0 means not measured). The keyed hashes are HMAC-SHA-256 keyed by h exactly as the session holds it (64
bytes), over the ASCII label with no terminator or length followed by the value, first 8 bytes: `wifi` the SSID's
bytes; `lan` the IPv4 network address (address AND mask, 4 bytes) ‖ prefix length (u8) ‖ default gateway (4 bytes,
0.0.0.0 when none); `lan6` the first 8 bytes of the interface's first global IPv6 address. A STATUS with a duplicate
inner tag or a known tag of the wrong length is refused whole (the PING itself still counts); unknown inner tags are
skipped.

`flags`: bit 0 Wi-Fi up (associated to a network), 1 Ethernet up, 2 Internet reachable (the system says the
default network is validated, or the Friends host is checked in), 3 Bluetooth on, 4 Bluetooth advertising, 5 can
scan and dial over Bluetooth now (a phone in the background whose scans are held clears it), 6 metered, 7 on
cellular, 8 low power mode, 9 in the background or screen off (phones), 10 direct Wi-Fi allowed (ADR 0022's bit 6,
live), 11 on mains power or charging, 12 sees the recipient over Bluetooth now (a fresh sighting; set only with
bit 13, so it differs per session), 13 dials Bluetooth lanes itself (a phone that can scan: its dial gets a 15 ms
connection interval, a Mac's own dial 30 ms, which is 85 to 98 KB/s against 20 to 57).

**Where the facts come from.** `nat` and `public4` are the online driver's NAT classification on the current network
(the host's two STUN servers, ADR 0009): its class, its port step when it maps per destination, and the
server-reflexive IPv4 address the primary server saw; absent until the classifier answered on this network, and on a
helper without online. `measured`'s round trip is the sending scheduler's on that route's lanes (the shortest it
measured; 0 while none measured itself or nothing is sent from this side by blocks). On Android, `vpn` bit 0 comes
from the VPN network's transport info, whose text says `bypassable=` from Android 14 (the field itself,
VpnTransportInfo.isBypassable, is a system API); before that, from binding a socket to the network under the VPN,
which the system refuses with EPERM when the VPN keeps the app in (no packet is sent). When neither can tell (no
network under the VPN) the bit is left clear, which every helper, released ones included, reads as "not bypassable",
as before: no separate "unknown" is sent. The owner's POCO F7 (Android 16) says `bypassable=false` for its AmneziaWG
tunnel.

**Privacy.** Friends get what decides a route and nothing that identifies a place: network names and subnets only
as keyed hashes under the session's handshake hash h, which only the two ends know, so a friend learns "same network
as me, now" and nothing they could compare across sessions or with anyone else; whether a VPN is on and what it
allows (they see its exit address in the candidates already, ADR 0011, and the views tell them a route goes through
it); the NAT class (already in signalling); Bluetooth and power flags (whether the person is nearby is what a
sighting already tells). The person's own devices also get the public address, battery and interface names, which
help them and stay within one profile. Nothing goes to the Friends host or the relay; nothing is stored.

### 2. The evaluator

**Who and how often.** For every person and own device with a live session, sighting or online attempt, the helper
keeps a pair record and evaluates its plan:

| Work between the two | Period |
|---|---|
| A transfer or pull moving, an offer or Download here waiting for bytes, things queued to deliver | 0.5 s |
| Their conversation open in a view | 1 s |
| Nothing (an idle session, a sighting) | 10 s |

and at once on any input event: a STATUS received or sent, a sighting gained or lost, a session or lane up or down,
an online attempt ending, a network change, the scheduler asking for a lane. Evaluation is pure: inputs in, plan
out, no I/O; both helpers implement the same function and run the same fixtures.

A phone gets no network events from its system the way a desktop does, so its own STATUS, read every second, is
how it learns its network moved (Wi-Fi, cable, cellular, its addresses or its VPN changed). It then does what a
desktop does on a network event: the Friends host connection is pinged and replaced if no pong comes within 3 s,
the online driver gathers again, and the LAN's discovery starts over on the new network. The Internet route is
back within seconds of turning Wi-Fi off, not after the host connection's 40 s ping timeout.

**Inputs.** Local and peer STATUS (the peer's may be absent: a released helper; every rule then falls back to
today's behaviour for the facts it lacks), fresh sightings per route (LAN, direct Wi-Fi, Bluetooth), the live
session's route and its lanes with measured rate and round trip, each route's try state (trying, last try ended at,
failures since the inputs last changed), whether the Friends host is reachable, and the work level above.

**Rules,** in order. Ranks are the owner's: LAN, direct Wi-Fi, Internet direct, Bluetooth, relay.

1. **Feasible routes.** LAN: a LAN sighting, and neither side's VPN keeps the app off the LAN (`vpn` flag bit 1);
   never when either side says it is on cellular with neither Wi-Fi nor a cable (bits 7 without 0 and 1): a LAN
   sighting of such a device is a stale record of a network it left (a Bonjour record outlives the phone's Wi-Fi).
   Direct Wi-Fi: ADR 0022 (both flags bit 10) and a sighting. Internet direct: both sides reach the Internet
   (absent means yes) and the host is reachable; a VPN never makes it infeasible. Bluetooth: a Bluetooth sighting
   (or the peer advertising while we can scan), and both radios on. Relay: both reach the Internet. A route a VPN
   blocks is *blocked* with that reason, so nothing waits for it.
2. **Every route at once** (the owner's rule, amended 2026-12-05). Nothing is tried to replace the route carrying,
   and nothing closes because another route is faster: a route closes only when it is dead (no byte within its
   liveness limit), when the system removes its network, under the owner's direct Wi-Fi rule, under Use mobile data,
   or as the relay's standby rule says. The old "same Wi-Fi stays put" rule went with the replacement it guarded.
3. **Open every route.** Every feasible route that carries nothing yet (neither the session's nor a lane's or
   member's) is tried when it is not being tried and either its inputs changed since its last try (a new STATUS,
   sighting or network) or its retry gap passed since the last try ended. Retry gaps: 30 s for direct Wi-Fi (it moves
   the radio); for LAN, Internet and Bluetooth 1 s after one failed try, doubling with each further failure up to 1 s
   while work moves, 5 s in a conversation that is only open, 60 s idle (2026-12-05: idle had none, so an own device
   that came up on the relay waited for the next input change or beat before its upgrade; the target is direct within
   about 2 s of the relay). The plan is evaluated again when the next retry falls due. The per-person and per-endpoint dial backoffs, the online Standby
   retries and the online driver's backoff end for a route the plan tries. Beside a live session a nearby route opens
   as a lane of its group, and a session of its own that comes up beside it (the Internet's, a crossed dial) joins the
   group as a member (ADR 0018 § 6, capability bit 11); the scheduler stripes blocks over all of them by rate.
4. **Lanes.** Beside any live session not on Bluetooth, whatever its rate or work, a feasible Bluetooth route gets a
   lane, with a 2 s gap after a failed dial (its link setup holds the radio). The side that dials is decided from
   both statuses: the side that can scan and dial now (flag 5); when both can, the side that dials lanes itself
   (flag 13, a phone), as long as it sees the other (flag 12). The other side then waits for that dial with no timer
   of its own (a Mac dials only if the lane has not come in 20 s), and dials at once when the phone says it does not
   see it. On the phone, a lane for a copy with another of its own devices goes before every other Bluetooth dial,
   which waits while it is due or running, and a Bluetooth dial that only upgrades an idle friend's live session
   goes only when no other runs. A peer without STATUS keeps ADR 0025's rule (the Mac waits 8 s for an Android
   phone's dial). An own device's lane opens as a friend's does; with a peer without capability bit 11 it carries
   copies only and opens while a copy moves.
5. **Downgrade.** When the route carrying the session dies, the best other live route carries it (a lane or a
   standby session, as today) and rule 3 applies at once. The relay is still the last resort (ADR 0020): it opens
   only when every feasible direct route was tried since the inputs last changed and none carries the session. Then
   the helper asks the online driver to open it now (asked again every 5 s while the plan still says so): the
   attempt standing by with no direct try running opens it exactly as its spent budget would, forgetting the route it
   stood by for (gone, or the plan would not say relay), so it does not leave the relay for that route until the
   helper says a route works again; with no attempt, one starts and its own budget opens the relay once its checks
   fail. Only the offerer opens it (the answerer's plan asks, and its order answers nothing, as for every relay); a
   test build that never relays answers nothing. Leaving the relay stays the order's (ADR 0020).
6. **Internet through or around a VPN.** On a Mac whose VPN holds the default route and lets the app bind the
   physical interface (`vpn` flag bit 0), direct connections and the relay connection go around it (ADR 0011,
   Revised; iroh's UDP sockets bound with `IP_BOUND_IF`, its relay dialled through a proxy of ours that binds it),
   whatever the friend's addresses look like: a peer inside a full tunnel is reached at its tunnel's exit, which the
   physical interface reaches. Through the VPN only when around failed twice on this network since its inputs last
   changed (direct Internet tries and relay connections counted apart). A connection
   is never ended early because the friend's host address looks inside our VPN's subnet: that rule (c134e42d,
   f411d3f5) is removed.
7. **What the views show.** The plan names the routes carrying data now (the session's, then its lanes') and, for
   an Internet or relay route, whether it goes through this side's VPN (our VPN holds the route and we do not go
   around it) and through the other side's (its STATUS says a full or proxy tunnel that does not exclude the app).

**What goes.** The online Standby retry curve (30 s to 300 s) and the relay probe become rule 3; the lane redial
of cd53dd6e and ADR 0025's fixed 10 s while a lane is wanted become rule 4; the VPN early end becomes rule 6. What
stays: the direct phase's own budgets (5 s, 12 s: how long one try's checks run), loop breakers between two sides
dialling each other (Superseded and RepeatedDial backoffs, the Mac waiting 8 s for an Android phone's Bluetooth
dial), the backoffs of a person nobody answers online (presence, not route choice), and 8372e2b8 (a peer that
restarted, seen before any session or STATUS exists).

### 3. Shared fixtures

`friends/fixtures/routes/planner.json` holds the planner's scenarios; both helpers run all of them (the Rust core in
`szfriends-core/tests/planner_scenarios.rs`, the Objective-C helper in `friends-transfer-check` beside the scheduler
scenarios). A scenario is a timeline of inputs and the plan expected after each step:

```json
{"name": "phone on a non-bypassable VPN, same Wi-Fi: no LAN wait, Internet and Bluetooth at once",
 "kind": "own_device",
 "steps": [
   {"t_ms": 0,
    "local": {"flags": ["wifi", "internet", "bt_on", "bt_scan"], "lan": "a1", "vpn": {"kind": "full", "flags": ["bypassable", "around"]}},
    "peer":  {"flags": ["wifi", "internet", "bt_on", "bt_adv", "bt_scan"], "lan": "a1", "vpn": {"kind": "full", "flags": ["lan_blocked"]}},
    "sightings": ["lan", "bluetooth"], "work": "moving", "live": {"route": "bluetooth"},
    "expect": {"next_eval_ms": 500, "same_network": true, "blocked": {"lan": "peer_vpn_lan"},
               "try": ["internet"], "lanes": [], "carried": ["bluetooth"], "vpn": {}}}]}
```

Step fields: `t_ms`; `local` and `peer` (STATUS as names; `peer: null` is a released helper); `sightings`; `work`
(`moving`, `open`, `idle`); `live` (`route`, `lanes` with `route`, `mbps`, `rtt_ms`); `tries` (per route `trying`,
`ended_ms`, `failures`); `host` (default true); `event` (`status`, `sighting`, `session`, `lane`, `attempt`,
`network`, `lane_wanted`). Expectations: `next_eval_ms`, `same_network` (true, false, null), `blocked` (route →
reason), `try` (routes to try now, in rank order), `no_try` (routes that must not be tried), `refresh` (routes
whose discovery looks again at once: the LAN when both say the same network and no LAN sighting exists yet),
`lanes` (lanes to open now) and `lane_dialer` (`us`, `them`, `either`), `relay` (open it now), `path` (`around` or
`through`), `carried` and `vpn` (`ours`, `theirs`: true or false for the carried Internet or relay route). An absent
expectation is not checked. The fixture's `about` states every rule exactly; it is the reference both
implementations follow.

### 4. The views

PROTOCOL.md § Shared objects, Route gains optional keys that older views ignore:

- `carried`: the methods the session and its lanes are up on now, the session's first, then its lanes'
  (`["internet", "bluetooth"]`);
  views draw one icon per method on the right of a friend's row, of the You row and of each row of Your computers,
  and in the conversation header after the subtitle, in that order, then the found methods not carrying (a7bb20d2),
  each icon once. Icons are on the right only, never before the words. The You conversation's header carries the
  You row's route (the worst way any other computer is connected now, its `carried` and `vpn`), so it shows how
  "Here and on Raph’s POCO F7" is reached, and its accessibility label ends with that route read aloud.
- `vpn`: `null`, or `{ "ours": bool, "theirs": bool }` for an Internet or relay route; views draw a small shield on
  that route's icon, and the route's `label` and the row's accessibility label say it in words written for the
  reader: "Online, direct, through your VPN", "… through Mei’s VPN", "… through your VPN and Mei’s"; for the person's
  own devices the device's name ("… through the phone’s VPN"). The shield takes its icon's colour.
- `moving`, `moving_label`: an icon is drawn in its route's colour only while its method is in `moving` (file bytes
  moved on it in the last 1.5 s, from the helper's route meter); otherwise it is grey, so with nothing being sent
  every icon is grey. `moving_label` ("Sending over Bluetooth") is the tooltip while something moves and is read
  aloud after the route's words. Both are sent only while something moves.

## Alternatives considered

- **Keep the timers and shorten them.** Every timer still runs blind; shortening the Standby retry to 1 s costs
  signalling for routes that cannot work (a phone whose VPN blocks the LAN never gets a LAN), and never tells the
  views anything.
- **A new STATUS frame behind a capability bit.** Released helpers close the session on an unknown frame type, so
  it would need the bit and a fallback path; a PING field needs neither, and PINGs already flow every second while
  a file moves.
- **Status through the Friends host.** It would tell the host who is on which network; the session already
  connects the two who need it.
- **Raw SSIDs and subnets to friends.** Equality is all the planner needs, and keyed hashes give exactly that.

## Consequences

- One more field on a PING about once a second while a transfer moves, under 150 bytes, and one per change
  otherwise.
- While a transfer moves on a route worse than a feasible one, the planner tries the better one every second: on
  the Internet that is a signalling exchange and up to 5 s of checks per try, as the relay probe already does.
- Released peers send no STATUS: the planner uses what it sees (sightings, routes, measurements) and today's
  defaults for the rest, so mixed pairs behave as before or better.
- The views can say when a route goes through a VPN, on both sides.

## Verification

- The fixtures, in both helpers, in `friends-transfer-check` and the core crate's tests.
- The interop rig with emulated routes: a LAN that appears mid-transfer beside Bluetooth or the Internet is
  carrying within 2 s; a LAN cut leaves the file to the next route without restart.
- On the owner's devices (short runs, 10 to 15 s each, run once): the phone on its VPN and the Mac on the same Wi-Fi;
  the phone on cellular and its VPN if it is already so; the routes and VPN icons in the phone's and the Mac's views.
