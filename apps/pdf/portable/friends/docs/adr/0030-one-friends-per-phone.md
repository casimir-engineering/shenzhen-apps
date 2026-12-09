# ADR 0030: One Friends per phone

## Context

On a Mac every app with Friends uses one helper and one Friends home, so the person has one account whatever app
they open. On Android each app runs the core in its own process (ADR 0015 § 3, docs/android-embedding.md) and keeps
its home in its own private folder, so SZ Files, ShenzhenPDF and Shenzhen 3D on one phone are three accounts: three
IDs, three friend lists, three entries among the person's devices. The owner's rule: one account for all apps on the
phone.

All these apps are signed with the same certificate (SHA-256 3cba6bd5…04ad), so they can trust each other through the
platform. Their private folders cannot be shared, and `sharedUserId` is deprecated and cannot be added to an installed
app.

## Decision

**One app on the phone is the Friends home; the others are its guests.** The home runs the core, keeps the Friends
folder and the key, owns Nearby, notifications and the permissions. A guest runs no core: it speaks the client
protocol (PROTOCOL.md) to the home's core over a socket the home hands it, as a Mac app speaks to the helper. Its UI
is unchanged: the same frames, views and intents.

### 1. Finding the home

Each app's manifest (the shared Kotlin half, `tauri/android/src/main/AndroidManifest.xml`) declares:

- the permission `app.shenzhen.friends.permission.HOME`, `protectionLevel="signature"`, and uses it;
- `app.shenzhen.friends.home.HomeService`, exported, guarded by that permission, with the intent action
  `app.shenzhen.friends.action.HOME` and meta-data `szfriends.home` = `home` (the app can run the core from a
  service: the embedded library, `libszfriends_android.so`) or `guest` (a Tauri app, whose core starts only with its
  activity);
- `<queries>` for that action, so the apps see each other (Android 11 package visibility).

The service also checks each caller: `Binder.getCallingUid()`'s packages must hold this app's own signing
certificate (`PackageManager.hasSigningCertificate`), whatever the manifest says.

The candidates are the installed packages that answer the action, hold the same certificate and share this app's
test suffix (`com.intuition.szfiles.ana` pairs only with other `.ana` builds; release builds have none). **The home
is the first `home`-capable candidate in this order: SZ Files, ShenzhenPDF, then any other by package name.** SZ
Files first because shared folders (ADR 0029) are served by the home's core from real paths, and SZ Files is the app
people give all-files access. Every app computes the same answer from the same facts, so no election runs. When no
capable app is installed, a `guest`-only app (Shenzhen 3D alone) runs its own core as today: *standalone*.

The role is decided at each start and when a package is added, updated or removed (`ACTION_PACKAGE_ADDED`,
`REPLACED`, `REMOVED` while the app runs; at next start otherwise).

### 2. One account: the oldest wins

Before the home's core starts the first time as home, it asks every candidate for its account
(`HomeService.describe`): whether it has an identity, its Friends ID, when that identity was created (the store's
own record) and its number of friends. **The account kept is the oldest identity found.** When it lives in another
app, that app's home moves into the home app (§ 3). Every other identity on the phone is *retired*: its folder is
renamed `Friends.retired-<yyyymmdd-hhmm>` (key file beside it, same suffix) and never opened again; nothing is
deleted, so a retired account can be restored by hand. A guest never creates an identity: Start in a guest asks the
home.

### 3. Moving a home

`HomeService.export` (called by the home app on the app holding the account):

1. the source stops its core if it runs, and answers with its identity key in the clear (read through its own
   Keystore key) and a pipe from which the home reads its Friends folder as a tar stream;
2. the home writes it to a new folder, seals the key under its own Keystore key, and only then renames its own
   folder aside (retired) and puts the new one in place;
3. the home confirms (`exported(ok)`); the source then retires its own folder.

A failure at any step leaves both homes as they were. The identity is the same device of the same person, so friends
and the person's other devices see nothing change.

### 4. A guest's connection

`HomeService` is a bound service (`BIND_AUTO_CREATE`; the guest binds while it is in front or has Friends open, and
for as long as a transfer it started runs). Calls:

| Call | What it does |
|---|---|
| `connect(): ParcelFileDescriptor` | The home starts its core if needed, makes a socket pair, gives one end to the core (`SZFriendsNative.serve(fd)`: a new connection to its protocol server, newline-delimited frames both ways, closed when either side closes) and returns the other. The guest says hello on it. |
| `foreground(token, inFront)` | The guest came to the front or left. The core's grace period and Wake count the home itself and every guest: in front when any is. |
| `stage(name, fd): String` | Copies a file the guest opened into the home's `Outgoing/<uuid>/name` and answers its path there, for `send_files`. Paths the home can read itself (shared storage while it has all-files access, `readable(path)`) are sent as they are, without copying. |
| `uri(path): Uri` | A `content://` URI from the home's `FriendsShareProvider` for a received file, granted to the guest, so it can open or share it. |
| `activity(callback)` | The guest's way to show what only an activity can: when the home's Kotlin half needs one (a permission, the document picker) and has none attached, it asks the guest in front to start the home's own transparent `HomeActivity`, which the guest may do while it is in front. |

