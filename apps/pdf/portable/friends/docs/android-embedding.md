# Friends in an Android app without Tauri

For an Android app written in Kotlin (SZ Files) that wants Shenzhen Friends with its own UI. The app gets the same
core Shenzhen 3D runs on Android (the Tauri plugin's embedded mode, `tauri/README.md` § Phones), in its own process,
and speaks the client protocol to it ([PROTOCOL.md](../PROTOCOL.md)): it sends `hello`, subscribes to views and sends
intents; the core sends welcome, replies and snapshots. Nothing is written twice: the Rust side compiles the plugin's
own phone files, and the Kotlin side is the plugin's own Kotlin classes, unchanged.

| Piece | Where | What it is |
|---|---|---|
| `libszfriends_android.so` | `core-rs/crates/szfriends-android` | The core, its protocol server and the JNI bridge |
| Friends' Kotlin half | `tauri/android/src/main/java`, `res/`, `AndroidManifest.xml`, `consumer-rules.pro` | Keystore, Nearby (NSD, Bluetooth LE, Wi-Fi Direct), notifications, sharing, downloads: as in Tauri apps |
| Tauri API stand-in | `android/shim` | The part of Tauri's Android API the Kotlin half uses (Tauri's own code, Apache-2.0 or MIT, notices kept) |
| Facade | `android/embed` (`app.shenzhen.friends.embed`) and `android/consumer-rules.pro` | What the app calls |

## Gradle

A library module of its own, say `:friends-core`, compiles those folders where they are. `szfriendsDir` is the
monorepo's `apps/pdf/portable/friends` (a Gradle property: `gradle.properties` or `~/.gradle/gradle.properties`), and
the module that uses Friends adds `implementation(project(":friends-core"))`.

```kotlin
plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
}

val friends = file(providers.gradleProperty("szfriendsDir").get())

android {
    // FriendsPlugin.kt is in this package and uses its R (the notification icon, the share paths).
    namespace = "com.shenzhen.friends"
    compileSdk = libs.versions.compileSdk.get().toInt()
    defaultConfig {
        minSdk = libs.versions.minSdk.get().toInt()
        consumerProguardFiles(
            friends.resolve("tauri/android/consumer-rules.pro"),
            friends.resolve("android/consumer-rules.pro"),
        )
    }
    sourceSets.getByName("main") {
        java.srcDirs(
            friends.resolve("tauri/android/src/main/java"),
            friends.resolve("android/shim"),
            friends.resolve("android/embed"),
        )
        res.srcDirs(friends.resolve("tauri/android/src/main/res"))
        manifest.srcFile(friends.resolve("tauri/android/src/main/AndroidManifest.xml"))
        jniLibs.srcDirs(friends.resolve("../build/friends/android/jniLibs"))
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    // No androidx.appcompat here: android/shim names AppCompatActivity ComponentActivity (a type alias), so an app
    // with a platform theme hosts Friends.
    implementation(libs.androidx.core.ktx)
    implementation("androidx.activity:activity:1.11.0")
}
```

This is the module that was compiled (`compileReleaseKotlin`, `assembleRelease`) against SZ Files' versions (AGP
8.13, Kotlin 2.2.20, SDK 36, minSdk 29) on 2026-12-07.

## Manifest

The library's manifest merges into the app's: the network, Wi-Fi, Bluetooth (location only through Android 11),
nearby Wi-Fi, notification, foreground-service and boot permissions; `ShareActivity` ("Send to a friend" in the
share sheet); `ReachableService` (Stay reachable in the background, a `specialUse` foreground service);
`BootReceiver` and `ReplyReceiver`; and `FriendsShareProvider` at `${applicationId}.szfriends.share`, beside any
FileProvider of the app's own. Bluetooth is asked for only when the person opens Friends, never at launch.

