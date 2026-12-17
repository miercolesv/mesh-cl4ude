#!/bin/sh
# Build the mesh packages and publish them as a signed apk feed on the "feed"
# branch, served to routers from
#   https://raw.githubusercontent.com/<owner>/<repo>/feed/packages.adb
#
#   sh tools/publish-feed.sh [--bump] [--no-push] [--remote NAME]
#
# --bump      if the version in tools/build-apk.sh is not higher than the one on
#             the feed, raise its -rN release until it is and commit that change
#             on the current branch. Without --bump the script stops and says so.
# --no-push   build and commit the feed branch locally, but do not push it.
# --remote    git remote to read the feed from and push it to (default: origin).
#
# Environment: STAGING_DIR_HOST or APK, as for tools/build-apk.sh.
# FEED_KEY is the private signing key (default ~/.config/mesh-feed/mesh-feed.key).
# It must stay outside the repository; keys/mesh-feed.pem is its public half.
set -eu
cd "$(dirname "$0")/.."
ROOT=$(pwd)

bump=0 push=1 remote=origin bumped=
while [ $# -gt 0 ]; do
    case "$1" in
        --bump) bump=1 ;;
        --no-push) push=0 ;;
        --remote) [ $# -ge 2 ] || { echo "--remote needs a name" >&2; exit 2; }; remote=$2; shift ;;
        *) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
    esac
    shift
done

die() { echo "publish-feed: $*" >&2; exit 1; }
BRANCH=feed
NAMES='mesh-agent mesh-sync luci-app-mesh-ap mesh-controller luci-app-mesh'
PUB=keys/mesh-feed.pem
KEY=${FEED_KEY:-$HOME/.config/mesh-feed/mesh-feed.key}

if [ -n "${STAGING_DIR_HOST:-}" ]; then
    APK="$STAGING_DIR_HOST/bin/apk"
else
    : "${APK:?Set STAGING_DIR_HOST to the SDK staging_dir/host, or APK to an apk-tools v3 binary}"
fi
[ -x "$APK" ] || die "no apk binary at $APK"