The facade (`SZFriends`) chooses by itself: `start` binds to the home when this app is a guest, otherwise loads the
core in-process as before; `send`, `foreground`, `stop` and the Listener behave the same in both roles. New calls:
`role()` (`home`, `guest`, `standalone`) and `prepareFiles(paths): List<String>` (unchanged paths for a home, `stage`
for a guest). `command` runs `share`, `pickFiles`, `sharedFiles`, `openUrl` in the guest's own activity and stages
or resolves through the home where a path crosses apps.

Notifications are the home's, and a tap opens the home app at `friends/conversation/<id>`.

### 5. Shenzhen 3D (Tauri)

3D is `guest`-only. As a guest, the plugin's link uses a connector over the descriptor `connect` returns (the
Kotlin half hands its number to Rust, which owns it from then on) instead of starting the embedded core. As a
standalone app it runs its core as today. As the source of a move (§ 3) it answers `export` from its Kotlin half
without its activity: the key through its Keystore, the folder from disk; its core, if running, is stopped first.

### 6. As built (2026-12-08)

Where the build differs from the above, and why:

- **Creation time** is the store's own `meta.created_at`, written when the store is made, which is when its identity
  is: nothing records the identity's own creation. `describe` reads it, the Friends ID (`profile.friends_id`) and the
  number of friends (`friends.relation = 2`) from `friends.sqlite` without the core, from a private copy of the store and
  its log, never the live files: a second SQLite in the core's process undoes the core's locks, and Android's, finding
  itself alone, deleted the log the core was writing to (writes after a describe were lost at the next process end).
  While the core runs, describe answers what it last read.
- **The folder travels as a zip stream** (`java.util.zip`, deflate level 1) instead of tar: Android has no tar in its
  platform library and the folder has no links or modes worth keeping.
- **Settle runs again only when the candidates changed** (a fingerprint of their packages and update times), not at
  every start: before the home's core first opens the account in a process, and while it runs, whenever an app is
  installed, updated or removed (the home watches the packages from its core's start, whatever started it: its own
  activity or a guest's bind), and when a guest connects after a settle that some app did not answer (an app the
  system would not start for the home's bind, as some phone makers' systems refuse, answers once it runs itself).
  Every candidate is asked, guest-only apps included: Shenzhen 3D's account is as likely to be the oldest as any.
