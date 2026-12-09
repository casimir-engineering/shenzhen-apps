#!/bin/bash
# Builds Shenzhen Friends' Android library as one AAR for apps from other developers (ADR 0031) and writes it, with its
# POM and sources, into a Maven repository folder as engineering.casimir:shenzhen-friends:<version>. Publishes nothing: the
# repository is a folder on this Mac (publish.sh pushes one when the owner says so).
#
#   apps/pdf/portable/friends/android/tools/package.sh [--no-so-build] [--dirty] [--repo <folder>]
#
# The version is the helper build number (MAC_VERSION and MAC_BUILD in apps/pdf/portable/Makefile, as vendor.sh and
# the apps' friends.lock name it): 26.12.9 build 13 is 26120913. --dirty packages local changes as <number>-dirty, never
# to publish. --repo defaults to apps/pdf/portable/build/friends/android/maven. --no-so-build takes the .so files this
# checkout already built (core-rs/tools/android-so.sh arm64-v8a x86_64).
#
# Inside the AAR: the Kotlin half (tauri/android), the facade (android/embed), the Tauri API stand-in (android/shim),
# the Compose entry points (android/plugin), the manifest without its home-only parts, libszfriends_android.so for
# arm64-v8a (phones) and x86_64 (emulators on Intel Macs and PCs), the panel's page (assets/friends-panel) and the
# licences (assets/friends-licenses: LICENSE, NOTICE and THIRD-PARTY-NOTICES.txt).
#
# Needs what vendor.sh needs (rustup with aarch64- and x86_64-linux-android, cargo-ndk, an NDK, node with apps/3d's
# dependencies) and a JDK 17. Stops Gradle's and Kotlin's daemons when done.
set -euo pipefail

build_so=1
dirty=0
repo=
while [ $# -gt 0 ]; do
    case "$1" in
    --no-so-build) build_so=0 ;;
    --dirty) dirty=1 ;;
    --repo) repo=${2:?--repo needs a folder}; shift ;;
    *) echo "usage: package.sh [--no-so-build] [--dirty] [--repo <folder>]" >&2; exit 2 ;;
    esac
    shift
done

friends=$(cd "$(dirname "$0")/../.." && pwd)
mono=$(cd "$friends/../../../.." && pwd)
build=$mono/apps/pdf/portable/build/friends
repo=${repo:-$build/android/maven}
mkdir -p "$repo"
repo=$(cd "$repo" && pwd)

if [ -n "$(git -C "$mono" status --porcelain --untracked-files=no)" ] && [ $dirty = 0 ]; then
    echo "$mono has local changes: commit them, or use --dirty for a local try" >&2
    exit 1
fi
mac_version=$(sed -n 's/^MAC_VERSION ?= //p' "$mono/apps/pdf/portable/Makefile")
mac_build=$(sed -n 's/^MAC_BUILD ?= //p' "$mono/apps/pdf/portable/Makefile")
version=$(echo "$mac_version" | awk -F. -v b="$mac_build" '{ printf "%02d%02d%02d%02d", $1, $2, $3, b }')
[ $dirty = 0 ] || version=$version-dirty

abis=(arm64-v8a x86_64)
if [ $build_so = 1 ]; then
    (cd "$friends/core-rs" && CARGO_BUILD_JOBS=${CARGO_BUILD_JOBS:-4} tools/android-so.sh "${abis[@]}")
fi

stage=$build/android/package-stage
rm -rf "$stage"
mkdir -p "$stage/jniLibs" "$stage/assets/friends-licenses"

# The manifest without the parts only an app of ADR 0030 may carry (the signature permission, HomeService,
# HomeActivity, GuestService, AccessActivity): an app from another developer is never a home.
sed '/<!-- home-only:begin -->/,/<!-- home-only:end -->/d' "$friends/tauri/android/src/main/AndroidManifest.xml" \
    > "$stage/AndroidManifest.xml"
