# ADR 0025: Lanes for pulls

Status: Accepted by lead. Date: 2026-12-03.
Amends ADR 0018 § 6 (lanes: who has a group, who dials, which frames belong to a lane) and § 9.6 (pulls: lanes as
holders). Builds on ADR 0016 (AGAIN), ADR 0020 (the relay), ADR 0022 (direct Wi-Fi), ADR 0023 (Download here) and
ADR 0024 (protocol 1 and 2). Areas: both helpers' lane groups (core-rs `szfriends-core/src/session/lanes.rs`, helper
`service/lanes.rs`, `service/own_lanes.rs`, `service/pulls.rs`, `service/again.rs`; Objective-C
`SZFriendsNearbyService+Blocks.m`, `+OwnLanes.m`, `+Pulls.m`, `+Copies.m`). No new frame, field or capability bit.
Client contract: none (PROTOCOL.md § Fast transfers, "Lanes for pulls").

## Context

A pull (§ 9.6: Download here from another of the person's devices, Get again from the friend who sent a file) asks
blocks of its holders over their sessions only. ADR 0018 § 6 gave lanes to a friend's first session and only to the
side with bytes to send, so a pull over a slow route never got a second route: Download here from the owner's phone
ran at about 20 KB/s over the Internet with Bluetooth in reach (2026-12-02), and Get again over a slow LAN the same.
The pull's scheduler already asks for a lane (`PullAction::OpenLane`) when its holders move under 4 MB/s together;
nothing acted on it.

## Decision

**1. A group with one of the person's own devices.** The sync session with another device of the profile forms a lane
group as a friend's first session does: the same Lane token (keyed by that session's handshake hash h), the same
limits, and a lane is admitted only when it authenticates with the same identity and static key as that session.
Differences from a friend's group:

- Lanes carry copies only (SYNC WANT BLOCKS and its answers), never the sync itself.
- Bluetooth only, to where the device is seen on Bluetooth.
- Either side dials: the puller when its scheduler asks for Bluetooth, the holder when its serve has had blocks to
  send for 3 s and moved under 4 MB/s (one may see the other on Bluetooth when the other cannot: a phone's scans are
  held in the background while its advertising goes on). 10 s between dials, as ADR 0018 § 6. A Mac leaves the lane to
  an Android phone known to dial at full size for 8 s from when it first wants it, as it does a session (the Mac's
  `+PhoneDials`): the phone's lane runs at its 15 ms interval, the Mac's at 30 ms (2026-12-04).
- **Crossed lanes.** Since both sides dial, a lane the other side opened on a one-lane route (Bluetooth, relay) is
  admitted while our own lane there is being opened or is live, so two dialled at once both stand. A friend's group
  keeps the one-lane rule strictly.
- **No promotion.** When the sync session ends the group ends; a lane never takes the first session's place.

**2. Get again on a friend's lanes.** The puller acts on its scheduler's lane request for the friend it pulls from by
the friend-lane rules: a lane on that route where the friend's device is seen there, at most one on Bluetooth or the
relay, none on the relay while a direct lane reaches them (ADR 0020), direct Wi-Fi only under ADR 0022. Only the
puller dials a friend's lane for a pull.

**3. Lanes are holders.** A pull attaches each live lane of a holder's group as a holder of its own, with that lane's
route, so the scheduler spreads blocks over the session and its lanes as over different devices. A lane that comes
up during the pull joins it, asked one block first (of a holder that takes piece asks, ADR 0018 § 1 bit 9, it keeps
only that block's first 256 KiB slice, § 9.6); one that closes gives its blocks back.

**4. Which frames are the lane's.** On a lane of a group:

| Frame on the lane | Handled |
|---|---|
| WANT BLOCKS (SYNC from an own device, AGAIN from a friend) | Served on that lane: BLOCKS FOLLOW or NONE, HASHES and PARTs go out on it, the serve is known by the lane |
| BLOCKS FOLLOW, NONE, HASHES, PART for a pull this side runs | The lane's holder's |
| HAVE naming a transfer served on that lane | That serve's |
| Anything else | As on the first session (ADR 0018 § 6) |

A friend's Get again slot (one file served to a friend at a time, ADR 0016) is freed only when no session or lane of
the group still serves that file.

**5. Closing.** The side that dialled a lane for a pull closes it once nothing used it for 30 s: no pull and no
serve on it, and for a friend's lane also no file moving by blocks in the group. A first session's end ends its lanes.
Idle limits for strangers do not apply to a friend's lane (it counts as the friend's session).

**6. Older helpers.** A protocol 1 helper, and a protocol 2 helper released before this record, refuse an own-device
lane (CLOSE reason 6, `lane refused`): the copy goes on over the sync session. Such a helper takes an AGAIN WANT
BLOCKS on a friend's lane as the session's and serves it as the session's; the pull takes that answer as the session
holder's, so Get again still finishes. A puller sends a stop HAVE only to holders that came up, so an older
Mac helper never sees a HAVE for no block transfer on a lane (which it would close as out of place).

## Alternatives considered

- **Holder-side dialling of a friend's lane.** The friend's helper would dial on a slow serve as an own device's
  does. Not now: the puller sees the friend's routes in the same sightings, and a friend's helper dialling unasked
  adds a case for released pullers. Revisit if a phone holder is seen where the puller is not.
- **A new frame to move a pull onto a lane.** Not needed: the lane's own WANT BLOCKS says where to answer.
- **Lanes for the sync too.** The sync is small and ordered; spreading it adds reordering for no gain.

## Consequences

- Download here and Get again over a slow route add Bluetooth (or another allowed route) about a second after they
  start, and finish at roughly the two routes' sum.
- A fast LAN pull never asks for a lane (its holders move above 4 MB/s).
- Logs on both helpers name these lanes the same way ("lane wanted friend 05f65912 via Bluetooth beside #4", "dial
  … (Friend, lane of #4)", "lane up #5 (Friend, Bluetooth, we dialed)", "joins the pull as a holder"), with route
  names as the Mac writes them (`LAN`, `PeerToPeerWiFi`, `Bluetooth`, `Internet`, `Relay`).

## Verification

Functional, in the interop harness with emulated route rates (`SZFRIENDS_TEST_ROUTE_RATES=lan=25000,bluetooth=90000`
on the holder, 8 MiB), measured 2026-12-02 and 2026-12-03:

| Case | Result |
|---|---|
| Download here, Rust to Rust, lanes off | 1.05 MB in 80 s |
| Download here, Rust to Rust | lane up about 1 s after the start, 8 MiB in 107 s |
| Get again, Rust puller and holder | lane up about 1 s after the start, 8 MiB in 107.5 s |
| Get again, Mac puller, Rust holder | 108.2 s, blocks from the session (LAN) and the Bluetooth lane |
| Get again, Rust puller, Mac holder | 94.3 s, the Mac holder serving on the lane |
| Get again, Mac puller, Rust holder at main `02eaba7d` (before this record) | 2 MiB in 29 s, the lane up and the copy intact |
| Get again and Download here, LAN unthrottled | no lane (64 MiB in 0.3 s; 1 GiB at 311 MB/s) |