The activity should be `singleTask` and handle its configuration changes (SZ Files' `MainActivity` already does):
Friends shows its dialogs on the first activity attached, as in a Tauri app.

A notification's tap opens the launcher activity with `ACTION_VIEW` on `<linkScheme>://friends/conversation/<id>`
(or `<linkScheme>://friends`): open Friends there. The core hears the tap itself.

## Kotlin API

`app.shenzhen.friends.embed.SZFriends`:

| Call | Meaning |
|---|---|
| `attach(activity: ComponentActivity)` | In `onCreate`, each time an activity is created: result launchers, lifecycle and new intents reach Friends |
| `start(config: Config, listener: Listener): Boolean` | Loads the library and starts the core once per process; returns at once |
| `send(frame: String): Boolean` | One client-protocol frame (a JSON object); false, and dropped, while no connection is open |
| `foreground(inFront: Boolean)` | The app came to the front or left; `attach` already reports the activity's start and stop |
| `command(name, args: JSONObject, done)` | Friends' own platform commands for the app's UI: `share` {path}, `pickFiles` {folder}, `sharedFiles` {folder}, `openUrl` {url} |
| `stop()` | Closes the app's connection; the core lives as long as the process, and `start` connects again |

`SZFriends.Config(appName, linkScheme, testHome = null)`: the app's name (in the background notification's words),
its URL scheme (notification taps), and a test run's own Friends home, honoured only by a library built with
`SZFRIENDS_TEST_HOMES=1` (a test home keeps its key in a 0600 file, as the `befriend` tool seeds it).

`SZFriends.Listener`: `onConnected()` (say hello, then subscribe), `onFrame(frame: String)`, `onUnavailable()`
(Friends cannot run here: its private folder could not be made).

The hello is the one PROTOCOL.md § Handshake gives, with `client.url_scheme` set to the link scheme,
`embedded_helper` null, and the capability `files.share` among the app's (received files go to the share sheet;
Settings says "this device").

Attach and shared files: stage into a new folder under `noBackupFilesDir/Friends/Outgoing/`, run `pickFiles` or
`sharedFiles` with it, and send the `[{path}]` it answers with `send_files`, as the plugin does.

## Threading and lifecycle

- The Listener is called on a thread of the core's: hand frames to the main thread for the UI.
- `start`, `send`, `foreground` and `stop` never wait on the core, so the main thread may call them.
- Friends' platform commands run on the main thread, as in Tauri, and some answer later (the document picker, the
  Save… or Share… dialog): never block the main thread waiting on Friends.
- Leaving the foreground starts a 20-second grace period; after it the core makes received bytes durable and sleeps,
  and wakes when the app comes back (unless Stay reachable in the background is on).
- Reset Friends and a restored phone's Start again close every connection: `onConnected` comes again, and the app
  says hello and subscribes anew.

## Where Friends keeps its files

All in `Context.getNoBackupFilesDir()`, which Auto Backup and device transfers skip: `Friends/` (the store and its
files), `FriendsKeys/identity.sealed` (the key, AES-GCM under a non-exportable Android Keystore key, the alias as
associated data; a file whose Keystore key is gone reads as absent, so a restored phone is offered Start again) and
`FriendsAnimals/`. Received files go to the public Downloads through MediaStore (Android 10 and later, no
permission). The log file is in `friends/` inside the first of the app's external folders it can write to, which
`adb pull` reads.

## Size

Measured on 2026-12-07 with `core-rs/tools/android-so.sh` (phone profile, `phone.toml`, NDK 28, online and QUIC):

| ABI | `libszfriends_android.so` | gzip -9 |
|---|---|---|
| arm64-v8a | 9,101,592 bytes (9.10 MB) | 4,994,462 bytes (4.99 MB) |
| x86_64 | 10,821,888 bytes (10.82 MB) | 5,252,845 bytes (5.25 MB) |

The same day `core-rs/tools/embedded-size.sh` measured the core as Tauri's phones link it at 8.93 MB on arm64 (4.92 MB
deflated; 7.16 MB nearby only): the JNI bridge and the phone code around the core add about 0.17 MB. Both are over ADR
0015 § 12's 5 MB since QUIC (iroh) came in; the README's 4.85 MB predates it. The Kotlin half adds its classes, two
resources and no library beyond androidx core and activity.

## Rebuilding

```sh
apps/pdf/portable/friends/core-rs/tools/android-so.sh                 # arm64-v8a
apps/pdf/portable/friends/core-rs/tools/android-so.sh arm64-v8a x86_64 # and the emulator's
```

It writes `apps/pdf/portable/build/friends/android/jniLibs/<abi>/libszfriends_android.so` (or
`$SZFRIENDS_ANDROID_OUT/<abi>/`), the folder the module's `jniLibs` names, and prints the sizes. It needs rustup's
stable toolchain with the Android targets, cargo-ndk and an NDK in `~/Library/Android/sdk/ndk` (or
`ANDROID_NDK_HOME`). Test builds only: `SZFRIENDS_TEST_HOMES=1` (honours `Config.testHome`) and
`SZFRIENDS_TEST_NETSIM=1` (the network-conditions tool; its Kotlin side is `tauri/android/src/netsim/java`, which the
module then adds to its sources). Rebuild after any change to the core or to the plugin's phone files.
