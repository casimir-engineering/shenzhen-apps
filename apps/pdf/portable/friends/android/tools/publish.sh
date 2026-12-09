#!/bin/bash
# Publishes app.shenzhen:friends-android (ADR 0031) to the public Maven repository that other developers' builds
# read without any login: a GitHub Pages site served from a repository of its own (android/package/README.md).
# Run only when the owner says so. Without --go it builds everything and shows what would be pushed, and pushes
# nothing.
#
#   apps/pdf/portable/friends/android/tools/publish.sh [--go] [--pages <owner/repo>]
#
# --pages defaults to casimir-engineering/maven, served at https://casimir-engineering.github.io/maven. The checkout
# must be clean and its commit on origin/main, and tools/check-friends-number.sh must pass, so that the version (the
# helper build number) names exactly one build. A version already in the repository is never replaced.
set -euo pipefail

go=0
pages=casimir-engineering/maven
while [ $# -gt 0 ]; do
    case "$1" in
    --go) go=1 ;;
    --pages) pages=${2:?--pages needs owner/repo}; shift ;;
    *) echo "usage: publish.sh [--go] [--pages <owner/repo>]" >&2; exit 2 ;;
    esac
    shift
done

friends=$(cd "$(dirname "$0")/../.." && pwd)
mono=$(cd "$friends/../../../.." && pwd)
build=$mono/apps/pdf/portable/build/friends

[ -z "$(git -C "$mono" status --porcelain --untracked-files=no)" ] || { echo "commit your changes first" >&2; exit 1; }
git -C "$mono" fetch -q origin main
git -C "$mono" merge-base --is-ancestor HEAD origin/main || { echo "HEAD is not on origin/main: merge it first" >&2; exit 1; }
(cd "$mono" && tools/check-friends-number.sh)

# The published repository, as it is now, with this version written into it by Gradle (which also updates the
# artifact's maven-metadata.xml).
site=$build/android/pages
rm -rf "$site"
git clone -q "https://github.com/$pages.git" "$site"
mac_version=$(sed -n 's/^MAC_VERSION ?= //p' "$mono/apps/pdf/portable/Makefile")
mac_build=$(sed -n 's/^MAC_BUILD ?= //p' "$mono/apps/pdf/portable/Makefile")
version=$(echo "$mac_version" | awk -F. -v b="$mac_build" '{ printf "%02d%02d%02d%02d", $1, $2, $3, b }')
if [ -d "$site/app/shenzhen/friends-android/$version" ]; then
    echo "app.shenzhen:friends-android:$version is already published" >&2
    exit 1
fi
"$friends/android/tools/package.sh" --repo "$site"
# GitHub Pages serves the folder as it is (no Jekyll processing).
touch "$site/.nojekyll"

git -C "$site" add -A
git -C "$site" status --short
if [ $go = 0 ]; then
    echo
    echo "Dry run: nothing pushed. With --go this commits the files above to $pages and pushes them;"
    echo "https://${pages%%/*}.github.io/${pages#*/}/app/shenzhen/friends-android/$version/ then serves them."
    exit 0
fi
git -C "$site" commit -q -m "app.shenzhen:friends-android:$version"
git -C "$site" push -q origin HEAD
echo "published app.shenzhen:friends-android:$version to https://${pages%%/*}.github.io/${pages#*/}"
