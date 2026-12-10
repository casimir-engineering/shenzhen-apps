# Shenzhen Friends in your Android app

This page is for the apps that vendor Friends from this repository (SZ Files, ShenzhenPDF): they share the phone's
account as ADR 0030 says. Another developer's app uses the published package instead, and joins the account with
the person's leave (ADR 0031): its guide is [android/README.md](../android/README.md). The Theming section below
applies to both.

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

Pass your `MaterialTheme` and Friends looks like one of your own screens: `FriendsTheme.fromMaterial()` reads the
current `MaterialTheme` (or the `colorScheme`, `typography`, `shapes`, `accent`, `onAccent`, `density`, `dark` and
`backArrow` you pass) and takes from it

- the colours: your surfaces and containers, text and outline colours; your `primary` as Friends' accent (buttons,
  links, unread, selection) with `primaryContainer` behind accent text and your own messages; `secondaryContainer`
  for the selected tab;
- the type: `bodyMedium` for the body (following the system's font size), `titleLarge` for the list's title,
  `bodyLarge` for names in the list and what is typed, `labelLarge` for buttons and tabs, `titleMedium`'s weight for
  bold words;
- the shapes: your five corner sizes, and Material's per control (outlined fields `extraSmall`, cards `medium`,
  dialogs `extraLarge`, menus `extraSmall`, buttons, tabs and the search field round);
- Material's controls: a top bar with a back arrow before the title, a filled round search field with a magnifier,
  outlined text fields, Friends/Nearby as segmented buttons, 40 dp round buttons (filled for the main action,
  outlined for the others), flat tonal cards, switches in Settings, no shadows, touch sizes.

The back arrow does what the system's Back does on the list: it calls `onClose`, or your own Back handling when
`FriendsPanelOptions(handleBack = false)`. Turn it off with `fromMaterial(backArrow = false)` where Friends is not a
screen of its own (a side pane, a tab).

Change single values with `copy`, for what your app does differently:

```kotlin
val base = FriendsTheme.fromMaterial()
val theme = base.copy(
    colors = base.colors.copy(sheet = MyColors.dialog, dialog = MyColors.dialog, menu = MyColors.dialog),
    shapes = base.shapes.copy(menu = 12.dp, avatar = FriendsAvatarShape.Rounded),
    layout = base.layout.copy(headingHeight = 56.dp),
)
```

`FriendsTheme.shenzhen(dark)` is Shenzhen 3D's own look; it leaves every control token below unset, so the panel
keeps 3D's controls. The panel is drawn in the theme's colours from its first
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
| `colors.field`, `fieldLine`; `shapes.field`; `layout.fieldPadding`; `type.fieldSize` | `--szf-field-bg`, `--szf-field-line`, `--szf-field-radius`, `--szf-field-padding`, `--szf-field-font-size` | Text fields (default: inset, lineStrong, `s`) |
| `colors.search`, `searchLine`; `shapes.search`; `layout.searchHeight`, `searchPadding` | `--szf-search-bg`, `-line`, `-radius`, `-height`, `-padding` | The list's search field (default: the text fields') |
| `layout.searchIcon`, `searchIconSize`, `searchIconGap`; `colors.searchIcon` | `data-szf-search-icon`, `--szf-search-icon-size`, `--szf-search-icon-gap`, `--szf-search-icon` | A magnifier at the start of the search field (default: none; 20 dp, 10 dp, muted) |
| `layout.conversationSearchHeight` | `--szf-search-button-height` | A conversation's search field |
| `shapes.composer`, `layout.composerHeight` | `--szf-composer-radius`, `--szf-composer-height` | The message field |
| `layout.tabs` | `data-szf-tabs` | Friends/Nearby as two tabs (Plain) or one segmented control (Segmented) |
| `colors.tab`, `tabSelected`, `tabSelectedInk`, `tabLine`; `shapes.tab`; `layout.tabHeight` | `--szf-tab-ink`, `--szf-tab-selected-bg`, `--szf-tab-selected-ink`, `--szf-tab-line`, `--szf-tab-radius`, `--szf-tab-height` | The tabs (default: secondary, accentWash, accent) |
| `colors.buttonLine`; `shapes.button`; `layout.buttonHeight`, `buttonPadding` | `--szf-button-line`, `-radius`, `-height`, `-padding` | Buttons, and the native sheets' button corners |
| `colors.card`, `cardLine`; `shapes.card`; `layout.cardPadding` | `--szf-card-bg`, `-line`, `-radius`, `-padding` | Cards and banners in the list (default: raised, line, `m`) |
| `colors.dialog`, `dialogLine`; `shapes.dialog`; `layout.dialogPadding` | `--szf-dialog-bg`, `-line`, `-radius`, `-padding` | Confirmations (default: raised, lineStrong, `l`) |
| `colors.menu`, `menuLine`; `shapes.menu` | `--szf-menu-bg`, `-line`, `-radius` | A row's menu (default: surface, lineStrong, `m`) |
| `colors.footer`, `footerLine` | `--szf-footer-bg`, `--szf-footer-line` | The list's footer: your picture, ID, Add by ID (default: inset, line) |
| `type.headingSize`, `headingWeight`; `layout.headingHeight`, `headingPadding` | `--szf-heading-size`, `-weight`, `-height`, `-padding` | The list's title ("Friends") |
| `layout.backArrow`, `colors.headingIcon` | `data-szf-back`, `--szf-heading-icon` | A back arrow before the list's title (default: none; ink) |
| `type.rowTitleSize`, `rowTitleWeight` | `--szf-row-title-size`, `--szf-row-title-weight` | Names in the list |
| `type.labelSize`, `labelWeight` | `--szf-label-size`, `--szf-weight-label` | Buttons and tabs |
| `type.strongWeight` | `--szf-weight-strong` | Names, titles and other bold words |
| `layout.gutter`, `rowsGutter` | `--szf-gutter`, `--szf-rows-gutter` | The list's side margins; around its rows |
| `layout.toggles`, `colors.switchTrack`, `switchLine` | `data-szf-toggle`, `--szf-switch-track`, `--szf-switch-line` | Settings' on/off rows: checkboxes, or switches (on: accent and accentInk) |
| | `--szf-touch-target` | Smallest tappable size (set by density) |
| `dark` | `data-theme` | Light or dark defaults for anything left unset |

Each control token left unset falls back to the general token in brackets, so set only what differs. The same
variables theme the panel on the desktop: set them on `:root` in your page's CSS (the attributes on `<html>`).
