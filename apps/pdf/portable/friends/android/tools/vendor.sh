#!/bin/bash
# Copies Shenzhen Friends' Android library (docs/ANDROID-PLUGIN.md) into an app, from this monorepo checkout at the
# commit it has checked out, and records that commit in <module>/friends.lock:
#
#   <module>/build.gradle.kts, consumer-rules.pro        android/plugin's, and the other halves' rules
#   <module>/src/main/java      the Kotlin half (tauri/android/src/main/java), the Tauri API stand-in (android/shim),
#                               the facade (android/embed) and the plugin's Compose entry points (android/plugin/src)
#   <module>/src/main/res, AndroidManifest.xml
#   <module>/src/main/jniLibs/arm64-v8a/libszfriends_android.so   (core-rs/tools/android-so.sh)
#   <module>/src/main/assets/friends-panel/                     the panel's page (android/panel/build.sh)
#   <module>/licenses/                                          the notices for what is inside
#
#   apps/pdf/portable/friends/android/tools/vendor.sh [--no-so-build] [--dirty] <app's module folder, e.g. friends-core>
#
# The checkout must be clean (what is copied is exactly its commit), unless --dirty, for trying a change before
# committing it (the lock then says "-dirty" after the commit: never ship that). --no-so-build copies the library this checkout
# already built (apps/pdf/portable/build/friends/android/jniLibs) instead of building it again; it must be newer than
# the commit. Needs: rustup stable with aarch64-linux-android, cargo-ndk and an NDK (android-so.sh), and node with
# apps/3d's dependencies installed (in this checkout or in the repository's main checkout).
set -euo pipefail

build_so=1
dirty=0
while [ "${1:-}" = "--no-so-build" ] || [ "${1:-}" = "--dirty" ]; do
    if [ "$1" = "--no-so-build" ]; then build_so=0; else dirty=1; fi
    shift
done
dest=${1:?usage: vendor.sh [--no-so-build] [--dirty] <app module folder>}
mkdir -p "$dest"
dest=$(cd "$dest" && pwd)
friends=$(cd "$(dirname "$0")/../.." && pwd)
mono=$(cd "$friends/../../../.." && pwd)

commit=$(git -C "$mono" rev-parse HEAD)
if [ -n "$(git -C "$mono" status --porcelain --untracked-files=no)" ]; then
    if [ $dirty = 0 ]; then
        echo "$mono has local changes: commit them or use a clean checkout" >&2
        exit 1
    fi
    commit=$commit-dirty
fi
mac_version=$(sed -n 's/^MAC_VERSION ?= //p' "$mono/apps/pdf/portable/Makefile")
mac_build=$(sed -n 's/^MAC_BUILD ?= //p' "$mono/apps/pdf/portable/Makefile")
helper_build=$(echo "$mac_version" | awk -F. -v b="$mac_build" '{ printf "%02d%02d%02d%02d", $1, $2, $3, b }')

# The native library, arm64-v8a only: the apps ship for arm64 phones and tablets (and the arm64 emulators).
so=$mono/apps/pdf/portable/build/friends/android/jniLibs/arm64-v8a/libszfriends_android.so
if [ $build_so = 1 ]; then
    (cd "$friends/core-rs" && tools/android-so.sh arm64-v8a)
else
    [ -f "$so" ] || { echo "no built library at $so" >&2; exit 1; }
    built=$(stat -f %m "$so")
    committed=$(git -C "$mono" log -1 --format=%ct)
    [ "$built" -ge "$committed" ] || [ $dirty = 1 ] || { echo "$so is older than $commit: build it again" >&2; exit 1; }
fi

main=$dest/src/main
rm -rf "$main/java" "$main/res" "$main/jniLibs" "$main/assets/friends-panel"
mkdir -p "$main/java" "$main/jniLibs/arm64-v8a" "$main/assets"
cp -R "$friends/tauri/android/src/main/java/." "$main/java/"
cp -R "$friends/android/shim/." "$main/java/"
cp -R "$friends/android/embed/." "$main/java/"
cp -R "$friends/android/plugin/src/." "$main/java/"
cp -R "$friends/tauri/android/src/main/res" "$main/res"
cp "$friends/tauri/android/src/main/AndroidManifest.xml" "$main/AndroidManifest.xml"
cp "$friends/android/plugin/build.gradle.kts" "$dest/build.gradle.kts"
cat "$friends/tauri/android/consumer-rules.pro" "$friends/android/consumer-rules.pro" \
    "$friends/android/plugin/consumer-rules.pro" > "$dest/consumer-rules.pro"
cp "$so" "$main/jniLibs/arm64-v8a/"
# Licence notices: third-party code in the library, and Tauri's licence for the API stand-in (android/shim).
mkdir -p "$dest/licenses"
cp "$friends/ACKNOWLEDGEMENTS.txt" "$dest/licenses/"
cp "$mono/apps/3d/licenses/Tauri-plugins-LICENSE-APACHE-2.0.txt" "$mono/apps/3d/licenses/Tauri-plugins-LICENSE-MIT.txt" "$dest/licenses/"

# The panel's page: Friends' React panel (apps/3d/src/friends) in android/panel's page, one classic script and one
# stylesheet, so the WebView loads it from the APK's assets without a server.
"$friends/android/panel/build.sh" "$main/assets/friends-panel" > /dev/null

so_sha=$(shasum -a 256 "$main/jniLibs/arm64-v8a/libszfriends_android.so" | cut -d' ' -f1)
panel_sha=$(cd "$main/assets/friends-panel" && find . -type f | sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1)
cat > "$dest/friends.lock" <<EOF
# Written by the monorepo's apps/pdf/portable/friends/android/tools/vendor.sh; do not edit. What this module was
# copied and built from: refresh it with that script, never by hand.
url=https://github.com/casimir-engineering/shenzhen-apps
commit=$commit
helper_build_number=$helper_build
so_arm64_v8a_sha256=$so_sha
panel_sha256=$panel_sha
EOF
echo "Friends $commit (helper $helper_build) vendored into $dest"
ls -l "$main/jniLibs/arm64-v8a/libszfriends_android.so" "$main/assets/friends-panel"/*
