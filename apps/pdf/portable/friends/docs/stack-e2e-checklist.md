# Friends stack rebuild: the end-to-end run (ADR 0028)

One run, once, when integration lands; then fix, re-check only what failed, repeat. Not a suite: each line is a real
flow on real devices, about 10 to 15 s, a file sized to the route's rate. Record pass or fail, the rate, and one log
line per side ("session up … <route> over iroh … Friends protocol 3").

Devices: the owner's Mac (ShenzhenPDF, Shenzhen Files, Shenzhen 3D, all embedding helper 26120434 or later), the Boox
tablet (3D test APK with netsim), the owner's phone when handed over (3D test APK with netsim). Devices through
`/Users/raph/Projects/.worktrees/.device-locks/devlock.sh`. Conditions only through `friends/tools/netsim`, never
device settings.

## 1. The Mac switch

1. Handover: the installed helper hands over to 26120434; the log says the store was adopted with the Keychain key; no
   Keychain prompt.
2. History: every conversation and message is there in ShenzhenPDF's Friends; Files and 3D show the same.
3. One message each way with a friend; a file each way.

## 2. Mac and tablet (Friends protocol 3)

4. LAN over iroh, Mac to tablet and back.
5. Download here from the tablet (own device) and Get again from a friend.
6. Wi-Fi drop on the tablet mid-transfer (`drop-wifi`): continues on Bluetooth or the Internet within a few seconds,
   back on the LAN after `restore-wifi`, the file never restarts.
7. Internet only (`block lan`, `block p2p_wifi`, `block bluetooth` on both): Internet over iroh.
8. Relay only (direct blocked too): Relay over iroh through our relay, about 5 Mbit/s.
9. Bluetooth only: progress shows bytes from the first second on both sides.
10. Route icons: coloured while data moves, grey when available; the VPN shield where a route goes through a VPN.

## 3. Phone (when handed over)

11. Phone on Wi-Fi, LAN over iroh to the Mac.
12. `cellular on` mid-transfer, then `drop-wifi`: the same iroh connection moves to cellular (multipath), no restart.
13. Phone's VPN on as the owner keeps it: Internet direct, not relay, and the shield shows.
14. Phone in the background (HOME key once): the transfer keeps going or resumes when the app returns.

## 4. Released peers (protocols 1 and 2)

