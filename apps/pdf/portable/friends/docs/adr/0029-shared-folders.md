# ADR 0029: Shared folders

Status: Proposed. Date: 2026-12-07.
Adds a negotiated extension: capability bit 12 and the SHARE frame (33) at session minor 4, a SHARE field on OFFER,
and the client protocol's `folders.share` family. Areas: wire (`szfriends-wire` types, rules, consts), session
(`channel_state.rs`, `transport.rs`), store (`destination_store.rs`: a copy's own folder), helper (`service/shares.rs`,
`shares_fs.rs`, `shares_grants.rs`, `nearby/inbound.rs`, `transfers.rs`), intents (`szfriends-core`
`intents/shares.rs`).
Client contract: PROTOCOL.md § Shared folders.

## Context

SZ Files (Android) lets a person share chosen folders with a friend, read-only and revocable: any folder, each with
its subfolders, or the app's virtual "Unified Download" (the newest downloads of every app on the phone, gathered from
many real folders). The friend sees "<Name>'s shared folders" and browses and copies from them as from a server. Every
other app runs the same core, so the extension belongs to Friends, between two helpers, and must never break released
peers (ADR 0024, PROTOCOL.md § Changing this protocol).

## Decision

**Grants, per friend, on this device.** The person names, per friend, the folders that friend may browse: a real
folder (an absolute path, resolved to its real path when granted), or a list (a name and absolute paths of files and
folders, which the app keeps current: "Unified Download"). Grants live in `<state dir>/shared-folders.json` (0600,
written whole and renamed), like `received-folder`: they name this device's own paths, so they never sync to the
person's other devices. Each folder has a random `folder_id` that stays while the folder stays granted. Revoking is
granting less: the next request for that folder is refused, and copies of it still queued or moving to that friend are
cancelled at once. A folder inside the Friends state directory is never granted, and a granted folder that holds it
never serves it.

**Negotiated.** Capability bit 12 (`CAPABILITY_SHARED_FOLDERS`), set with fast transfers by helpers that serve and
browse shared folders. SHARE (frame type 33, session minor 4) goes only to a peer whose handshake set bit 12, and one
arriving from a peer that did not is a protocol error (as BOOST, ADR 0019). A released helper never sets the bit, so
it never sees a SHARE frame nor the OFFER field below, and nothing it does changes: asking it gives the client
`friend_unsupported` at once. Only on IK sessions with a friend (never NN, never with one of the person's own
devices, never with someone who is not a friend).

**The SHARE frame** carries one field, SHARE (tag 58, 1 to 64,000 bytes): a compact JSON object with `op`. Requests
carry `q`, a random 16-hex id; answers carry `re`, the request's `q`.

| op | From | Fields | Answer |
|---|---|---|---|
| `roots` | browser | — | `roots`: `[{id, name, kind}]` (`kind` `folder` or `list`), possibly empty |
| `list` | browser | `root`, `path`, `from` | `list`: `entries` `[{name, kind, size, modified}]` (`kind` `file` or `folder`), `next` when more follow |
| `stat` | browser | `root`, `path` | `stat`: `entry` |
| `fetch` | browser | `root`, `path` | `fetch`: `files`, `bytes`; then one OFFER per file |
| `error` | owner | `code`: `not_found`, `not_allowed`, `too_many_files` | — |

`path` is relative to the folder: `/`-separated components, `""` for the folder itself. The owner refuses (as
`not_found`) any component that is empty, `.`, `..`, or holds `\` or NUL, resolves the result to its real path and
serves it only when that still lies inside the granted folder's real path, so a symbolic link can never lead outside.
Listings and folder copies leave symbolic links and anything but regular files and folders out. A list folder's top
level is its items by name (a repeated name gets " (2)"), listed in the list's order; below that, paths resolve
inside the item. A listing page holds what fits in one frame; `from` asks for the next. The owner reads a listing when
asked from 0 and serves the next pages from it for a minute. The client asks for everything (the friend's helper
gathers pages, at most 20,000 entries) or, with `browse_shared`'s `from`, one page at a time with no limit, so a long
folder shows its first page in one round trip.

**Bytes go as ordinary files.** `fetch` makes the owner offer each file to the friend through the outbox
(`offer_file`, as `send_files` does): the same OFFER, fast transfers, lanes, resume and route planner as any file,
with nothing new below the OFFER. Each OFFER of a copy carries the SHARE field too: `{"fetch": q, "path": rel}`,
`rel` the file's path under what was asked (its own name for a file; `<folder>/<sub>/<name>` for a folder). A folder
copy offers at most 10,000 files. The owner keeps which of its transfers are copies (`shared-folders-sent.json`), so
an offer sent again after a restart still carries the field. The friend's helper accepts such an offer at once only
when `q` is a copy it asked that peer for (whatever its automatic acceptance says), and publishes the file into the
destination the copy named, at `rel` after its own checks of `rel` (the same component rules; otherwise the bare file
name), never replacing anything (a clash gets " (2)", as received files do); without a destination, into the folder
received files go to. It keeps which transfers go where (`shared-folders-copies.json`) so a restart publishes them
there too. Copies show in the conversation as the files they are, on both sides.

**Client protocol** (helper capability `folders.share`): `set_shared_folders` and `list_shared_folders` for the
owner; `browse_shared`, `stat_shared` and `copy_shared` for the friend, each answered once the friend's device
answers (within 15 seconds, or `friend_offline`). PROTOCOL.md § Shared folders has the fields.

**The virtual folder** is the simpler equivalent of an app callback: the app gives the list's items with
`set_shared_folders` and sends it again when they change (debounced), so the core answers without the app, which on a
computer may not be running. An app that never sends a list shares no list.

## Alternatives considered

- **Pulls by blocks (ADR 0018 § 9.6) for the bytes.** Pulls copy a file the store already knows (a transfer, a
  synced file); a shared file is neither, so it would need a new kind of pull with its own tree and records. Offers
  already carry any file over every lane and resume across restarts.
- **The app answering each listing through the client protocol.** Needs a helper-to-client request the protocol does
  not have and an app that is running; the list given in advance needs neither.
- **Grants in the store.** A schema change for data that must not sync and is this device's paths; a file beside
  `received-folder` is what that setting already does.
- **The friend sending the path to every file it wants.** A folder copy would need one round trip per file and a
  listing of the whole tree first; one `fetch` lets the owner enumerate it.

## Consequences

- A friend still on a released app sees nothing new and is never asked; their friend's app says sharing needs them to
  update.
- A copy is visible in both conversations as files sent, so the owner always sees what a friend copied.
- Empty folders inside a copied folder do not arrive (nothing is offered for them).
- Grants survive Reset Friends only as paths: the friend's conversation id changes, so they no longer apply.
- A copy's offers go to the friend's device on the session the owner has with that friend; if the friend has several
  devices, another of them may get a file as an ordinary offer (it asks as any offer does).
- The owner reads and hashes each file as it offers it (as `send_files` does), a few files per pass of the loop, so
  a large copy starts while the rest is still being prepared.

## Verification

Functional, once: two helpers in test homes on one Mac; A grants a folder; B lists it, stats a file, copies a file
and a subfolder into a folder of its own, and the bytes match; a request for `../` and one through a symbolic link
out of the folder are refused; revoking makes the next listing `not_found`; a helper built from `main` before this
change still opens sessions with both and gets messages and files as before.
