# Shenzhen Friends for your Android app

Friends lets the people who use your app chat with their friends and send each other files: nearby over Wi-Fi,
Wi-Fi Direct and Bluetooth with no internet needed, and over the internet otherwise. People add each other in
person (Nearby) or by a short Friends ID made of words. Messages and files go directly between phones and computers,
end to end encrypted.

You add one dependency and a few lines of Kotlin, and Friends shows as a Compose panel in your app's own colours,
type and shapes. [examples/android](../examples/android) shows the few lines it takes in a small app.

## Requirements

- An Android app in Kotlin with Jetpack Compose and Material 3.
- `minSdk` 29 (Android 10) or later, `compileSdk` 36, Android Gradle Plugin 8.x, Java 17.
- Phones and tablets with 64-bit ARM (`arm64-v8a`); `x86_64` is included for emulators on Intel computers.

## 1. Add the dependency

In `settings.gradle.kts`, add the repository Friends is published in (public, no account or token needed):

```kotlin
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven("https://casimir-engineering.github.io/shenzhen-friends")
    }
}
```

In your app module's `build.gradle.kts`:

```kotlin
dependencies {
    implementation("engineering.casimir:shenzhen-friends:26120815")
}
```

The version is Friends' build number (year, month, day, build): a higher number is a newer Friends. The library
brings its manifest entries, its permissions, its ProGuard/R8 rules and its native code; there is nothing to copy.

## 2. Install and start it

Once, in your `Application`:

```kotlin
class MyApp : Application() {
    override fun onCreate() {
        super.onCreate()
        FriendsHost.install(this, FriendsConfig(appName = "My App", linkScheme = "myapp"))
    }
}
```

- `appName` is how Friends names your app in its own words ("My App keeps looking while it's open"). Your users'
  friends never see it.
- `linkScheme` is the scheme of the links Friends' notifications open: `myapp://friends` and
  `myapp://friends/conversation/<id>`. Add a `VIEW` intent filter with `<data android:scheme="myapp" />` to your
  launcher activity.
- `openFormats` (optional) limits Open on received files to the extensions your app handles.

Then start it once your launcher activity shows its first frame:

```kotlin
setContent {
    MyTheme {
        LaunchedEffect(Unit) { FriendsHost.start() }
        // ...
    }
}
```

Friends attaches to your launcher activity by itself. Declare `android:configChanges` for orientation, screen size
and dark mode on that activity (as in the example): Friends' dialogs belong to the first activity it saw.

## 3. Show the panel

Wherever it fits in your app (a screen, a tab, a side pane, a bottom sheet):

```kotlin
FriendsPanel(
    modifier = Modifier.fillMaxSize(),
    theme = FriendsTheme.fromMaterial(),   // your MaterialTheme, read where this is called
    onClose = { /* Back, or the arrow before the title, left the panel's list: close it */ },
)
```

The panel has its own top bar, with a back arrow before the title that does what the system's Back does on the list.
Where the panel is not a screen of its own (a side pane, a tab), turn the arrow off with
`FriendsTheme.fromMaterial(backArrow = false)`.

And Friends' settings in your settings screen:

```kotlin
FriendsSettings(modifier = Modifier.fillMaxSize(), theme = FriendsTheme.fromMaterial())
```