# The private key: present, private, outside the repository, matching keys/mesh-feed.pem.
[ -f "$KEY" ] || die "no signing key at $KEY (set FEED_KEY)"
case "$(cd "$(dirname "$KEY")" && pwd)/" in
    "$ROOT"/*) die "the signing key must not be inside the repository" ;;
esac
case "$(ls -l "$KEY")" in
    -???------*) ;;
    *) die "$KEY is readable by other users: chmod 600 it" ;;
esac
openssl pkey -in "$KEY" -pubout 2>/dev/null | cmp -s - "$PUB" ||
    die "$KEY is not the private half of $PUB"

[ -z "$(git status --porcelain)" ] || die "commit or stash your changes first: the feed is built from a clean tree"

tmp=$(mktemp -d)
wt=$tmp/feed
cleanup() {
    git worktree remove --force "$wt" 2>/dev/null || true
    rm -rf "$tmp"
}
trap cleanup EXIT

# What the feed holds now, read from its signed index.
have_feed=0
if git ls-remote --exit-code --heads "$remote" "$BRANCH" >/dev/null 2>&1; then
    git fetch -q "$remote" "+refs/heads/$BRANCH:refs/remotes/$remote/$BRANCH"
    have_feed=1
    git show "$remote/$BRANCH:packages.adb" > "$tmp/old.adb"
    "$APK" adbdump "$tmp/old.adb" | awk '
        /^  - name: / { n = $3 }
        /^    version: / && n != "" { print n, $2; n = "" }' > "$tmp/old.list"
else
    : > "$tmp/old.list"
fi

newer() { [ "$("$APK" version -t "$1" "$2")" = '>' ]; }
version=$(sed -n 's/^version=//p' tools/build-apk.sh)
[ -n "$version" ] || die "no version= line in tools/build-apk.sh"

# apk upgrade only takes a higher version: every package must go up.
stale() {
    while read -r name old; do
        newer "$1" "$old" || { echo "$name $old"; return 0; }
    done < "$tmp/old.list"
    return 1
}
if blocker=$(stale "$version"); then
    if [ "$bump" = 0 ]; then
        die "the feed already has ${blocker% *} ${blocker#* } and the build would be $version.
Raise the version in tools/build-apk.sh, or run again with --bump to raise -rN."
    fi
    base=${version%-r*} rel=${version##*-r}
    case "$rel" in ''|*[!0-9]*) die "cannot bump $version: it does not end in -rN" ;; esac
    while blocker=$(stale "$base-r$rel"); do rel=$((rel + 1)); done
    old_version=$version version=$base-r$rel
    sed -i "s/^version=$old_version\$/version=$version/" tools/build-apk.sh
    sed -i "s/VERSION:-$old_version}/VERSION:-$version}/" tools/install-node.sh
    git add tools/build-apk.sh tools/install-node.sh
    git commit -q -m "Release $version"
    bumped=$(git rev-parse --abbrev-ref HEAD)
    echo "bumped $old_version -> $version (committed on $bumped)"
fi

sh tools/build-apk.sh >/dev/null
for name in $NAMES; do
    [ -f "dist/$name-$version.apk" ] || die "build did not produce dist/$name-$version.apk"
done

if [ "$have_feed" = 1 ]; then
    git worktree add -q -B "$BRANCH" "$wt" "$remote/$BRANCH"
else
    git worktree add -q --detach "$wt"
    git -C "$wt" checkout -q --orphan "$BRANCH"
    git -C "$wt" rm -rq --cached .
    git -C "$wt" clean -fdxq
fi

# Keep the packages of the previous index for a while: raw.githubusercontent.com
# caches files for a few minutes, so a router may still read the old index.
for f in "$wt"/*.apk; do
    [ -e "$f" ] || continue
    keep=0
    while read -r name old; do
        [ "$(basename "$f")" = "$name-$old.apk" ] && keep=1
    done < "$tmp/old.list"
    [ "$keep" = 1 ] || git -C "$wt" rm -q "$(basename "$f")"
done
new=''
for name in $NAMES; do
    cp "dist/$name-$version.apk" "$wt/"
    new="$new $wt/$name-$version.apk"
done
cp "$PUB" "$wt/mesh-feed.pem"
# shellcheck disable=SC2086 # $new holds one word per package path
"$APK" mkndx --allow-untrusted --sign-key "$KEY" --output "$wt/packages.adb" $new >/dev/null
cat > "$wt/README.md" <<EOF
# mesh-code apk feed

Signed package feed for OpenWrt 25.12 (apk-tools v3), version $version.
Built and pushed by tools/publish-feed.sh from the main branch; do not edit it by hand.

On a router: see "Install from the feed" in the README of the main branch.
EOF

# The index must verify with only the committed public key and list every package.
mkdir -p "$tmp/keys"
cp "$PUB" "$tmp/keys/"
"$APK" --keys-dir "$tmp/keys" --repositories-file /dev/null --repository "$wt/packages.adb" \
    --no-cache search -v mesh > "$tmp/search.out" 2> "$tmp/search.err" || true
! grep -q UNTRUSTED "$tmp/search.err" || die "the new index does not verify with $PUB"
for name in $NAMES; do
    grep -q "^$name-$version " "$tmp/search.out" || die "$name-$version is missing from the new index"
done

git -C "$wt" add -A
git -C "$wt" commit -q -m "Publish $version from $(git rev-parse --short HEAD)"
echo "feed branch: $(git -C "$wt" log --oneline -1)"
if [ "$push" = 1 ]; then
    git push -q "$remote" "$BRANCH"
    echo "pushed $BRANCH to $remote"
    url=$(git remote get-url "$remote" | sed -n 's#.*github\.com[:/]\(.*\)$#\1#p' | sed 's#\.git$##')
    [ -z "$url" ] || echo "index: https://raw.githubusercontent.com/$url/$BRANCH/packages.adb"
    echo "routers: apk update && apk upgrade (raw.githubusercontent.com may serve the old index for a few minutes)"
else
    echo "not pushed (--no-push): git push $remote $BRANCH"
fi
[ -z "$bumped" ] || echo "the version change is committed on $bumped but not pushed: git push $remote $bumped"