15. A released Mac helper (26.12.4-1, frozen tree or a second Mac account's test home) and the tablet's released-era
    behaviour (`SZFRIENDS_TEST_QUIC=0`): TCP on the LAN, data channel online, a file each way, protocol 2 in the logs.

## 5. Other hosts

16. Linux helper (ARM64 container): LAN over iroh with a Mac test home.
17. Windows helper (ARM64 VM) with the UDP rule: LAN over iroh; without it: protocol 2.
18. Android share from another app of an unreadable item: a short message, no crash.

## Run 2026-12-07

Mac test home "Stack test Mac" (helper 26120457 plus the relay block below, netsim) and the Boox tablet (3D test APK
2270, netsim); the owner's phone was not available. Rates are the receiver's bytes per 0.25 s sample over the
transfer; each "log" line is that side's own.

| Row | Result | Rate and notes | Log, Mac side | Log, other side |
| --- | --- | --- | --- | --- |
| 1 Handover | pass | Read only on the owner's Mac: build 26120435 took over the existing store with its history and key; every start since has served the next build (now 26120452), no Keychain prompt logged | `store made without an identity record (holds history: true): recording this key` | `serving build 26120452 (26.12.4)` |
| 2 History | pass | Read only: the store the helper serves holds 10 friends and 137 messages; ShenzhenPDF, Files and 3D all reach that one helper (pid 71094). The apps' windows were not opened | `session up #2 (Friend, LAN, we dialed) friend 23f3696f: Friends protocol 3` | (one helper for all three apps) |
| 3 Message and file each way | pass (test identities) | The owner's own data shows files sent since the switch but nothing received, so this ran between the Mac test home and the tablet: a message each way (both delivered), 80 MB each way as in row 4 | `transfer f6697354 to friend c55a930e via Internet #4: finished after 5.7 s, … 13.3 MB/s` | `… e2e row 3: tablet to Mac` received, status Delivered on the Mac's own message |
| 4 LAN over iroh | pass | Mac to tablet 80 MB in 4.4 s, 18.6 MB/s (LAN 52.5, Internet 28.6 MB: every path at once); tablet to Mac 80 MB in 4.6 s, 18.2 MB/s; longest pause 0.26 s | `session up #4 (Incoming, LAN over iroh, they dialed) friend c55a930e: Friends protocol 3, AES session` | `session up #0 (Friend, LAN over iroh, we dialed) friend 0b1701d2: Friends protocol 3, AES session` |
| 5a Download here from own device | pass (two Mac test homes) | Two loopback test homes joined as one person's computers (Friends ID, approve, 8-digit code), a third home as a friend. The friend sent 40 MB to the first computer; the second showed it "On Computer" with Download here, and fetched it: 41.9 MB in 0.3 s, identical copy. The pull took blocks from both holders, 19 from the own computer and 21 from the friend | Second computer: `pulled a file from 2 holders, blocks each: own device on LAN 19, friend on LAN 21; 41.9 MB in 0.3 s, 159.77 MB/s` | First computer: `a new computer joined this profile` |
| 5b Get again from a friend | pass | 60 MB received, deleted on the tablet, fetched again from the Mac: 18.7 MB/s | `transfer b125568b to friend c55a930e via Internet #4: finished after 3.4 s` | `pull b125568b after 2.0 s: 37.7 MB of 60.0 MB here (18.71 MB/s lately) … friend #0 on Internet` |
| 6 Wi-Fi drop | pass (check 3, run i, not re-run) | 50 MB, Wi-Fi dropped 6 s in: longest pause 0.5 s, same session, done 3.4 s after the drop | `session #10: now on Internet (dialed over the LAN, …)` | `transfer a986e6fb from friend 0b1701d2 via Internet #44: all bytes here … after 9.2 s` |
| 7 Internet only | pass | LAN, direct Wi-Fi and Bluetooth blocked on both: 60 MB in 3.3 s, 18.4 MB/s, all on Internet, longest pause 0.26 s | `transfer 1c5156ff to friend c55a930e via Internet #4: finished after 3.5 s, … 16.4 MB/s` | `transfer 1c5156ff from friend 0b1701d2 via Internet #0: all bytes here … 18.5 MB/s` |
| 8 Relay only | pass (check 4, run h, not re-run) | LAN, Bluetooth and Internet blocked 5 s mid-transfer: the relay carried on, longest pause 1.0 s; direct again 0.8 s after the unblock; same session | | |
| 9 Bluetooth only | not verified tonight | The only free radio is shared with Raph's helper. A Bluetooth lane formed once (2 MB in 5.7 s, 341 KB/s), but the relay could not be blocked then and carried about half. With the relay block added, no Bluetooth lane formed in three tries of 90 s: the Mac test home shares the Mac's radio with the owner's helper, and the tablet sees the Mac test home on the LAN only | `lane up #18 (Friend, Bluetooth, we dialed) friend c55a930e: lane of #4, Friends protocol 3` | `routes friend 0b1701d2: seen on [LAN], live None` |
| 10 Route icons | pass (check 1, not re-run) | At rest both icons slate; during a 50 MB transfer LAN green and Internet purple in three shots, slate after. No VPN on these devices, so the shield was not shown | | |
| 15 Released peers | pass | The released helper (26.12.4-1 tree, build 26120401) in a test home with the current one: 100 MB each way over TCP on the LAN, protocol 2. The tablet against the Mac test home with `SZFRIENDS_TEST_QUIC=0`: TCP on the LAN plus the data channel joining as Internet, 60 MB each way at 16.8 and 13.1 MB/s, protocol 2 on both sides | `session up #0 (Friend, LAN over TCP, we dialed) friend af3ed63e: Friends protocol 2, AES session` | released: `session up #1 (Incoming, LAN, they dialed) friend d8ac8bb3: … Friends protocol 2`; tablet: `session up #66 (Incoming, Internet, they dialed) friend 0b1701d2: Friends protocol 2` |
| 16 Linux helper | pass (relay, then direct) | loopback-peer in an ARM64 Linux container (colima) and a Mac test home, both on a local Friends host (the live host's six connections per address were in use). Through the container's NAT the session came up on the relay, then moved to a direct path between private addresses; the Mac then labels it Internet, while netsim counts the bytes as LAN. Mac to Linux 20 MB in 13.5 s, 1.4 MB/s; Linux to Mac 100 MB in 6.8 s, 13.9 MB/s. Both sides need `SZFRIENDS_TEST_REAL_NEARBY=lan`: without it a test home binds iroh to 127.0.0.1, so no direct path forms and the relay goes through the Mac's VPN at 35–580 KB/s. Re-run on current main (after build 26120464): Mac to Linux 100 MB at 27.8 MB/s, Linux to Mac 100 MB at 19.6 MB/s. Both took the paths through colima's NAT: the Mac's own 192.168.1.25 (LAN) and its Parallels adapters (Internet), with no loss. The relay was open and carried nothing, and the 1.4 MB/s did not come back | `session up #0 (Friend, Relay over iroh, we dialed) friend 727fd0a5: Friends protocol 3, AES session`, then `session #0: now on Internet (its connection moved)` | `session up #0 (Incoming, Relay over iroh, they dialed) friend 8fc74a5f: Friends protocol 3, AES session` |
| 17 Windows helper | pass after a fix | The Windows 11 ARM64 VM running the x86_64 helper the release ships (the VM has no clang for an aarch64 build), against a Mac test home, with the Mac's VPN on. Without the UDP rule: protocol 2 over TCP, 2000 MB Windows to Mac in 7.7 s, 247 MB/s; Mac to Windows 13.2 s, 145 MB/s. With the installer's rule: at first protocol 3 but over TCP, because iroh's sockets on the Mac were bound to the Wi-Fi beneath the VPN and could not reach the VM's network (fixed, below). After the fix: LAN over iroh both ways, Mac to Windows 1500 MB in 14.2 s, 100.5 MB/s; Windows to Mac 1500 MB in 32.2 s, 44.4 MB/s. About 250 MB of the 1500 counted as Internet: iroh also used a path to a public address | `session up #0 (Friend, LAN over iroh, we dialed) friend 4d4e5cd7: Friends protocol 3, AES session` (no rule: `session up #1 (Incoming, LAN, they dialed) …: Friends protocol 2`) | `session up #9 (Incoming, LAN over iroh, they dialed) friend 93db42f4: Friends protocol 3, AES session` (no rule: `no firewall rule admits UDP for Friends: protocol 3 is off`) |
| 18 Android share of an unreadable item | code-checked, not run (fixed) | A share whose items could not be opened sent nothing and said nothing. It now says "That file couldn’t be opened, so it wasn’t sent." (or how many were left out), and finishes without a crash | | |

Fixed during the run: `block relay` blocked nothing, because iroh's relay is its own transport, so a "Bluetooth only"
check still sent half its bytes through the relay. Test builds now count relay datagrams and drop them while the relay
is blocked (`vendor/iroh/src/szf.rs`, change 7).

Fixed for row 17: on a Mac whose VPN takes the default route, iroh's sockets go around it bound to the physical
interface, which cut them off from the Mac's other local networks (a VM's bridge, a second adapter), so those peers
fell back to TCP. Each private local network now gets its own socket on iroh's port, and iroh routes to it by prefix
(`szfriends-iroh/src/subnets.rs`; `vendor/iroh/src/szf.rs`, change 8). With the tablet over Wi-Fi, sessions still
come up LAN over iroh (a transfer with the tablet was not re-run on this build).

Row 4 re-run on build 26120462, after change 8: the tablet on APK 2271, both sessions LAN over iroh, protocol 3.
Mac to tablet 80 MB at 21.8 MB/s, tablet to Mac 80 MB at 19.3 MB/s, longest pause 0.26 s
(`transfer c5a1de85 to friend c55a930e via LAN #0: finished after 4.2 s, … 18.0 MB/s`).

### §3 (emulator)

Agent B. The emulator was not free: two other sessions' emulators ran all night, and all emulators share one radio
network, so rows 11 and 14 ran on the Boox tablet instead (3D test APKs 2269 and 2270, netsim). The Mac side was the
test home "Phone test Mac" (netsim helper built from e98f2c11 for row 14 and ac5bbaae for row 11, live host). Rates are the Mac's
received bytes per 0.25 s sample.

| Row | Result | Rate and notes | Log, Mac side | Log, tablet |
| --- | --- | --- | --- | --- |
| 11 LAN over iroh | pass (tablet) | Tablet to Mac 60 MB in 2.9 s, 20.0 MB/s, longest pause 0.27 s. Every path at once: 53.5 MB on the LAN, 10.6 MB on the Internet, 0.3 MB on the relay | `transfer 6332fd6d from friend c5b0efb5 via LAN #0: all bytes here, being checked and saved after 2.9 s, … 20.0 MB/s` | `session up #158 (Incoming, LAN over iroh, they dialed) friend 0b1701d2: Friends protocol 3, AES session` |
| 12 Cellular, then Wi-Fi dropped | not run: the emulator was in use by another session all night | Needs the emulator (the tablet has no cellular). Other sessions' emulators ran from 00:00 to past 04:00 with no free gap. Ready for the next run: AVD shenzhen_3d_test now boots android-35/google_apis (its old system image was removed), so the first boot needs `-wipe-data` and a fresh pairing | | |
| 13 Phone's VPN | not runnable on the emulator | | | |
| 14 HOME once | pass (tablet) | Tablet to Mac 150 MB. HOME pressed 3 s in (the launcher came to the front), the app opened again 9 s later. The transfer kept going in the background and finished on the same session: 9.5 s, 15.1 MB/s, longest pause 0.31 s | `transfer 37499bd4 from friend c5b0efb5 via Internet #0: all bytes here, being checked and saved after 9.2 s, … 15.5 MB/s` | `transfer 37499bd4 to friend 9f85c49f via Internet #41: finished after 9.5 s, 150000000 of 150000000 bytes this run, average 15.1 MB/s` |

The app's log is in a folder it owns, `/storage/emulated/0/Android/data/com.shenzhen3d.viewer/files/friends`
(`szfriends: log file in …`), and `adb pull` reads `friends.log` from there.

Fixed for row 11:
- Add by ID never completed between a phone and a Mac test home. The online attempt's incoming iroh connection could
  arrive before the attempt claimed it, so it went to the nearby handler and the attempt waited in vain. An incoming
  connection now waits up to 2 s for a claim while an attempt expects one (`szfriends-iroh` `expect`/`expected`).
- Each path of an iroh connection is drawn by where it runs. A path counts as LAN when the peer's address is on this
  side's IPv4 network or IPv6 /64, and mixed paths show both icons, each lit while it carries. The helper logs each
  change: `session #0: paths lan 192.168.1.25:65363 (carrying), internet 10.211.55.2:56495 (carrying), relay`.

Not a bug: the tablet did not find the Mac test home by LAN discovery until the test home got the `activate` intent,
which the Mac app sends when Friends opens. A test home driven only by netsim has no app to send it, so the check
script sends it first.

Relay, measured for row 16 (two Mac test homes, current main, LAN and Internet blocked on one live iroh connection):
the relay carried 0.9–1.5 MB/s, about 1.2 MB/s, which is its 10 Mbit/s per-client limit. CUBIC forced on the same path
carried the same (1.26 MB/s), so BBR is not holding the relay back. When a test home's iroh is bound to 127.0.0.1, its
relay connection does not go around the Mac's VPN and carries only 35–580 KB/s, with round trips of 0.3–3 s. A session
there that ended `Silent` had received no datagram at all for the 8 s limit.