- **Taking an account while the home's core runs**: the core closes its store as at exit, without releasing the
  identity at the host (`Service::close`, not Reset's `stop`), the folders are swapped (§ 3), and a core starts on
  the moved account; every connection, the home's own page and each guest's, gets goodbye `reset` and reconnects,
  as after Reset Friends (`PhoneService::reopen`, `SZFriendsNative.reopen`). Found on 2026-12-08: settled once per
  process, a home whose process outlived the updates (its foreground service keeps it) kept its own account while
  Shenzhen 3D, updated later, held the older one in its folder; the person's other devices know only the older one.
- **A home that is no longer the home** (an app earlier in the order was installed) stops its core on the package
  change; its guests reconnect to the new home, whose settle takes the account.
- **Shenzhen 3D standalone becomes a guest without a new start**: the Kotlin half watches the packages while 3D runs
  its own core and, as soon as a home is installed, stops that core (the same hook a move uses), whether or not 3D
  holds an account; the link reconnects through the home. It also checks once the hook is in place, before the core
  starts: a role read that failed (it is asked again for about ten seconds first) never leaves 3D running an account
  of its own beside a home. The other way, a guest whose home was removed, still waits for the next start.
- **The release apps are in `<queries>` by name as well as by `ACTION_HOME`**: Android sends a package's broadcasts
  only to apps that can see it, and an app with no `HomeService` yet (SZ Files 0.1) is not seen through the action,
  so its update to a version with one did not reach the watchers above.
- **describe never reads a running core's store**: the facts are read before the home's core starts (and kept after
  a move), since any descriptor on the live files closed in the core's process undoes SQLite's locks.
- **`retire`** is a call of its own (the identities that are neither kept nor moved), and **`open(path)`** (a
  read-only file in the home's `Friends/` or `FriendsAnimals/`) lets a guest show its friends' pictures, thumbnails
  and animals.
- **`stage(path, name, fd)`** takes the guest's path with the open file, so the home answers the path itself when it
  reads it (shared storage with all-files access) and copies only otherwise.
- **`uri(path)`** answers a copy in the home's cache, shared through `FriendsShareProvider` and granted to the calling
  app, as Share… already does: no app is ever handed a path into Friends' folder.
- **A halted core does not start again in the same process.** After a move or a retirement the app connects as a
  guest; if it should become home again (the home was uninstalled) it does so at its next start.
- **Order override for tests**: `debug.szfriends.home` (a system property, read only by test-suffixed or debuggable
  builds) puts one app first, so a home can be moved and moved back on a test phone without new identities.
- **The home's Kotlin half before any activity**: started by a guest's bind, it runs on a stand-in activity made from
  the application; dialogs and activities it starts go to the activity in front (`FriendsPlugin.uiActivity`), and the
  shim's launches wait for `HomeActivity` (`PluginManager.needActivity`).

### 7. Which account is kept, how it moves (2026-12-09)

Found on the owner's phone: Shenzhen 3D 0.2.12 (before this ADR, no `HomeService`) held his account, with his name,
friends and linked Mac; SZ Files 0.1 had made a new, empty one when he first opened Friends there. SZ Files as home
could not see 3D's account until 3D was updated, and then the move took 2 min 17 s, with SZ Files' Friends closed and
its panel showing the empty account: the source deflated every received file into a zip stream.

- **The account in use wins**, whatever the ages: a chosen name, friends, conversations or linked devices beat a
  fresh unnamed account. Between two in use, the one with more friends and conversations; age only breaks ties, then
  home order. `describe` answers `named`, `conversations`, `devices`, `identity` (the key) and `lastUsed` besides the
  creation time and friends; an app from before answers only those two, and counts as in use when it has friends.
- **Accounts put aside come back** when the account kept would be empty: `describe` lists the app's
  `Friends.retired-*` folders whose key its Keystore still opens (`retired`), the home's own included. One in use is
  restored (renames, in the home) or moved (from a guest's folder), the empty one put aside. Not after the person's
  Reset Friends: the home remembers the account the last settle kept (`kept`), and a home account other than that one
  was made on purpose, so what is aside stays aside. Of one identity aside in several places, the copy last written.
- **File by file**: `FILES(slot)` answers the secrets and a list of the files (a pipe of `size<TAB>path` lines; the
  staging folder `Outgoing/` is not part of the account), `FILE(slot, path)` one file opened read-only; the home copies
  each with `FileChannel.transferFrom` and checks its size. An app that refuses `FILES` (from before) is asked for
  the zip stream as before; that stream is now stored, not deflated.
- **Copied before the swap**: the files are written beside the home's folder (`Friends.incoming-*`) while the home's
  core keeps running; only the renames happen with its store closed (`reopen`). The panel shows "Bringing your
  Friends account over from <app>…" over itself meanwhile (`FriendsHome.notice`).
- **Interrupted moves**: the source keeps its folder until the home confirms (`exported`); partial copies an ended
  process left beside the home's folder are removed before the next one; the settle is not recorded, so the next
  start, app change or guest connection tries again.
- **An app too old to hand its account over**: a home with no account does not start its core (which would make an
  empty account) while a release app with Friends is installed that does not answer `ACTION_HOME`. The panel says
  "Update <app> first" and offers "Start a new account here"; an app change (its update) starts Friends again.

## Alternatives considered

- **Each app a device of the same person (auto-join, ADR 0012/0013).** Same friends through sync, no cross-app
  plumbing, but three cores, three radios and three devices listed for one phone; a friend's file reaches one of them.
- **`sharedUserId`.** Deprecated; cannot be added to installed apps without losing their data.
- **A separate Friends app.** One more install; every app would need it.

## Consequences

- Uninstalling the home app takes the account's folder with it; the next app becomes home with no account until it
  is set up again (or the person's other devices sync it back). Said in Settings on the home: "Friends for all your
  apps lives in <home app>."
- An identity created in another app before this change is retired if it is not the oldest; it stays on disk.
- Old app versions (no `HomeService`) are invisible to new ones and keep their own account until updated.
- A guest's received files are the home's; the guest opens them through `uri`.

## Verification

On the emulator with test-suffixed builds: ShenzhenPDF set up first; SZ Files installed → becomes home, takes PDF's
account (same Friends ID), PDF shows the same friends and chats as a guest; a file sent from PDF arrives at a friend;
a file received opens from PDF; Shenzhen 3D as guest shows the same account; uninstall SZ Files → PDF becomes home
with no account (Start offered).

2026-12-08, upgrade orders from SZ Files 0.1, ShenzhenPDF 0.2.0 and Shenzhen 3D 0.2.13 (each with its own account;
3D's the oldest) to builds of this branch, on the emulator with a friend on a second one. Every order ends on 3D's
account in SZ Files, the others' put aside, with no step from the person: SZ Files, PDF, 3D each opened in turn;
3D updated and running standalone, then SZ Files installed while it runs (3D stops its core and becomes a guest at
once), then PDF; PDF updated and home, 3D, then SZ Files installed while PDF runs (PDF stops and becomes a guest);
all three updated before any is opened, 3D opened first. All three show the same ID and friends, and a message from
the friend shows in each.
