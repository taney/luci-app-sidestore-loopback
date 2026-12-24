#!/bin/sh
# Test only local artifacts in a disposable OpenWrt filesystem.
set -eu
root=$(mktemp -d)
trap 'sudo rm -rf "$root"' EXIT
sudo tar -xzf "$RUNNER_TEMP/openwrt.tar.gz" -C "$root"
sudo cp -R dist "$root/dist"
checksum=$(sha256sum root/etc/config/sidestore_loopback)
sudo chroot "$root" /bin/sh -s -- "$1" "${checksum%% *}" <<'OPENWRT'
set -eu
version=$1
default_checksum=$2
name=luci-app-sidestore-loopback
config=/etc/config/sidestore_loopback
status=/www/luci-static/resources/sidestore_loopback/status.js
repo=/tmp/sidestore.list
mkdir -p /var/lock
: > "$repo"

# Exercise the feed with signature checks, or install unsigned files directly.
if [ -f /dist/sidestore.pub ]; then
    cp /dist/sidestore.pub /etc/apk/keys/
    echo /dist/old/test.adb > "$repo"
    apk --repositories-file "$repo" add "$name"
else
    apk --repositories-file "$repo" --allow-untrusted add "/dist/old/$name-0-r1.apk"
fi
apk --repositories-file "$repo" info -e "$name=0-r1"
test "$(grep -Fxc "$status" /etc/sysupgrade.conf)" = 1
# Simulate an upgrade from a version that did not register the status module.
grep -Fvx "$status" /etc/sysupgrade.conf > /tmp/previous.conf
cp /tmp/previous.conf /etc/sysupgrade.conf
echo '# Preserve on upgrade' >> "$config"
cp "$config" /tmp/expected
if [ -f /dist/sidestore.pub ]; then
    echo /dist/test.adb > "$repo"
    apk --repositories-file "$repo" upgrade "$name"
else
    apk --repositories-file "$repo" --allow-untrusted add "/dist/$name-$version.apk"
fi
cmp /tmp/expected "$config"
apk --repositories-file "$repo" info -e "$name=$version"
# sysupgrade expects the original package checksum even after a local edit.
grep -Fxq "$config $default_checksum" "/lib/apk/packages/$name.conffiles_static"
test -x /etc/init.d/sidestore-loopback
test -s /www/luci-static/resources/view/sidestore-loopback/overview.js
test -s "$status"
test "$(grep -Fxc "$status" /etc/sysupgrade.conf)" = 1
grep -Fxq "$config" /etc/sysupgrade.conf
apk --repositories-file "$repo" del "$name"
test ! -e /etc/init.d/sidestore-loopback
test ! -e "$status"
if grep -Fxq -e "$config" -e "$status" /etc/sysupgrade.conf; then
    echo "Stale sysupgrade entry" >&2
    exit 1
fi
OPENWRT
