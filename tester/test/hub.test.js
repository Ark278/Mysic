// Run with: node --test tester/test/hub.test.js
const test = require('node:test');
const assert = require('node:assert');
const { LanHub } = require('../lan/hub.js');

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function lan(n = 2, timers = {}) {
  const hub = new LanHub({ timers: { arpMs: 20, synMs: 30, rtoMs: 150, mdnsTtlMs: 200, ...timers } });
  let rid = 1;
  const phones = [];
  for (let i = 1; i <= n; i++) {
    const p = { id: 'p' + i, inbox: [], waits: new Map() };
    hub.addDevice(p.id, { name: 'Phone ' + i, post: (m) => {
      if (m.t !== 'res') return p.inbox.push(m);
      const w = p.waits.get(m.rid);
      p.waits.delete(m.rid);
      m.error ? w.reject(m.error) : w.resolve(m.value);
    } });
    p.call = (m) => new Promise((resolve, reject) => { p.waits.set(rid, { resolve, reject }); hub.receive(p.id, { ...m, rid: rid++ }); });
    p.tell = (m) => hub.receive(p.id, m);
    p.got = (t) => p.inbox.filter((m) => m.t === t);
    p.ip = () => hub.info(hub.devices.get(p.id)).ip;
    phones.push(p);
  }
  return { hub, phones };
}

async function pair(t = {}) {
  const l = lan(2, t);
  const [a, b] = l.phones;
  await a.call({ t: 'listen', port: 8080 });
  const c = await b.call({ t: 'connect', host: a.ip(), port: 8080 });
  return { ...l, a, b, c, toA: (data, size) => b.call({ t: 'send', conn: c.conn, side: 0, kind: 'x', data, size }), toB: (data) => a.call({ t: 'send', conn: c.conn, side: 1, kind: 'x', data }) };
}

test('data arrives in order, then the close', async () => {
  const { a, b, c, hub, toA } = await pair();
  hub.setQuality('flaky');
  for (let i = 0; i < 20; i++) toA(i);
  b.tell({ t: 'close', conn: c.conn, side: 0 });
  while (!a.got('closed').length) await sleep(20);
  assert.deepEqual(a.got('data').map((m) => m.data), [...Array(20).keys()]);
  assert.equal(a.got('closed')[0].error, undefined);
  assert.equal(hub.conns.size, 0);
});

test('connect errors match what a phone reports', async () => {
  const { hub, phones: [a, b] } = lan();
  const err = (host, port = 8080) => b.call({ t: 'connect', host, port }).then(() => 0, (e) => e.errno);
  assert.equal(await err(a.ip()), 111);
  assert.equal(await err('192.168.1.200'), 113);
  assert.equal(await err('192.168.50.21'), 110);
  assert.equal(await err('printer.local'), 7);
  await a.call({ t: 'listen', port: 8080, address: '127.0.0.1' });
  assert.equal(await err(a.ip()), 111);
  hub.setNetwork('p2', null);
  assert.equal(await err('192.168.1.21'), 101);
});

test('a phone can always reach itself, even offline', async () => {
  const { hub, phones: [a] } = lan();
  hub.setNetwork('p1', null);
  await a.call({ t: 'listen', port: 8080 });
  assert.ok((await a.call({ t: 'connect', host: '127.0.0.1', port: 8080 })).conn);
  await assert.rejects(a.call({ t: 'listen', port: 8080 }), { errno: 98 });
});

test('Wi-Fi off: own side fails at once, the other side only after the timeout', async () => {
  const { a, b, hub, toB } = await pair();
  hub.setNetwork('p2', null);
  assert.equal(b.got('closed')[0].error.errno, 103);
  await sleep(50);
  assert.equal(a.got('closed').length, 0);
  toB('anyone there?').catch(() => {});
  await sleep(200);
  assert.equal(a.got('closed')[0].error.errno, 110);
  assert.equal(hub.conns.size, 0);
});

test('Wi-Fi off and on again: the old connection is reset on next use', async () => {
  const { a, hub, toB } = await pair();
  hub.setNetwork('p2', null);
  hub.setNetwork('p2', 'home');
  toB('hi').catch(() => {});
  await sleep(60);
  assert.equal(a.got('closed')[0].error.errno, 104);
});

