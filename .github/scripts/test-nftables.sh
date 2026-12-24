#!/bin/sh
set -eu

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root=$work/root
mkdir "$root"
curl -fsSL --retry 3 -o "$work/openwrt.tar.gz" \
    https://downloads.openwrt.org/releases/25.12.6/targets/x86/64/openwrt-25.12.6-x86-64-generic-targz-rootfs.tar.gz
echo "d09cb68dd78a7f7b1c4ed788ad42162e07ec094b20f66b382cd4f91c9443970f  $work/openwrt.tar.gz" | sha256sum -c -
tar -xzf "$work/openwrt.tar.gz" -C "$root"
cp -a root/. "$root/"
mkdir -p "$root/tmp/lock"
touch "$root/dev/null"
# rc.common registers the service via ubus, which has no daemon in a chroot.
printf '#!/bin/sh\nexit 0\n' > "$root/tmp/ubus"
chmod +x "$root/tmp/ubus"

unshare --net chroot "$root" /bin/sh -eu <<'OPENWRT'
export PATH=/tmp:/usr/sbin:/usr/bin:/sbin:/bin
service=/etc/init.d/sidestore-loopback

rules() {
    nft -a list table ip sidestore
}

reject() {
    echo "Expecting failure on $1 with $2"
    before=$(rules)
    if "$service" "$1"; then
        echo "Unexpected success" >&2
        exit 1
    fi
    after=$(rules)
    [ "$before" = "$after" ]
}

echo "Start with defaults, then replace the rule with a scalar interface"
uci set sidestore_loopback.main.enabled=1
"$service" start
rules | grep -F 'iifname "br-lan" ip daddr 10.7.0.1 counter'
uci set sidestore_loopback.main.iface=wg0
uci set sidestore_loopback.main.target_ip=10.7.0.2
"$service" reload
rules | grep -F 'iifname "wg0" ip daddr 10.7.0.2 counter'
[ "$(rules | grep -c 'iifname')" = 1 ]
uci commit sidestore_loopback

for setting in enabled=oops target_ip=10.7.0.1/24 target_ip=256.0.0.1 'iface=wg*' iface=1234567890123456; do
    uci set "sidestore_loopback.main.$setting"
    reject reload "$setting"
    uci revert sidestore_loopback
done
uci add_list sidestore_loopback.main.iface='bad name'
reject restart 'mixed valid and invalid interfaces'
uci revert sidestore_loopback

# Fail the actual batch after the destroy statement, inside the kernel.
cat >/tmp/nft <<'EOF'
#!/bin/sh
if [ "$*" = "-f -" ]; then
    touch /tmp/batch
    { cat; echo 'add rule ip sidestore missing_chain accept'; } | /usr/sbin/nft -f -
else
    exec /usr/sbin/nft "$@"
fi
EOF
chmod +x /tmp/nft
uci set sidestore_loopback.main.target_ip=10.7.0.3
reject reload 'failed nft transaction'
[ -f /tmp/batch ]
rm /tmp/nft

echo "Restart with multiple interfaces, then disable despite stale settings"
uci add_list sidestore_loopback.main.iface=zt0
"$service" restart
rules | grep -F '"wg0"'
rules | grep -F '"zt0"'
rules | grep -F 'ip daddr set ip saddr ip saddr set 10.7.0.3 notrack'
uci set sidestore_loopback.main.enabled=0
uci set sidestore_loopback.main.target_ip=invalid
for attempt in 1 2; do
    echo "Disable attempt $attempt"
    "$service" reload
    tables=$(nft list tables)
    [ -z "$tables" ]
done
OPENWRT
