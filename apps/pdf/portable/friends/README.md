# Shenzhen Friends

Shenzhen Friends lets people send messages and files to their own devices and to their friends: nearby over Wi-Fi,
Wi-Fi Direct and Bluetooth with no internet needed, and over the internet otherwise. People add each other in person
or by a short Friends ID made of words. Messages and files go directly between devices, end to end encrypted; a
small server hands out IDs, helps devices find each other over the internet and relays what cannot go directly,
without seeing what is sent.

It is an open protocol and an Android library, licensed under the Apache License 2.0.

## The protocol

- **[PROTOCOL.md](PROTOCOL.md)**: the client protocol, the contract between the Friends core and every app that
  shows Friends (versioned newline-JSON over a local socket: snapshots to draw, intents to send).
- Between devices: [ADR 0001](docs/adr/0001-session-protocol.md) (sessions, Noise),
  [ADR 0024](docs/adr/0024-friends-protocol-1-and-2.md) (what devices speak to each other, versions 1 and 2),
  [ADR 0028](docs/adr/0028-one-core-one-ip-transport.md) (one core, one IP transport) and the other
  [decision records](docs/adr/README.md), which say what each part does and why. `fixtures/` holds the frames,
  intents and snapshots the protocol tests check against.

## Friends in your Android app

Add one dependency and a few lines of Kotlin, and Friends shows as a Compose panel in your app's own colours:

```kotlin
// settings.gradle.kts
repositories { google(); mavenCentral(); maven("https://casimir-engineering.github.io/shenzhen-friends") }

// app/build.gradle.kts
dependencies { implementation("engineering.casimir:shenzhen-friends:26120815") }
```

The guide is [android/README.md](android/README.md): setup, the panel, permissions, how the person's one Friends
account is shared with your app, the server's limits. [examples/android](examples/android) only shows how to add
Friends to an app; it is not an app to use.

The library is prebuilt: you never need to build Friends yourself. Only Android is supported for other developers'
apps today.

## What is in this repository

This repository is the `apps/pdf/portable/friends` folder of
[shenzhen-apps](https://github.com/casimir-engineering/shenzhen-apps), with its history, published as it changes.
The library is built and released from there, because it also needs what lives beside this folder: the vendored
libdatachannel and libjuice (`apps/pdf/ext`), the panel's sources (`apps/3d/src/friends`) and the server
(`apps/pdf/portable/server/friends`). Paths in the documents that leave this folder point into that repository.

| Folder | What it is |
|---|---|
| `core-rs/` | The Rust core: identity, store, transports, sessions, the client protocol |
| `android/` | The Android library: Kotlin half, Compose panel, packaging ([guide](android/README.md)) |
| `examples/android/` | A minimal app showing how to add the library |
| `docs/` | [How it is built](docs/ARCHITECTURE.md), the decision records |
| `tauri/` | The Tauri plugin for desktop apps, and the Kotlin half of the Android library (`tauri/android`) |
| `service/`, `client/`, `mac/`, `gtk/` | The Mac helper, the C client library, the AppKit and GTK views |
| `avatars/` | The animal set friends pick their picture from |

## Licence

Apache License 2.0: [LICENSE](LICENSE) and [NOTICE](NOTICE). Third-party software and its licences:
[ACKNOWLEDGEMENTS.txt](ACKNOWLEDGEMENTS.txt).