! grep -qE '<permission|"app\.shenzhen\.friends\.home\.(HomeService|GuestService|AccessActivity)"' "$stage/AndroidManifest.xml" ||
    { echo "home-only parts left in the manifest" >&2; exit 1; }

for abi in "${abis[@]}"; do
    so=$build/android/jniLibs/$abi/libszfriends_android.so
    [ -f "$so" ] || { echo "no $so: build it (core-rs/tools/android-so.sh ${abis[*]})" >&2; exit 1; }
    if [ $build_so = 0 ] && [ $dirty = 0 ] && [ "$(stat -f %m "$so")" -lt "$(git -C "$mono" log -1 --format=%ct)" ]; then
        echo "$so is older than the checkout's commit: build it again" >&2
        exit 1
    fi
    mkdir -p "$stage/jniLibs/$abi"
    cp "$so" "$stage/jniLibs/$abi/"
done

"$friends/android/panel/build.sh" "$stage/assets/friends-panel" > /dev/null

# Licences: Friends' own, then every third-party notice of what the AAR carries.
licenses=$stage/assets/friends-licenses
cp "$friends/LICENSE" "$friends/NOTICE" "$licenses/"
crates=$(mktemp)
toolchain=$(rustup run stable rustc --print sysroot)
CRATE_LICENCES_PACKAGE=szfriends-android PATH="$toolchain/bin:$PATH" \
    python3 "$friends/core-rs/tools/crate-licences.py" "$friends/core-rs/Cargo.toml" aarch64-linux-android "$crates"
modules=$mono/apps/3d/node_modules
[ -d "$modules/react" ] || modules=$(cd "$(git -C "$mono" rev-parse --git-common-dir)/.." && pwd)/apps/3d/node_modules
{
    echo "Shenzhen Friends for Android: third-party notices"
    echo
    echo "Shenzhen Friends is licensed under the Apache License 2.0 (LICENSE, NOTICE). It includes the software below,"
    echo "each under its own licence."
    echo
    echo "===================================================================================================="
    cat "$friends/ACKNOWLEDGEMENTS.txt"
    for vendored in "$friends"/core-rs/vendor/*/; do
        name=$(basename "$vendored")
        for f in "$vendored"LICENSE*; do
            [ -f "$f" ] || continue
            echo "===================================================================================================="
            echo "$name (vendored with changes marked szf:; source in core-rs/vendor/$name): $(basename "$f")"
            cat "$f"
        done
    done
    echo "===================================================================================================="
    cat "$crates"
    for js in react react-dom scheduler; do
        echo "===================================================================================================="
        echo "$js $(node -p "require('$modules/$js/package.json').version") (the panel's page)"
        cat "$modules/$js/LICENSE"
    done
    echo "===================================================================================================="
    echo "Tauri's plugin API for Android (the stand-in in app/tauri/), MIT OR Apache-2.0"
    cat "$mono/apps/3d/licenses/Tauri-plugins-LICENSE-MIT.txt"
} > "$licenses/THIRD-PARTY-NOTICES.txt"
rm -f "$crates"

export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}
export ANDROID_HOME=${ANDROID_HOME:-$HOME/Library/Android/sdk}
cleanup() {
    (cd "$friends/android/package" && ./gradlew --stop > /dev/null 2>&1) || true
    pkill -f KotlinCompileDaemon || true
}
trap cleanup EXIT
(cd "$friends/android/package" && ./gradlew --no-configuration-cache -q \
    -PfriendsVersion="$version" -PfriendsStage="$stage" -PfriendsRepo="$repo" \
    publishAllPublicationsToFriendsRepository)

aar=$repo/engineering/casimir/shenzhen-friends/$version/shenzhen-friends-$version.aar
[ -f "$aar" ] || { echo "no AAR at $aar" >&2; exit 1; }
echo "engineering.casimir:shenzhen-friends:$version"
echo "  repository: $repo"
ls -l "$repo/engineering/casimir/shenzhen-friends/$version/"
unzip -l "$aar" | grep -E "\.so$|friends-panel/|friends-licenses/|classes.jar|AndroidManifest" || true