test('client isolation holds data back and delivers it when lifted', async () => {
  const { a, hub, toA } = await pair();
  hub.setIsolation(true);
  await toA('late');
  await sleep(60);
  assert.equal(a.got('data').length, 0);
  hub.setIsolation(false);
  await sleep(60);
  assert.equal(a.got('data')[0].data, 'late');
});

test('a sender is slowed to the speed of the network', async () => {
  const { hub, toA } = await pair();
  hub.networks.home.busyUntil = 0;
  const t0 = Date.now();
  for (let i = 0; i < 20; i++) await toA('x', 200000);
  assert.ok(Date.now() - t0 > 300, 'took ' + (Date.now() - t0));
});

test('restarting the app closes its connections and withdraws its services', async () => {
  const { a, b, hub } = await pair();
  await b.call({ t: 'publish', name: 'Room', type: '_r._tcp', port: 1 });
  await a.call({ t: 'browse', type: '_r._tcp' });
  await sleep(100);
  b.tell({ t: 'hello' });
  await sleep(50);
  assert.equal(a.got('closed').length, 1);
  assert.deepEqual(a.got('service').map((m) => m.event), ['found', 'lost']);
  assert.equal(hub.services.length, 0);
});

test('discovery: rename on conflict, resolve, networks kept apart, expiry', async () => {
  const { hub, phones: [a, b, c] } = lan(3);
  hub.setNetwork('p3', 'guest');
  assert.equal((await a.call({ t: 'publish', name: 'Room', type: '_r._tcp', port: 9, attributes: { k: 'v' } })).name, 'Room');
  const second = await b.call({ t: 'publish', name: 'Room', type: '_r._tcp', port: 9 });
  assert.equal(second.name, 'Room (2)');
  b.tell({ t: 'unpublish', id: second.id });
  await b.call({ t: 'browse', type: '_r._tcp' });
  await c.call({ t: 'browse', type: '_r._tcp' });
  await sleep(120);
  assert.deepEqual(b.got('service').map((m) => m.service.name), ['Room']);
  assert.equal(c.got('service').length, 0);
  const r = await b.call({ t: 'resolve', name: 'Room', type: '_r._tcp' });
  assert.equal(r.host, a.ip());
  assert.equal(r.attributes.k, 'v');
  hub.setNetwork('p1', null); // vanishes without saying goodbye
  await sleep(100);
  assert.equal(b.got('service').length, 1);
  await sleep(200);
  assert.equal(b.got('service')[1].event, 'lost');
});

test('ports and addresses an app may not use', async () => {
  const { phones: [a] } = lan();
  await assert.rejects(a.call({ t: 'listen', port: 80 }), { errno: 13 });
  await assert.rejects(a.call({ t: 'listen', port: 8080, address: '10.9.9.9' }), { errno: 99 });
  await a.call({ t: 'listen', port: 8080, address: '127.0.0.1' });
  await assert.rejects(a.call({ t: 'connect', host: a.ip(), port: 8080 }), { errno: 111 });
});

test('a restarted app gets no answers meant for the old one', async () => {
  const { hub, phones: [a, b] } = lan();
  await a.call({ t: 'listen', port: 8080 });
  b.call({ t: 'connect', host: a.ip(), port: 8080 });
  b.tell({ t: 'hello' });
  await sleep(60);
  assert.equal(b.waits.size, 1);
  assert.equal(a.got('incoming').length, 0);
  assert.equal(hub.conns.size, 0);
});

test('a service that blinks before it is found is not reported lost later', async () => {
  const { hub, phones: [a, b] } = lan(2, { mdnsTtlMs: 150 });
  await a.call({ t: 'publish', name: 'Room', type: '_r._tcp', port: 9000 });
  await b.call({ t: 'browse', type: '_r._tcp' });
  hub.setNetwork('p1', null);
  await sleep(100);
  hub.setNetwork('p1', 'home');
  await sleep(300);
  assert.deepEqual(b.got('service').map((m) => m.event), ['found']);
});
