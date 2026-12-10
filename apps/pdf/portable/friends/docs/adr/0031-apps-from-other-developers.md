# ADR 0031: Apps from other developers

## Context

Other developers want Friends in their own Android apps, added like any library: one dependency, a few lines, their
own look. Two things stood in the way.

- **Getting it.** Our apps vendor Friends (android/tools/vendor.sh), which needs Rust, the NDK and Node.
- **The account.** ADR 0030 gives a phone one Friends account, held by the home app (SZ Files, then ShenzhenPDF).
  Its guests reach it over HomeService, guarded by a signature permission: only apps signed with our certificate can
  share it. An app from another developer would either be refused or, if it ran its own core, make a second account
  on the phone (a second ID, a second entry among the person's devices, two cores on the radios).

The account holds the person's private key, friends and messages. No app may reach it without the person's word.

## Decision

### 1. A published package

Friends for Android is published as one AAR, `engineering.casimir:shenzhen-friends:<version>` (android/package,
android/tools/package.sh): the Kotlin half, the facade, the Compose entry points, `libszfriends_android.so` for
arm64-v8a and x86_64, the panel's page and every licence notice (assets/friends-licenses). The version is the
helper build number (MAC_VERSION and MAC_BUILD: 26.12.8 build 14 is `26120814`), so a package names exactly one
Friends build, as an app's friends.lock does. Our apps keep vendoring.

It is released from the public repository casimir-engineering/shenzhen-friends, a mirror of this folder with its
history (tools/friends-mirror.sh): its gh-pages branch is the Maven repository
(`https://casimir-engineering.github.io/shenzhen-friends`, no login), and other developers never build Friends
themselves. Friends is licensed under the Apache License 2.0 alone, the protocol included.

The package's manifest is the Kotlin half's without the parts between its `home-only` markers: the signature
permission, HomeService, HomeActivity, GuestService and AccessActivity. An app from another developer is never a
home, and an app that declared the permission `app.shenzhen.friends.permission.HOME` with its own certificate would
stop our apps from installing beside it (Android refuses a second definition of a permission by another signer).

An app with the package is recognised by the missing HomeService (`FriendsHome.thirdParty`).

### 2. Finding the home

An app from another developer looks for the apps answering `app.shenzhen.friends.action.GUEST` (GuestService)
that are signed with one of `FriendsHome.SIGNERS` (our certificate, SHA-256 3CBA6BD5…04AD) and can be a home, in
ADR 0030's order (release builds before test builds). It asks the first for its `status`, which names the actual
home (a guest of ours answers with its home), and talks to that one. With no such app it runs its own core,
standalone, with its own account, as Shenzhen 3D does alone.

It trusts only our certificate as a home because the home sees everything the app sends: an app posing as a home
could read the app's messages.

### 3. Asking the person

When the home has no answer for the app, the app starts the home's `AccessActivity` for a result
(`app.shenzhen.friends.action.ALLOW`). The home identifies the app by the platform's calling package (never by
anything in the intent) and asks, in its own window over the app:

> **Let Shenzhen Friends example use your Friends account?**
> Shenzhen Friends example will see your friends and your conversations, and can send messages and files to your friends as
> you. Your account stays in SZ Files. You can take this back at any time in SZ Files, under Settings, Friends.
> App: com.example.shenzhenfriends · Developer certificate: CE74 0868 250F …

Allow / Don't allow. The answer is kept per package **and** signing certificate (`Access`): the same package
signed otherwise (another developer, a repackaged copy) is asked again. Our own-certificate apps never see this
prompt and keep ADR 0030 unchanged.

Against taps meant for the app underneath: Allow works only 0.7 s after the prompt shows, ignores touches through
another window, and the prompt hides other apps' overlays (Android 12 and later).

### 4. What an allowed app may do

GuestService (exported, no permission) checks the person's answer for the calling uid on every call and offers
less than HomeService:

