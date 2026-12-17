#!/bin/sh
# End-to-end test of the signed feed on an emulated OpenWrt 25.12 router (QEMU).
#
#   STAGING_DIR_HOST=<sdk>/staging_dir/host sh tests/feed-vm.sh
#   APK=/opt/mesh-host/bin/apk sh tests/feed-vm.sh      (fakeroot on PATH; as in CI)
#
# Works on a throwaway clone with a throwaway key and a local git remote, so it
# never touches the real feed, the real key or this checkout. It boots the
# official x86-64 image (the packages are noarch), serves the feed branch over
# HTTP on the host, then on the router: tools/add-feed.sh (twice: no duplicate
# line), apk add of all five packages, a publish that must be refused because the
# version did not go up, --bump and a new publish, apk upgrade to the new release,
# and two tampered indexes (changed bytes; re-signed with another key) that apk
# must reject.
#
# Needs qemu-system-x86_64 (KVM if available), ssh, curl, python3, openssl, git,
# and internet access from the router for the OpenWrt feeds (dependencies).
# KEEP=1 leaves the router running for a look around (state in $WORK).
set -eu
REPO=$(cd "$(dirname "$0")/.." && pwd)
RELEASE=${OPENWRT_RELEASE:-25.12.6}
WORK=${WORK:-$(mktemp -d)}
CACHE=${VM_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/mesh-feed-vm}
SSH_PORT=${SSH_PORT:-2223}
HTTP_PORT=${HTTP_PORT:-8089}
if [ -n "${STAGING_DIR_HOST:-}" ]; then
    APK=$STAGING_DIR_HOST/bin/apk
    export STAGING_DIR_HOST
else
    : "${APK:?set STAGING_DIR_HOST to the SDK staging_dir/host, or APK to an apk-tools v3 binary}"
    export APK
fi
FEED=http://10.0.2.2:$HTTP_PORT
ALL='mesh-agent mesh-sync luci-app-mesh-ap mesh-controller luci-app-mesh'

