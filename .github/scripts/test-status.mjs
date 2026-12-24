import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

// LuCI modules return their public API through baseclass.extend().
const source = readFileSync(new URL('../../htdocs/luci-static/resources/sidestore_loopback/status.js', import.meta.url), 'utf8');
const { parseRule, matchesSettings } = new Function('baseclass', source)({ extend: api => api });

const chain = `table ip sidestore {
	chain prerouting {
		type filter hook prerouting priority -350; policy accept;
		iifname "br-lan" ip daddr 10.7.0.1 counter packets 12 bytes 9007199254740993 ip daddr set ip saddr ip saddr set 10.7.0.1 notrack
	}
}`;

const parse = stdout => parseRule({ code: 0, stdout });

test('reads the live rule and preserves 64-bit counters', () => {
	assert.deepEqual(parse(chain), {
		interfaces: ['br-lan'], address: '10.7.0.1', packets: '12', bytes: '9007199254740993'
	});
	assert.ok(matchesSettings(parse(chain), { enabled: '1', iface: 'br-lan' }));
});

test('accepts sets, including wrapped output, regardless of UCI order', () => {
	const rule = parse(chain.replace('"br-lan"', '{ "zt0",\n  "wg0" }').replace('type filter', 'type   filter'));
	assert.ok(matchesSettings(rule, { enabled: '1', iface: ['wg0', 'zt0'] }));
	assert.ok(!matchesSettings(rule, { enabled: '1', iface: ['wg0'] }));
	assert.deepEqual(parse(chain.replace('"br-lan"', '{ "br-lan" }')).interfaces, ['br-lan']);
});

test('preserves commas within device names in large sets', () => {
	const names = ['wg0', 'zt0', 'awg0', 'lan,1', 'lan2', 'lan3', 'lan4', 'wlan0', 'eth0.1', 'br-lan'];
	const set = '{ "' + names.join('", "') + '" }';
	assert.deepEqual(parse(chain.replace('"br-lan"', set)).interfaces, names);
});

for (const [from, to] of [
	['"br-lan"', '@ifaces'],
	['"br-lan"', '"br-lan" udp dport 1234'],
	['"br-lan"', '!= "br-lan"'],
	['"br-lan"', '{ "wg0", @other }'],
	['"br-lan"', '"br-*"'],
	['table ip sidestore', 'table inet sidestore'],
	['chain prerouting', 'chain other'],
	['hook prerouting', 'hook input'],
	['-350', '-300'],
	['policy accept', 'policy drop'],
	['iifname', 'accept\n\t\tiifname'],
	['ip daddr set', '\nip daddr set'],
	['ip daddr set ip saddr', ''],
	['set 10.7.0.1', 'set 10.7.0.2'],
	['notrack', '']
]) {
	test('rejects ' + JSON.stringify([from, to]), () => {
		assert.equal(parse(chain.replace(from, to)), undefined);
	});
}

test('distinguishes an absent chain from failed reads', () => {
	assert.equal(parseRule({ code: 1, stderr: 'Error: No such file or directory\nlist chain ip sidestore prerouting' }), null);
	assert.equal(parseRule({ code: 1, stderr: 'Error: Operation not permitted' }), undefined);
	assert.equal(parse(''), undefined);
});