- no account calls (describe's facts, export, files, retire): only where the home keeps pictures and its name;
- `connect` goes through a filter in the home: frames from the core pass unchanged; an intent from the app passes
  only if it is on a list (chats, files, friends, name and picture, Nearby, links, search, notifications) and every
  local path in it is one this app handed over or the core showed it. Joining or removing devices, renaming this
  device, Reset Friends, deleting history everywhere, the received folder, shared folders, accepting a friend's new
  key, turning Friends off and any intent added later are answered `not_allowed` ("You can do this in SZ Files.");
- `stage` always copies the app's open file: the home, which may read all of shared storage, never sends a path
  the app named;
- `uri` and `open` serve only files the core showed this app, pictures and the animal set;
- the home's own activity (for a permission dialog) comes as a PendingIntent the app in front starts.

So an allowed app acts as the person in their chats, as the prompt says, but cannot take the account away: it can
add no device, read no key and reset nothing.

### 5. Refused: Friends is off

A refused app runs no account. Its panel says "Friends is off in <App>. Your Friends account is kept in SZ Files,
and you chose not to let <App> use it." with **Ask again**, which shows the home's prompt again (the only way a
refused app is asked again). Closing the prompt without answering is the same, worded so, and asks again at the next
start.

Why not an account of its own: it would be the second account ADR 0030 removed: a new Friends ID from the server
(three per network address per day), friends seeing the person twice, two cores on the radios, files landing in two
places, and no clean way back to one account later (moving keys between developers' apps is out of the question).
"Off, until you say yes" is what the person chose.

### 6. Taking it back

The home's Settings › Friends lists "Other apps using your Friends account", each with Remove access (or Allow for a
refused one). Removing shuts the app's connections at once; its next connection is refused and its panel shows the
notice above. An app allowed again from Settings joins at its next start or Ask again.

### 7. The app's name

The app's `FriendsConfig.appName` reaches the home's core in its hello and words that connection's views
("Shenzhen Friends example keeps looking while it's open"). Friends never see an app's name: they see the person's name or ID,
and the phone's name among the person's devices. The server sees the home's check-ins (identity, Friends ID, the
Friends version), never which apps use the account, so it needs no list of apps and nothing changes there. A
standalone app (no home on the phone) checks in with an account of its own like any app, and counts against the
server's limit of three new IDs per network address per day.

## Consequences

- A third-party app with its own account from before a home was installed keeps that account on disk, unused,
  while it is a guest; it is not merged. It comes back if the home is removed.
- An app allowed in Settings while it shows "Friends is off" joins at its next start or Ask again, not by itself.
- Words the core writes for a guest about access name the home, which holds the permissions (Nearby's "Bluetooth
  access is off for SZ Files", seen in the guest): a phone's core knows the app it runs in (`Audience::home_app`).
  The rest of a guest's words name the guest.
- The home's certificate is pinned in the package: a new signing certificate for the home apps needs a new package
  version, and apps on older packages would stop finding the home.
- Not for iOS or desktop: iOS has no equivalent of a bound service between developers, and on a computer Friends
  is one helper all apps reach through PROTOCOL.md already, but no package for other developers exists there yet.

## Verification (2026-12-09)

On the emulator with SZ Files from this branch as home (its existing account, maroon-cubicle) and the example app
(then named Friends Sample, in android/sample; now examples/android) built from the package alone, signed with its own key (CE740868…F83A):

- the sample asked; the prompt appeared in SZ Files' window over the sample;
- Don't allow: the sample showed "Friends is off in Friends Sample" with Ask again, and still did after a restart;
  no account was made;
- Ask again, Allow: the sample showed the panel in its own colours with ID maroon-cubicle, SZ Files' ID;
- Delete history in the sample's Settings was refused by the filter (logged, nothing deleted);
- Remove access in SZ Files' Settings closed the sample's connection at once; the sample showed Friends off.