step() { printf '\n== %s\n' "$*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

vm() {
    ssh -p "$SSH_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR -o ConnectTimeout=10 root@127.0.0.1 "$@"
}
put() { vm "cat > '$2'" < "$1"; }

cleanup() {
    [ "${KEEP:-0}" = 1 ] && { echo "KEEP=1: router on ssh -p $SSH_PORT root@127.0.0.1, state in $WORK"; return; }
    for p in qemu http; do
        if [ -s "$WORK/$p.pid" ]; then kill "$(cat "$WORK/$p.pid")" 2>/dev/null || true; fi
    done
    rm -rf "$WORK"
}
trap cleanup EXIT

step "image: OpenWrt $RELEASE x86-64"
img=openwrt-$RELEASE-x86-64-generic-ext4-combined.img
base=https://downloads.openwrt.org/releases/$RELEASE/targets/x86/64
mkdir -p "$CACHE"
if [ ! -s "$CACHE/$img" ]; then
    curl -fsSL --max-time 600 -o "$CACHE/$img.gz" "$base/$img.gz"
    want=$(curl -fsSL --max-time 60 "$base/sha256sums" | awk -v f="*$img.gz" '$2 == f { print $1 }')
    if [ -z "$want" ] || [ "$(sha256sum "$CACHE/$img.gz" | cut -d' ' -f1)" != "$want" ]; then
        rm -f "$CACHE/$img.gz"; fail "checksum of $img.gz does not match"
    fi
    gunzip -c "$CACHE/$img.gz" > "$CACHE/$img" 2>/dev/null || [ -s "$CACHE/$img" ]   # trailing signature
    rm -f "$CACHE/$img.gz"
fi
ok "$CACHE/$img"

step "throwaway clone, key and remote"
git clone -q "$REPO" "$WORK/repo"
git -C "$WORK/repo" config user.name feed-test
git -C "$WORK/repo" config user.email feed-test@localhost
git init -q --bare "$WORK/remote.git"
git -C "$WORK/repo" remote add test "$WORK/remote.git"
mkdir -p "$WORK/keys"
(umask 077
 openssl ecparam -name prime256v1 -genkey -noout -out "$WORK/keys/test.key"
 openssl ecparam -name prime256v1 -genkey -noout -out "$WORK/keys/attacker.key")
openssl ec -in "$WORK/keys/test.key" -pubout -out "$WORK/repo/keys/mesh-feed.pem" 2>/dev/null
git -C "$WORK/repo" commit -qam "test key"
publish() { FEED_KEY=$WORK/keys/test.key sh "$WORK/repo/tools/publish-feed.sh" --remote test "$@"; }
serve_refresh() {
    rm -rf "$WORK/www"
    git clone -q -b feed "$WORK/remote.git" "$WORK/www"
}
version() { sed -n 's/^version=//p' "$WORK/repo/tools/build-apk.sh"; }
v1=$(version)
ok "version in the clone: $v1"

step "publish $v1 to the empty feed"
publish
serve_refresh
ls "$WORK/www"
nohup python3 -m http.server -b 127.0.0.1 -d "$WORK/www" "$HTTP_PORT" > "$WORK/http.log" 2>&1 &
echo $! > "$WORK/http.pid"

step "boot the router"
cp "$CACHE/$img" "$WORK/disk.img"
accel=tcg
[ -w /dev/kvm ] && accel=kvm
nohup qemu-system-x86_64 -accel "$accel" -m 512 -smp 2 -nographic \
    -drive "file=$WORK/disk.img,format=raw,if=virtio" \
    -netdev "user,id=lan,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.50,hostfwd=tcp:127.0.0.1:$SSH_PORT-192.168.1.1:22" \
    -device virtio-net-pci,netdev=lan \
    -netdev user,id=wan -device virtio-net-pci,netdev=wan \
    -serial "file:$WORK/console.log" -monitor none > "$WORK/qemu.out" 2>&1 &
echo $! > "$WORK/qemu.pid"
i=0
until vm true 2>/dev/null; do
    i=$((i + 1)); [ $i -lt 60 ] || fail "no SSH after 5 minutes (see $WORK/console.log)"
    kill -0 "$(cat "$WORK/qemu.pid")" 2>/dev/null || fail "QEMU stopped: $(cat "$WORK/qemu.out")"
    sleep 5
done
i=0   # wait for the WAN lease before using the network
until vm 'ip -4 route | grep -q ^default'; do
    i=$((i + 1)); [ $i -lt 30 ] || fail "no WAN route"; sleep 2
done
# shellcheck disable=SC2016 # expands on the router
vm '. /etc/openwrt_release; echo "$DISTRIB_DESCRIPTION, $(apk --version)"'
vm 'echo "--- repositories.d:"; head -n 50 /etc/apk/repositories.d/*'

step "an earlier install from a local file (pinned in /etc/apk/world)"
put "$WORK/repo/dist/mesh-agent-$v1.apk" "/tmp/mesh-agent-$v1.apk"
vm "apk update >/dev/null 2>&1; apk add --allow-untrusted /tmp/mesh-agent-$v1.apk >/dev/null"
vm 'grep ^mesh-agent /etc/apk/world'

step "add-feed.sh, twice"
put "$WORK/repo/tools/add-feed.sh" /tmp/add-feed.sh
vm "sh /tmp/add-feed.sh $FEED"
vm "sh /tmp/add-feed.sh $FEED" | grep -q 'already listed' || fail "second run did not notice the feed"
n=$(vm "grep -cxF '$FEED/packages.adb' /etc/apk/repositories.d/customfeeds.list")
[ "$n" = 1 ] || fail "feed line appears $n times"
ok "feed line present once; key: $(vm 'ls /etc/apk/keys/mesh-feed.pem')"
vm 'apk update 2>&1' | grep -q UNTRUSTED && fail "apk update reports UNTRUSTED"
ok "apk update: no UNTRUSTED"

step "apk add (signed, no --allow-untrusted)"
vm "apk add $ALL"
for name in $ALL; do
    vm "apk info -e $name" >/dev/null || fail "$name not installed"
done
vm "apk list -I | grep -E '^(mesh-|luci-app-mesh)'"
vm 'grep -E "^(mesh-|luci-app-mesh)" /etc/apk/world'
vm 'grep -q "^mesh-agent><" /etc/apk/world' && fail "mesh-agent is still pinned to the file"
ok "no package pinned to a file"

step "publish without a version change must be refused"
if publish > "$WORK/refuse.out" 2>&1; then cat "$WORK/refuse.out"; fail "published $v1 twice"; fi
cat "$WORK/refuse.out"
rc=0; publish --check || rc=$?
[ "$rc" = 3 ] || fail "--check exited $rc for an unchanged version, expected 3"
ok "refused; --check says nothing to publish"

step "--bump, then publish"
publish --bump
v2=$(version)
publish --check || fail "--check after --bump does not allow publishing"
publish
[ "$("$APK" version -t "$v2" "$v1")" = '>' ] || fail "$v2 is not higher than $v1"
serve_refresh
ls "$WORK/www"

step "apk update && apk upgrade on the router"
vm 'apk update >/dev/null 2>&1; apk upgrade'
for name in $ALL; do
    got=$(vm "apk list -I $name")
    echo "$got"
    case "$got" in "$name-$v2 "*) ;; *) fail "$name is not at $v2" ;; esac
