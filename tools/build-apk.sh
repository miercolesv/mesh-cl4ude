#!/bin/sh
# Host-only build for the mesh packages using the OpenWrt SDK.
set -eu
cd "$(dirname "$0")/.."
: "${STAGING_DIR_HOST:?Set STAGING_DIR_HOST to the SDK staging_dir/host absolute path}"
export STAGING_DIR_HOST
bin="$STAGING_DIR_HOST/bin"
version=0.2.0-r1
mkdir -p dist
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for name in mesh-agent mesh-controller luci-app-mesh; do
    root="$tmp/$name"
    deps='ucode ucode-mod-fs'
    src="packages/$name/files"
    case "$name" in
      mesh-agent)
        deps="$deps ucode-mod-ubus ucode-mod-nl80211"
        install -Dm755 "$src/$name" "$root/usr/bin/$name" ;;
      mesh-controller)
        deps="$deps dropbear"
        install -Dm755 "$src/$name" "$root/usr/bin/$name"
        install -Dm755 "$src/meshmon" "$root/etc/init.d/meshmon" ;;
      luci-app-mesh)
        deps="$deps mesh-controller luci-base rpcd-mod-ucode ucode-mod-uci"
        install -Dm644 "$src/meshmon" "$root/usr/share/rpcd/ucode/meshmon"
        install -Dm644 "$src/menu.json" "$root/usr/share/luci/menu.d/$name.json"
        install -Dm644 "$src/acl.json" "$root/usr/share/rpcd/acl.d/$name.json"
        install -Dm644 "$src/mesh.js" "$root/www/luci-static/resources/view/status/mesh.js" ;;
    esac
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