`FriendsTheme.fromMaterial()` takes your colour scheme (your `primary` is Friends' accent), your typography and your
shapes, and uses Material's controls (a round search field with a magnifier, outlined fields, segmented tabs, round
buttons). Change single values with
`copy`; every token and the CSS variable it sets is listed in
[docs/ANDROID-PLUGIN.md § Theming](../docs/ANDROID-PLUGIN.md#theming).

More, when you want it:

- `FriendsPanel(open = FriendsOpen.Conversation(id))` opens a conversation (for example from `FriendsHost.pendingOpen`,
  set when a notification is tapped);
- `FriendsPanelOptions(attachables = ..., openFile = ...)` lets people attach your app's documents with `#` and open
  received files in your app;
- `FriendsSendSheet` and `FriendsPeopleSheet` are native sheets for "send this to a friend" in your own screens,
  with `FriendsHost.sendFiles(personId, files)`;
- `FriendsHost.badge` (unread conversations) and `FriendsHost.people` are flows for your own badges and pickers.

## Permissions

They are in the library's manifest and merged into yours. None is asked at launch:

- internet and network state: always (no prompt);
- Bluetooth ("Nearby devices"), and on Android 11 and earlier location for Bluetooth scanning: asked when the
  person opens Nearby;
- notifications (Android 13 and later): asked with them;
- a foreground service (`specialUse`, "Stay reachable to friends"): only while the person turns on "Stay reachable
  in the background" in Friends' settings;
- `REQUEST_INSTALL_PACKAGES`: lets a received app (APK) open in the system installer. If your app store policy does
  not allow it, remove it in your manifest with
  `<uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" tools:node="remove" />`;
  received APKs then open from the share sheet instead.

Friends also adds "Send to a friend" to the system's share sheet, under your app's icon.

## One Friends account per phone

A person has one Friends account per phone, whichever apps they use it in. It is kept by the **Friends home**:
SZ Files or ShenzhenPDF, free apps for Android, when one of them is installed.

- **When a home is installed**, your app uses that account, but only once the person allows it. The first time
  Friends starts in your app, the home app shows its own question over your app:

  > Let My App use your Friends account?
  > My App will see your friends and your conversations, and can send messages and files to your friends as you.
  > Your account stays in SZ Files. You can take this back at any time in SZ Files, under Settings, Friends.

  with your package name and the start of your signing certificate's SHA-256. The answer is remembered for your
  package **and** signing certificate: a build signed with another key is asked again.

  - **Allow**: your panel shows the person's friends and conversations at once, the same as in the home app.
  - **Don't allow**: Friends is off in your app. The panel says so, with an **Ask again** button that shows the
    question again. Your app never gets an account of its own while a home is installed.
  - The person can remove your app's access, or allow it later, in the home app's Settings › Friends. Removing it
    closes your app's connection at once.

  Your app acts as the person in their chats, but some things stay in the home app: adding or removing their other
  devices, Reset, deleting history on every device, where received files are saved, and shared folders. Your app
  can only send files it can read itself (they are copied to the home), and only opens received files Friends shows
  it.

- **When no home is installed**, Friends runs inside your app with an account of its own. If a home is installed
  later, your app asks to use the home's account instead; the account it had stays on the phone, unused, and is not
  merged.

Nothing in your code changes between these cases: `FriendsHost` and the panel behave the same.

## The server

Friends uses a small server to give out Friends IDs, to let friends find each other over the internet, and to relay
what cannot go directly. It is run by Friends' maintainers, needs no key or sign-up from you, and never sees
messages or files in the clear. It does not know which apps use Friends.

Its limits, per network address (the public address your users' phones come from):

- 3 new Friends IDs a day. A phone makes one ID the first time Friends starts there (in the home app or, without
  one, in your app). If you test on many fresh emulators or phones behind one office connection, you will reach it:
  reuse test devices rather than wiping them.
- connections per address are limited too; normal use stays far below that.

## Size

About 5 MB per ABI after compression (the native core), plus about 0.3 MB for the panel. If you ship for phones
only, keep just `arm64-v8a`:

```kotlin
android { defaultConfig { ndk { abiFilters += "arm64-v8a" } } }
```

## Licence

Friends is licensed under the Apache License 2.0 ([LICENSE](../LICENSE), [NOTICE](../NOTICE)). It includes
third-party software under permissive licences, and libdatachannel and libjuice under the Mozilla Public License 2.0;
all notices are in the library at `assets/friends-licenses/` (LICENSE, NOTICE, THIRD-PARTY-NOTICES.txt). Show them in
your app's licences screen, or ship those files with it.

## Not supported yet

- iOS, macOS, Windows and Linux apps from other developers: the package is for Android only.
- Your app as a Friends home for other apps: only SZ Files and ShenzhenPDF can be one.
- Merging an account your app made before a home was installed into the home's account.
- An app allowed again in the home's Settings while your app shows "Friends is off" joins at its next start or when
  the person taps Ask again.

## Example

[examples/android](../examples/android) only shows how to add Friends to an app: an app of two tabs (Friends and
Settings) in its own colours, using nothing but the published library and signed with its own key. Build it with
`./gradlew :app:assembleDebug` in that folder. To see the question and the shared account, install SZ Files on the
same phone or emulator first.