done
ok "all five packages upgraded $v1 -> $v2"

step "tampered index: contents changed after signing"
cp "$WORK/www/packages.adb" "$WORK/good.adb"
# Unpack the deflated index, optionally change one package description, pack it again.
rewrite() {
    python3 -I - "$WORK/good.adb" "$WORK/www/packages.adb" "$1" <<'EOF'
import sys, zlib
src, dst, mode = sys.argv[1:4]
b = open(src, "rb").read()
if b[:4] == b"ADBd":
    b = zlib.decompressobj(-15).decompress(b[4:])
assert b[:4] == b"ADB.", b[:4]
if mode == "change":
    i = b.find(b"OpenWrt mesh system")
    assert i > 0, "description not found"
    b = b[:i] + b"Hacked!" + b[i + 7:]
c = zlib.compressobj(9, zlib.DEFLATED, -15)
open(dst, "wb").write(b"ADBd" + c.compress(b) + c.flush())
EOF
}
rewrite same    # control: repacked but unchanged must still be trusted
vm 'apk update 2>&1' | grep -q UNTRUSTED && fail "repacked unchanged index not trusted (the check would prove nothing)"
vm 'apk search -x mesh-agent' | grep -q . || fail "repacked unchanged index not read"
ok "control: repacked unchanged index still trusted"
rewrite change
vm 'apk update 2>&1' > "$WORK/tamper1.out" || true
cat "$WORK/tamper1.out"
grep -q "$FEED/packages.adb: UNTRUSTED signature" "$WORK/tamper1.out" || fail "the changed index was not rejected"
grep -q '1 stale' "$WORK/tamper1.out" || fail "apk did not fall back to its last verified index"
vm 'apk search -v mesh-agent'
if vm 'apk search -v mesh' | grep -q Hacked; then fail "contents of the changed index are in use"; fi
ok "changed index rejected; apk keeps its last verified copy"

step "tampered index: re-signed with a key the router does not trust"
"$APK" mkndx --allow-untrusted --sign-key "$WORK/keys/attacker.key" \
    --output "$WORK/www/packages.adb" "$WORK/www"/*-"$v2".apk >/dev/null
"$APK" --keys-dir "$WORK/repo/keys" --repositories-file /dev/null --repository "$WORK/www/packages.adb" --no-cache \
    search -x mesh-agent 2>&1 | grep -q UNTRUSTED || fail "the attacker index does not even fail on the host"
vm 'apk update 2>&1' > "$WORK/tamper2.out" || true
cat "$WORK/tamper2.out"
grep -q "$FEED/packages.adb: UNTRUSTED signature" "$WORK/tamper2.out" || fail "the re-signed index was not rejected"
grep -q '1 stale' "$WORK/tamper2.out" || fail "apk did not fall back to its last verified index"
ok "index signed with another key rejected"

step "restored index is accepted again"
cp "$WORK/good.adb" "$WORK/www/packages.adb"
vm 'apk update 2>&1' > "$WORK/restore.out" || true
grep -q UNTRUSTED "$WORK/restore.out" && fail "the good index is not trusted"
tail -n 1 "$WORK/restore.out"
grep -q ' [1-9][0-9]* stale' "$WORK/restore.out" && fail "feed still stale after restoring the index"
vm 'apk search -x mesh-agent'
ok "good index trusted again"

printf '\nPASS: feed flow on OpenWrt %s (%s -> %s)\n' "$RELEASE" "$v1" "$v2"
