#!/bin/sh
# Host-only build for the two script packages using the OpenWrt SDK.
set -eu
cd "$(dirname "$0")/.."
: "${STAGING_DIR_HOST:?Set STAGING_DIR_HOST to the SDK staging_dir/host absolute path}"
export STAGING_DIR_HOST
bin="$STAGING_DIR_HOST/bin"
version=0.1.0-r1
mkdir -p dist
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for name in mesh-agent mesh-controller; do
    root="$tmp/$name"
    deps='ucode ucode-mod-fs'
    if [ "$name" = mesh-agent ]; then
        deps="$deps ucode-mod-ubus ucode-mod-nl80211"
    fi
    install -Dm755 "packages/$name/files/$name" "$root/usr/bin/$name"
    # fakeroot records package ownership without modifying the source tree.
    "$bin/fakeroot" sh -ec '
        "$2/apk" mkpkg --info "name:$3" --info "version:$4" \
          --info "arch:noarch" --info "description:Read-only OpenWrt mesh observer ($3)" \
          --info "depends:$5" --files "$1" --output "$6"
    ' sh "$root" "$bin" "$name" "$version" "$deps" "$tmp/$name.apk"
    out="dist/$name-$version.apk"
    "$bin/apk" verify --allow-untrusted "$tmp/$name.apk"
    mv "$tmp/$name.apk" "$out"
    sha256sum "$out"
done
