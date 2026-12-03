# szdrive: synthetic clicks for ShenzhenPDF test builds

A ShenzhenPDF built with `SZPDF_TEST_DRIVER=1` takes clicks, keys, drops and screenshots from `szdrive`, without
Accessibility or Screen Recording permission. The input is delivered inside the app: the real pointer never moves,
the app never activates itself or raises a window during a request, and the general pasteboard is never touched
(drops use a private named pasteboard). It works on a window behind others.

**Test builds only.** Without the flag none of the driver is compiled in (`mac/SPDFMacTestDriver*.mm` are empty).
`tools/release.sh` refuses to run while `SZPDF_TEST_DRIVER` is set (in the environment or `MAKEFLAGS`), and
`make notarize` refuses it too. A driver-enabled app logs `ShenzhenPDF TEST BUILD with the szdrive test driver` at
start (`log show --predicate 'process == "ShenzhenPDF"' --last 5m | grep szdrive`).

## Build

```sh
make -C apps/pdf/portable mac-app SZPDF_TEST_DRIVER=1                # ad hoc signed, honours SZFRIENDS_STATE_DIR
make -C apps/pdf/portable mac-app SZPDF_TEST_DRIVER=1 MAC_BUILD=17 \
     MAC_SIGN_IDENTITY="Developer ID Application: …"                # to install over /Applications/ShenzhenPDF.app
```

`MAC_BUILD` sets the Friends helper's number (`<MAC_VERSION digits><MAC_BUILD>`, e.g. 26112917); raise it on the
command line only, above whatever is installed, so the new helper takes over. Quit the running app by bundle id
(`osascript -e 'tell application id "com.intuition.shenzhenpdf" to quit'`) before copying the app.

## The channel

The app listens on `$TMPDIR/szdrive/ShenzhenPDF-<pid>.sock` (folder 0700, socket 0600, peer checked to be the same
user). One JSON object per line each way: `{"cmd": "click", "label": "Send"}` → `{"ok": true, …}` or
`{"ok": false, "error": "…"}`. An `id` in a request is echoed back. `szdrive` finds the socket itself (`--pid` when
several test apps run).

Coordinates are points from a window's top-left corner, title bar included: a pixel of that window's `screenshot`
divided by its `scale`. An element is named by `id` (accessibility identifier), `label` (title, text or accessibility
label: exact first, then contained, any case), `class`, `role`, with `index` for the nth match and `window` (number or
title) to narrow it. A click on an element refuses if something else covers its centre (`force=true` clicks anyway).

| Command | Arguments |
| --- | --- |
| `ping` | the app's pid, version, build |
| `windows` | visible windows (popovers first): number, title, class, frame, key |
| `elements` / `find` | `elements` lists labelled/identified views (`all=true` for every view); `find` lists every match of the given name |
| `click`, `double-click`, `move` | an element or `window x y`; `mods=cmd,shift` |
| `right-click` | lists the context menu there; `pick=Title` runs that item (the menu never shows) |
| `drag` | from an element or point to `to=x=..;y=..` (or `to=label=..`), or by `dx dy` |
| `scroll` | `dx dy` in pixels (negative `dy` moves towards the end) at an element or point |
| `type` | `text=...` to the focused field (name an element to click it first); `insert=true` hands the text over as an input method does |
| `key` | `key=return` (tab, escape, delete, arrows, home, end, pageup, pagedown, space or one character), `mods=cmd` |
| `drop` | `files=/a,/b` onto the drop target under an element or point: `draggingEntered`, `draggingUpdated`, `prepareForDragOperation`, `performDragOperation`, `concludeDragOperation`, as a real drop |
| `screenshot` | `window=`, `out=path.png`: drawn by the app from the window's views |
| `wait` | (CLI) until an element matches, `timeout=10` |

## Example: send a file to a friend from the Friends panel

```sh
D=apps/pdf/portable/tools/szdrive/szdrive
$D windows
$D click class=SZFriendsTitleButton                 # opens the Friends panel (a popover)
$D wait label="Boox"                                # the friend's row
$D click label="Boox"                               # opens the conversation
$D drop class=SZFriendsComposerView files=~/Downloads/test.bin
$D wait label=Send && $D click label=Send
$D screenshot out=/tmp/after-send.png
$D key key=escape                                   # closes the panel
```
