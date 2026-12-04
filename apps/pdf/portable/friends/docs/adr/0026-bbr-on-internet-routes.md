# ADR 0026: BBR on Internet routes

Status: Accepted (the owner's request). Date: 2026-12-04.
Amends ADR 0018 § 7 ("Congestion control is the transport's") for the data channel. Builds on ADR 0009 (the online
stack) and ADR 0020 (the relay). Areas: the vendored usrsctp (`ext/usrsctp`, `netinet/sctp_cc_bbr.c` and the hooks
listed in its VENDORED.md), both helpers' stack settings (core-rs `szfriends-online/src/transport/mod.rs`,
Objective-C `SZFriendsOnlineDataChannelTransport.m`), the path bench (`szfriends-datachannel-sys/tests/path_bench.rs`).
No new frame, field or capability bit. Client contract: none.

## Context

The owner: "make sure everything in szfriends uses the bbr congestion algorithm, not a shittier one", then: "Only put
it where it can yield improvements, probably only over internet (relay and p2p)".

Every Internet route, direct or through the relay, is a WebRTC data channel: SCTP in usrsctp inside DTLS over UDP
(ADR 0009). Both helpers left usrsctp's congestion control at its default, module 0: RFC 4960's, which is TCP Reno.
It halves its window on every loss and grows it by one packet per round trip, so on a path with a long round trip or
some random loss it never fills the pipe: on a 15 Mbit/s bottleneck with a 150 ms round trip it moved an eighth of what
the path carries without random loss, and a twentieth with 1 % loss (Measurements). Its other modules (HighSpeed TCP, H-TCP, RTCC) are
loss-based too. BBR models the path instead (the bottleneck's rate and the round trip without queues), paces at that
rate and keeps about two bandwidth-delay products in flight, so random loss and a long round trip barely touch it, and
it does not fill the router's queue the way Reno does.

usrsctp has no BBR. Its congestion control is pluggable (`sctp_cc_functions[]`, chosen per association by the default
module or `SCTP_PLUGGABLE_CC`), so it can have one.

## Decision

**1. A BBR module in the vendored usrsctp.** `SCTP_CC_BBR` (module 4) is BBRv1 as in Linux's `tcp_bbr.c`: a delivery
rate per acknowledged chunk (each DATA chunk is stamped when sent), a 10-round windowed maximum of it, a 10 s windowed
minimum round trip, the STARTUP, DRAIN, PROBE_BW and PROBE_RTT states, a window of twice the bandwidth-delay product
plus three packets, packet conservation in the first round of a recovery. It paces: a token bucket at the pacing rate
holds the window to what the rate allows by now, and a per-destination timer sends again when pacing, not the window,
held data back. Its differences from Linux, each explained in the file's opening comment:

- After a T3 timeout the window drops to 4 packets and comes back to what it was at the first new acknowledgement.
  SCTP has no RACK or tail-loss probe, so a lost retransmission waits for T3, and a T3 is not the path giving up.
  That acknowledgement also ends the timer's backoff and gives no rate sample (§ 4).
- PROBE_RTT holds half the bandwidth-delay product, as BBRv2 and v3 do, not 4 packets.
- The token bucket holds 15 ms of the pacing rate: usrsctp's timers tick every 10 ms.
- The long-term (policer) model is in since § 4, with longer intervals than Linux's. Linux's
  acknowledgement-aggregation allowance (2019) is in: Wi-Fi acknowledges in
  bursts, and without it the window, twice a bandwidth-delay product measured over a few milliseconds, empties
  between bursts and the estimate spirals down. The first real run with the tablet showed it (2.5 MB/s against
  Reno's 5.5 MB/s over the same Wi-Fi); the bench's Wi-Fi-like path reproduces it (0.5 MB/s without the allowance).
- SCTP's own fast recovery is entered as the RFC 4960 module enters it, so which chunks are struck and retransmitted is
  unchanged; only the window and the pacing are BBR's. Fast retransmissions are not paced (usrsctp sends them past the
  window).

The other modules behave as before: the two new hooks (`sctp_cwnd_chunk_sent`, `sctp_cwnd_pacing_timer`) are NULL in
them. The whole change against upstream is `ext/_patches/usrsctp-bbr.patch`; `ext/usrsctp/VENDORED.md` lists it.

**2. Every association both helpers create uses it.** Both set the stack's default module to 4 before the first peer
connection (`rtcSetSctpSettings`, `congestionControlModule`), for direct connections and the relay alike. The
congestion control is the sender's alone: nothing on the wire says which one runs, so a released helper and an updated
one interoperate, each sending with its own. A released peer's uploads to us stay Reno until it updates. The log line
"stream open, SCTP congestion control BBR" says which module a connection got. Test builds still take
`SZFRIENDS_TEST_SCTP` (Rust) or `SZFRIENDS_TEST_SCTP_CC` (Objective-C) to compare.

**3. Nothing else changes.**

- **LAN and direct Wi-Fi (TCP):** the kernel's default (CUBIC), unchanged. A LAN has no long round trip and little
  random loss, so BBR would gain nothing there; and the systems we run on do not offer it to an app anyway (macOS has
  CUBIC, NewReno and LEDBAT, the Boox tablet's Android kernel Reno and CUBIC, and Linux lets a process choose BBR only
  where an administrator allowed it).
- **Bluetooth (L2CAP):** unchanged. The link layer's credits pace it; there is no congestion control to choose.
- The host's WebSocket and the TURN control traffic carry no transfers.

**4. Through a VPN (amended 2026-12-04, the owner: "A VPN IS NOT AN EXCUSE FOR LACK OF P2P").** The owner's phone
(through his VPN) and Mac (around its own) connect directly, phone → VPN server → Mac, about 150 ms. Phone to Mac
moved 0.52 to 0.58 MB/s with stalls of 10 to 14 s. A probe over the same hole-punched path carried 0.90 MB/s of paced
UDP (0.6 MB/s with 1 % loss, 1 MB/s offered with 9 %), and plain TCP 0.71 MB/s with stalls of a second. A trace of
the sender found the cause in three steps:

- The path lets a burst through at several times what it sustains, then drops whole bursts (a policer): BBR's
  windowed maximum read 3 to 7 MB/s and paced at it, and each burst lost hundreds of chunks at once.
- So the tail of a flight was lost and only T3 found it. After a T3 every chunk outstanding is a retransmission, and
  usrsctp restores a doubled RTO only when a chunk sent once is acknowledged (Karn): the RTO stayed at 4 to 10 s
  through later losses, which were the stalls (chains of T3 at 0.8, 1.6, 3.2, 6.5 and 10 s).
- The acknowledgement that ended each T3 took in everything the receiver had reported over the episode against one
  round trip, a rate sample of several times the path's, which fed the first step.

The changes, all in `sctp_cc_bbr.c`: the acknowledgement that ends a T3 episode restores the RTO from the round trip
(srtt + 4 rttvar) and clears the path's error count, and gives no rate sample; and Linux's long-term model: once
two sampling intervals in a row lose at least 20 % at rates within a quarter of each other, BBR paces at their
average, gain 1, for 48 round trips, then probes again. Its intervals here are at least 4 round trips and 1 s (at most
4 s): over a few round trips this path's rate swung from a tenth to four times what it sustains. The bench has the
path as `vpn-policed` (150 ms, 1 % loss, a 1 MB bucket at 0.9 MB/s): 0.51 MB/s with a 5.0 s stall before, 0.80 MB/s
with 0.6 s at most after; the random-loss paths are unchanged (no interval there loses 20 %). On the owner's devices,
one run of about 12 s each way: phone to Mac 0.82 MB/s sent, Mac to phone 0.78 MB/s received while the Internet lane
had work, near what the probe's UDP carried; no RTO stall, the longest gap 2 s.

## Measurements

`path_bench` (ignored test in `szfriends-datachannel-sys`, `cargo test --release -p szfriends-datachannel-sys --test
path_bench -- --ignored --nocapture`): two real libdatachannel peers on loopback through a shaper per direction that
adds the one-way delay, drops at random, and serialises through a bottleneck with a 100 ms drop-tail queue. The
helpers' settings (1 MiB SCTP buffers, 1 MiB buffered in the channel), 20 s per run, one direction at full load.
"Queue" is the mean (95th percentile) time packets waited in the bottleneck's queue: what any other traffic, a call
or a message, waits behind the transfer.

| Path (round trip, random loss) | RFC 4960 (before) MB/s | Queue ms | BBR MB/s | Queue ms |
|---|---|---|---|---|
| LAN-like: 2 ms, 0 %, 12.5 MB/s | 11.91 | 65 (67) | 11.84 | 4 (4) |
| Wi-Fi-like: the same, answers in 20 ms bursts | 11.85 | 19 (31) | 11.73 | 30 (55) |
| 50 ms, 0 % | 1.77 | 61 (98) | 1.76 | 7 (15) |
| 50 ms, 1 % | 0.25 | 0.5 (1) | 1.75 | 9 (21) |
| 50 ms, 3 % | 0.17 | 0.5 (1) | 1.68 | 4 (13) |
| 150 ms, 0 % | 0.25 | 15 (99) | 1.67 | 9 (38) |
| 150 ms, 1 % | 0.08 | 0.4 (1) | 1.65 | 8 (38) |
| 150 ms, 3 % | 0.06 | 0.5 (2) | 1.44 | 5 (22) |
| 300 ms, 0 % | 0.86 | 5 (38) | 1.60 | 14 (72) |
| 300 ms, 1 % | 0.05 | 0.6 (2) | 1.26 | 11 (32) |
| 300 ms, 3 % | 0.03 | 0.7 (3) | 1.08 | 2 (8) |

The bottleneck is 1.875 MB/s (15 Mbit/s) apart from the LAN-like row. Throughput is over the whole 20 s, start
included; over the second half BBR moves 1.17 MB/s at 300 ms and 3 %, and 1.40 to 1.78 MB/s on every other path.
Reno's queue is near empty on lossy paths only because it hardly sends. On the LAN-like path BBR moves 0.6 % less and
keeps the queue at 4 ms instead of 65 ms, so a message sent during a transfer no longer waits behind it.

The "before" column is the same build with module 0, whose code path the change leaves alone (its hooks are NULL); an
unmodified build, run against the same module 0 under the earlier shaper below, differed only by run-to-run spread. The shaper's queue counts only what waits
for the bottleneck: an earlier version counted the packets in the one-way delay too and so capped every congestion
control at about 1.2 MB/s on the 300 ms paths.

## Alternatives considered

- **Another usrsctp module (HighSpeed TCP, H-TCP, RTCC).** All are loss-based: they back off on random loss as Reno
  does, only faster to regrow on clean long paths.
- **BBRv2 or v3.** They react to loss and ECN rates and coexist better with Reno flows, but are several times the code
  and still change. v1 with v2's PROBE_RTT is the proven core; the loss response can come later if a shared path shows
  BBR crowding out other traffic.
- **TCP_CONGESTION on LAN sockets.** See § 3: no gain on a LAN, and not available where we run.
- **Our own UDP transport (QUIC) with BBR.** ADR 0018's alternatives: a new stack on every platform for what one module
  in the stack we ship does.

## Consequences

- Internet transfers fill the path on long and lossy routes, and keep the bottleneck's queue short.
- Upgrading usrsctp means applying `ext/_patches/usrsctp-bbr.patch` again and running `path_bench` again.
- BBRv1 can take more than its share from Reno flows on the same bottleneck. A Friends transfer is one association per
  route (ADR 0018 § 6 keeps one lane on the relay), so this is one flow, not several.
