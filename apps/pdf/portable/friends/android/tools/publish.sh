#!/bin/bash
# Publishes engineering.casimir:shenzhen-friends (ADR 0031) to the public Maven repository other developers' builds
# read without any login: the gh-pages branch of casimir-engineering/shenzhen-friends, served by GitHub Pages at
# https://casimir-engineering.github.io/shenzhen-friends (android/package/README.md).
# Without --go it builds everything and shows what would be pushed, and pushes nothing.
#
#   apps/pdf/portable/friends/android/tools/publish.sh [--go]
#
# The checkout must be clean and its commit on origin/main, and tools/check-friends-number.sh must pass, so that the
# version (the helper build number) names exactly one build. A version already published is never replaced.
set -euo pipefail

go=0
while [ $# -gt 0 ]; do
    case "$1" in
    --go) go=1 ;;
    *) echo "usage: publish.sh [--go]" >&2; exit 2 ;;
    esac
    shift
done

repo=casimir-engineering/shenzhen-friends
url=https://casimir-engineering.github.io/shenzhen-friends
friends=$(cd "$(dirname "$0")/../.." && pwd)
mono=$(cd "$friends/../../../.." && pwd)
build=$mono/apps/pdf/portable/build/friends

[ -z "$(git -C "$mono" status --porcelain --untracked-files=no)" ] || { echo "commit your changes first" >&2; exit 1; }
git -C "$mono" fetch -q origin main
git -C "$mono" merge-base --is-ancestor HEAD origin/main || { echo "HEAD is not on origin/main: merge it first" >&2; exit 1; }
(cd "$mono" && tools/check-friends-number.sh)

mac_version=$(sed -n 's/^MAC_VERSION ?= //p' "$mono/apps/pdf/portable/Makefile")
mac_build=$(sed -n 's/^MAC_BUILD ?= //p' "$mono/apps/pdf/portable/Makefile")
version=$(echo "$mac_version" | awk -F. -v b="$mac_build" '{ printf "%02d%02d%02d%02d", $1, $2, $3, b }')

# The published repository as it is now (gh-pages; made on the first publish), with this version written into it
# by Gradle, which also updates the artifact's maven-metadata.xml.
site=$build/android/pages
rm -rf "$site"
if git ls-remote --exit-code --heads "https://github.com/$repo.git" gh-pages > /dev/null; then
    git clone -q --single-branch -b gh-pages "https://github.com/$repo.git" "$site"
else
    git init -q -b gh-pages "$site"
    git -C "$site" remote add origin "https://github.com/$repo.git"
fi
if [ -d "$site/engineering/casimir/shenzhen-friends/$version" ]; then
    echo "engineering.casimir:shenzhen-friends:$version is already published" >&2
    exit 1
fi
"$friends/android/tools/package.sh" --repo "$site"
# GitHub Pages serves the files as they are (no Jekyll); the site's own address points to the repository.
touch "$site/.nojekyll"
cat > "$site/index.html" <<EOF
<!DOCTYPE html>
<meta charset="utf-8">
<title>Shenzhen Friends Maven repository</title>
<p>The Maven repository of Shenzhen Friends for Android: add <code>maven("$url")</code> to your repositories and
<code>implementation("engineering.casimir:shenzhen-friends:$version")</code> to your dependencies.
See <a href="https://github.com/$repo">github.com/$repo</a>.</p>
EOF

git -C "$site" add -A
git -C "$site" status --short
if [ $go = 0 ]; then
    echo
    echo "Dry run: nothing pushed. With --go this commits the files above to $repo (gh-pages) and pushes them;"
    echo "$url/engineering/casimir/shenzhen-friends/$version/ then serves them."
    exit 0
fi
git -C "$site" commit -q -m "engineering.casimir:shenzhen-friends:$version"
git -C "$site" push -q origin gh-pages
echo "published engineering.casimir:shenzhen-friends:$version to $url"
