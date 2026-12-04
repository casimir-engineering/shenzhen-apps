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
