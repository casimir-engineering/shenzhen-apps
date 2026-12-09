#!/bin/bash
# Mirrors apps/pdf/portable/friends, with its history, to the main branch of the public repository
# casimir-engineering/shenzhen-friends (ADR 0031): the protocol, the Android library's sources and its releases
# (the library is built here and published to that repository's gh-pages by
# apps/pdf/portable/friends/android/tools/publish.sh).
#
#   tools/friends-mirror.sh [--dry-run]
#
# It splits the folder's history out of origin/main (git subtree split), rewrites the few old file contents listed
# below that must not be published, and pushes the result. Both steps are deterministic: the same history gives the
# same commits every run, so each push only adds the commits made since the last one, and a push that would rewrite
# what is published is refused by GitHub (no force).
set -euo pipefail

dry=0
[ "${1:-}" = "--dry-run" ] && dry=1

repo=casimir-engineering/shenzhen-friends
prefix=apps/pdf/portable/friends
root=$(cd "$(dirname "$0")/.." && pwd)
work=$root/apps/pdf/portable/build/friends/mirror

git -C "$root" fetch -q origin main
split=$(git -C "$root" subtree split -q --prefix="$prefix" origin/main)

rm -rf "$work"
git init -q --bare "$work"
git -C "$work" fetch -q --no-tags "$root" "$split:refs/heads/main"

# Old test data that named a client's project; the current files no longer do. Written with an escape so that the
# name itself is not in this file either.
rules=$(mktemp)
trap 'rm -f "$rules"' EXIT
printf '%s\n' 'regex:M\x6fthership ICD\.pdf==>Enclosure ICD.pdf' > "$rules"
git -C "$work" filter-repo --quiet --force --replace-text "$rules"

head=$(git -C "$work" rev-parse main)
echo "friends: $(git -C "$work" rev-list --count main) commits, main $head"
if [ $dry = 1 ]; then
    echo "dry run: nothing pushed to $repo"
    exit 0
fi
git -C "$work" push -q "https://github.com/$repo.git" main:main
echo "pushed to https://github.com/$repo (main $head)"
