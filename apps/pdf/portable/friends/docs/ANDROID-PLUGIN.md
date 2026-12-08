# Shenzhen Friends in your Android app

Friends adds chat, file sending and shared folders between people to a Kotlin + Compose app. You get one Gradle
module with everything inside (the core library, the Kotlin half, the panel's page) and a few Compose entry points
that take your app's colours, type and shapes.

## Five steps

1. **Copy the module in.** From a checkout of this repository:

   ```sh
   apps/pdf/portable/friends/android/tools/vendor.sh /path/to/your-app/friends-core
   ```

   It fills `friends-core/` and writes `friends-core/friends.lock` with the commit it came from. Run it again to
   update. Needs rustup with `aarch64-linux-android`, cargo-ndk, an NDK and node.

2. **Include it.** In `settings.gradle.kts` add `include(":friends-core")`; in the module that uses Friends add
   `implementation(project(":friends-core"))`. The library brings its own manifest entries, permissions and ProGuard
   rules.

3. **Install and start it** once, in your `Application` (or your app's start-up):

   ```kotlin
   FriendsHost.install(this, FriendsConfig(appName = "My App", linkScheme = "myapp"))
   FriendsHost.start()   // when an activity is up: Friends waits for one otherwise
   ```

   `appName` is what people see when Friends asks to open files in your app; `linkScheme` is your deep-link scheme.
   `openFormats` limits Open on received files to the extensions you handle.

4. **Show the panel** wherever it fits (a screen, a side pane, a bottom sheet):

   ```kotlin
   FriendsPanel(
       modifier = Modifier.fillMaxSize(),
       theme = FriendsTheme.fromMaterial(),          // your MaterialTheme, read where it is called
       options = FriendsPanelOptions(attachables = myDocs, openFile = ::openInMyApp),
       open = FriendsOpen.Conversation(id),          // optional: start in a conversation
       onClose = { navController.popBackStack() },
   )
   FriendsSettings(theme = ...)                      // Friends' settings, for your settings screen
   ```

5. **Add the native sheets** where your app sends things:

   ```kotlin
   FriendsSendSheet(title = "Send 3 files", onDismiss = { ... },
                    onPick = { person -> scope.launch { FriendsHost.sendFiles(person.id, files) } })
   FriendsPeopleSheet(title = "Share Photos", onConfirm = { ids -> ... }, onDismiss = { ... })
   ```

   `FriendsHost.badge` (unread count) and `FriendsHost.people` are flows for your own badges and pickers.

## Theming

`FriendsTheme.fromMaterial(colorScheme, typography, shapes, accent, onAccent, density, dark)` maps your Material
theme; every argument defaults to the current `MaterialTheme`, and Friends' accent is your `primary` unless you pass
another. Change single values with `copy`:

```kotlin
val base = FriendsTheme.fromMaterial()
val theme = base.copy(
    colors = base.colors.copy(surface = MyColors.background, sheet = MyColors.dialog),
    shapes = base.shapes.copy(avatar = FriendsAvatarShape.Rounded),
    layout = base.layout.copy(density = FriendsDensity.Compact),
)
```

`FriendsTheme.shenzhen(dark)` is Shenzhen 3D's own look. The panel is drawn in the theme's colours from its first
frame, and a new theme (light to dark, say) applies at once without reloading. Anything not covered below goes in
`extraCss`, CSS added after the theme.

| Kotlin | CSS variable | What it colours or sizes |
|---|---|---|
| `colors.bench` | `--szf-bench` | Behind cards and lists |
| `colors.surface` | `--szf-surface` | The panel's background |
| `colors.raised` | `--szf-raised` | Cards, menus, selected rows |
| `colors.inset` | `--szf-inset` | Text fields, wells |
| `colors.line`, `lineStrong` | `--szf-line`, `--szf-line-strong` | Dividers, field borders |
| `colors.ink`, `secondary`, `muted` | `--szf-ink`, `--szf-secondary`, `--szf-muted` | Text, from main to faintest |
| `colors.accent`, `accentWash`, `accentInk` | `--szf-accent`, `--szf-accent-wash`, `--szf-accent-ink` | Buttons, links, selection and the online dot; selected backgrounds and your messages; text on the accent |
| `colors.error` | `--szf-error` | Errors |
| `colors.onColor` | `--szf-on-color` | Initials on an avatar's colour, route icons on theirs |
| `colors.bubbleIn`, `bubbleOut`, `bubbleOutInk` | `--szf-bubble-in`, `--szf-bubble-out`, `--szf-bubble-out-ink` | Chat bubbles (default: raised, accent, onColor) |
| `colors.headerBackground`, `headerLine` | `--szf-header-bg`, `--szf-header-line` | The panel's top bar |
| `colors.sheet` | (native sheets only) | Send and people sheets (default: surface) |
| `colors.routeLan` … `routeRelay` | `--szf-route-lan`, `-p2p-wifi`, `-internet`, `-bluetooth`, `-relay` | Transfer progress, by connection |
| `type.fontFamily`, `monoFamily` | `--szf-font`, `--szf-font-mono` | Typefaces (CSS font lists) |
| `type.fontSize`, `fontScale` | `--szf-font-size`, `--szf-font-scale` | Body size; every other size scales with it |
| `shapes.xs`, `s`, `m`, `l`, `xl`, `pill` | `--szf-radius-xs` … `--szf-radius-xl`, `--szf-radius-pill` | Corner radii, smallest to largest |
| `shapes.avatar` | `--szf-avatar-radius` | Circle, Rounded or Square pictures |
| `shapes.bubble` | `--szf-bubble-radius` | Chat bubble corners |
| `layout.density` | `data-szf-density` | Compact (desktop-like) or Comfortable (touch sizes) |
| `layout.rowHeight`, `rowPadding` | `--szf-row-height`, `--szf-row-padding` | List rows |
| `layout.headerHeight` | `--szf-header-height` | The top bar |
| `layout.controlHeight`, `fieldHeight` | `--szf-control-height`, `--szf-field-height` | Buttons, text fields |
| `layout.elevation` | `--szf-shadow-panel`, `-menu`, `-popover`, `-float` | Shadows on (true) or flat (false) |
| | `--szf-touch-target` | Smallest tappable size (set by density) |
| `dark` | `data-theme` | Light or dark defaults for anything left unset |

The same variables theme the panel on the desktop: set them on `:root` in your page's CSS.
