// The simulated Wi-Fi: an access point, a DHCP server, TCP and mDNS, in memory.
// It has no DOM or framework dependency. Phones talk to it with plain messages
// (see device.js), so any app that can run in a browser tab can join.
(function (root) {
  'use strict';

  const ERR = {
    NETUNREACH: [101, 'Network is unreachable'],
    ABORTED: [103, 'Software caused connection abort'],
    RESET: [104, 'Connection reset by peer'],
    TIMEDOUT: [110, 'Connection timed out'],
    REFUSED: [111, 'Connection refused'],
    HOSTUNREACH: [113, 'No route to host'],
    ACCES: [13, 'Permission denied'],
    ADDRINUSE: [98, 'Address already in use'],
    ADDRNOTAVAIL: [99, 'Cannot assign requested address'],
    NOHOST: [7, 'No address associated with hostname'],
  };

  const DEFAULT_TIMERS = {
    arpMs: 3000, // real: about 3 s before "No route to host"
    synMs: 30000, // real: about 2 min before a silent connect times out
    rtoMs: 60000, // real: about 15 min before unacknowledged data kills a connection
    mdnsTtlMs: 120000, // real: 120 s before a vanished service is dropped
  };

  const QUALITY = {
    good: { latency: 4, jitter: 3, loss: 0, bytesPerSec: 8e6 },
    slow: { latency: 90, jitter: 40, loss: 0.01, bytesPerSec: 150e3 },
    flaky: { latency: 40, jitter: 160, loss: 0.15, bytesPerSec: 600e3 },
  };

  const WINDOW = 256 * 1024;
  const isLoopback = (h) => h === 'localhost' || h === '::1' || /^127\./.test(h);

  class LanHub {
    constructor(opts = {}) {
      this.timers = Object.assign({}, DEFAULT_TIMERS, opts.timers);
      this.onEvent = opts.onEvent || (() => {});
      this.random = opts.random || Math.random;
      this.networks = {
        home: { ssid: 'Home Wi-Fi', subnet: '192.168.1.', busyUntil: 0 },
        guest: { ssid: 'Guest Wi-Fi', subnet: '192.168.50.', busyUntil: 0 },
      };
      this.quality = 'good';
      this.isolation = false;
      this.devices = new Map();
      this.conns = new Map();
      this.services = [];
      this.browses = [];
      this.nextId = 1;
      this.nextHost = 21;
    }

    // ---- phones -----------------------------------------------------------

    addDevice(id, { name, network = 'home', post }) {
      this.devices.set(id, {
        id, name, network, post, host: this.nextHost++, listeners: new Map(), nextPort: 40000 + this.nextId, run: 0,
      });
    }

    ip(dev) {
      return dev.network ? this.networks[dev.network].subnet + dev.host : null;
    }

    info(dev) {
      const n = dev.network && this.networks[dev.network];
      return { id: dev.id, name: dev.name, ip: this.ip(dev), ssid: n ? n.ssid : null, online: !!n };
    }

    /** Moves a phone to another network, or turns its Wi-Fi off (null). */
    setNetwork(id, network) {
      const dev = this.devices.get(id);
      if (!dev || dev.network === network) return;
      const wasOnline = !!dev.network;
      if (wasOnline) this._linkDown(dev);
      dev.network = network;
      this._log(dev, network ? `joined ${this.networks[network].ssid} as ${this.ip(dev)}` : 'turned Wi-Fi off');
      dev.post({ t: 'net', info: this.info(dev) });
      this._recheck();
    }

    setQuality(q) {
      this.quality = q;
      this._log(null, `signal is now ${q}`);
    }

    setIsolation(on) {
      this.isolation = on;
      this._log(null, on ? 'router now blocks phones from reaching each other' : 'phones can reach each other again');
      this._recheck();
    }

    /** The app on this phone was closed or restarted: the OS cleans up after it. */
    reset(id) {
      const dev = this.devices.get(id);
      if (!dev) return;
      dev.run++; // whatever the old app was still waiting for is not for the new one
      dev.listeners.clear();
      for (const c of [...this.conns.values()]) {
        c.ends.forEach((e, side) => { if (e.dev === dev && !e.closed) this._close(c, side); });
      }
      this.browses.filter((b) => b.dev === dev).forEach((b) => this._stopBrowse(b));
      this.services.filter((s) => s.dev === dev).forEach((s) => this._withdraw(s));
    }

    removeDevice(id) {
      const dev = this.devices.get(id);
      if (!dev) return;
      this.setNetwork(id, null); // it vanishes, without a goodbye
      this.reset(id);
      dev.post = () => {};
      this.devices.delete(id);
    }

    _linkDown(dev) {
      for (const c of [...this.conns.values()]) {
        if (c.loop) continue;
        c.ends.forEach((e, side) => { if (e.dev === dev) this._kill(c, side, ERR.ABORTED); });
      }
      for (const b of this.browses) {
        if (b.dev === dev) for (const key of [...b.seen.keys()]) this._lose(b, key);
      }
    }

    _recheck() {
      for (const c of [...this.conns.values()]) { this._pump(c, 0); this._pump(c, 1); }
      for (const b of this.browses) this._scan(b);
    }

    _reach(a, b) {
      if (a === b) return true;
      return this.devices.has(a.id) && this.devices.has(b.id) && !!a.network && a.network === b.network && !this.isolation;
    }

    _latency() {
      const q = QUALITY[this.quality];
      let ms = q.latency + this.random() * q.jitter;
      // A lost packet reaches a TCP app as a retransmission delay, not as missing data.
      for (let rto = 200; this.random() < q.loss && rto < 3000; rto *= 2) ms += rto;
      return ms;
    }

    _log(dev, text) {
      this.onEvent({ device: dev ? dev.id : null, text });
    }

    // ---- messages from phones ---------------------------------------------

    receive(id, m) {
      const dev = this.devices.get(id);
      if (!dev) return;
      const run = dev.run;
      const ok = (value) => dev.run === run && dev.post({ t: 'res', rid: m.rid, value });
      const fail = (err) => dev.run === run && dev.post({ t: 'res', rid: m.rid, error: { errno: err[0], message: err[1] } });
      switch (m.t) {
        case 'hello': this.reset(id); return dev.post({ t: 'welcome', info: this.info(dev) });
        case 'listen': return this._listen(dev, m, ok, fail);
        case 'unlisten': dev.listeners.delete(m.port); return;
        case 'connect': return this._connect(dev, m, ok, fail);
        case 'send': return this._send(dev, m, ok, fail);
        case 'close': { const c = this.conns.get(m.conn); if (c && c.ends[m.side].dev === dev) this._close(c, m.side); return; }
        case 'publish': return this._publish(dev, m, ok);
        case 'unpublish': { const s = this.services.find((x) => x.id === m.id && x.dev === dev); if (s) this._withdraw(s); return; }
        case 'browse': return this._browse(dev, m, ok);
        case 'unbrowse': { const b = this.browses.find((x) => x.id === m.id && x.dev === dev); if (b) this._stopBrowse(b); return; }
        case 'resolve': return this._resolve(dev, m, ok, fail);
      }
    }

    // ---- TCP --------------------------------------------------------------

    _listen(dev, m, ok, fail) {
      let port = m.port;
      const at = m.address || '0.0.0.0';
      if (port && port < 1024) return fail(ERR.ACCES);
      if (!['0.0.0.0', '::', this.ip(dev)].includes(at) && !isLoopback(at)) return fail(ERR.ADDRNOTAVAIL);
      if (!port) do port = dev.nextPort++; while (dev.listeners.has(port));
      if (dev.listeners.has(port)) return fail(ERR.ADDRINUSE);
      dev.listeners.set(port, { loopbackOnly: isLoopback(at) });
      ok({ port });
    }

    _connect(dev, m, ok, fail) {
      const viaLoopback = isLoopback(m.host);
      const loop = viaLoopback || m.host === this.ip(dev);
      const run = dev.run;
      const later = (ms, err) => setTimeout(() => fail(err), ms);
      let target = dev;
      if (!loop) {
        if (!/^\d+\.\d+\.\d+\.\d+$/.test(m.host)) return later(50, ERR.NOHOST);
        if (!dev.network) return later(0, ERR.NETUNREACH);
        if (!m.host.startsWith(this.networks[dev.network].subnet)) return later(this.timers.synMs, ERR.TIMEDOUT);
        target = [...this.devices.values()].find((d) => this.ip(d) === m.host);
        if (!target || !this._reach(dev, target)) {
          this._log(dev, `cannot reach ${m.host}:${m.port}`);
          return later(this.timers.arpMs, ERR.HOSTUNREACH);
        }
      }
      setTimeout(() => {
        if (dev.run !== run) return;
        if (!loop && !this._reach(dev, target)) return later(this.timers.arpMs, dev.network ? ERR.HOSTUNREACH : ERR.NETUNREACH);
        const l = target.listeners.get(m.port);
        if (!l || (l.loopbackOnly && !viaLoopback)) {
          this._log(dev, `was refused by ${target.name} on port ${m.port}`);
          return fail(ERR.REFUSED);
        }
        const localIp = viaLoopback ? '127.0.0.1' : this.ip(dev);
        const remoteIp = viaLoopback ? '127.0.0.1' : this.ip(target);
        const localPort = dev.nextPort++;
        const end = (d) => ({ dev: d, closed: false, queue: [], bytes: 0, lastAt: 0, timer: null, rto: null, waiting: [] });
        const c = { id: 'c' + this.nextId++, loop, ends: [end(dev), end(target)] };
        this.conns.set(c.id, c);
        if (!loop) this._log(dev, `connected to ${target.name} on port ${m.port}`);
        target.post({ t: 'incoming', port: m.port, conn: c.id, side: 1, meta: m.meta, address: localIp, remotePort: localPort });
        ok({ conn: c.id, side: 0, address: remoteIp, remotePort: m.port, localPort });
      }, loop ? 0 : this._latency() * 2);
    }

    _send(dev, m, ok, fail) {
      const c = this.conns.get(m.conn);
      const e = c && c.ends[m.side];
      if (!e || e.dev !== dev || e.closed) return fail(ERR.RESET);
      const size = m.size || 64;
      e.queue.push({ kind: m.kind, data: m.data, size, at: this._due(c, e, size) });
      e.bytes += size;
      if (e.bytes <= WINDOW) ok(); else e.waiting.push({ ok, fail });
      this._pump(c, m.side);
    }

    _due(c, e, size) {
      if (c.loop) return Date.now();
      const net = e.dev.network && this.networks[e.dev.network];
      const now = Date.now();
      if (!net) return now;
      const tx = (size / QUALITY[this.quality].bytesPerSec) * 1000;
      net.busyUntil = Math.max(now, net.busyUntil) + tx;
      // TCP keeps order, so nothing arrives before what was sent earlier.
      return (e.lastAt = Math.max(e.lastAt, net.busyUntil + this._latency()));
    }

    _pump(c, side) {
      const e = c.ends[side];
      const peer = c.ends[1 - side];
      clearTimeout(e.timer);
      e.timer = null;
      if (!e.queue.length || !this.conns.has(c.id)) return;
      if (!c.loop && !this._reach(e.dev, peer.dev)) {
        if (!e.rto) {
          e.rto = setTimeout(() => {
            this._log(e.dev, `gave up on ${peer.dev.name}: no reply`);
            this._kill(c, side, ERR.TIMEDOUT);
          }, this.timers.rtoMs);
        }
        return;
      }
      if (e.rto) {
        clearTimeout(e.rto);
        e.rto = null;
        for (const item of e.queue) item.at = this._due(c, e, item.size);
      }
      e.timer = setTimeout(() => {
        const due = Date.now();
        while (e.queue.length && e.queue[0].at <= due + 1) {
          if (!c.loop && !this._reach(e.dev, peer.dev)) break;
          const item = e.queue.shift();
          if (peer.closed) {
            // The other phone no longer knows this connection and says so.
            if (!item.fin) return this._kill(c, side, ERR.RESET);
            return this._drop(c);
          }
          if (item.fin) {
            peer.closed = true;
            peer.dev.post({ t: 'closed', conn: c.id, side: 1 - side });
            return this._drop(c);
          }
          peer.dev.post({ t: 'data', conn: c.id, side: 1 - side, kind: item.kind, data: item.data });
          e.bytes -= item.size;
          if (!c.loop) this.onEvent({ device: e.dev.id, to: peer.dev.id, bytes: item.size });
        }
        while (e.waiting.length && e.bytes <= WINDOW) e.waiting.shift().ok();
        this._pump(c, side);
      }, Math.max(0, e.queue[0].at - Date.now()));
    }

    /** Orderly close: whatever was already sent still arrives first. */
    _close(c, side) {
      const e = c.ends[side];
      if (e.closed) return;
      e.closed = true;
      const at = e.queue.length ? e.queue[e.queue.length - 1].at : this._due(c, e, 0);
      e.queue.push({ fin: true, size: 0, at });
      this._pump(c, side);
    }

    /** This end dies with an error. The other end is not told. */
    _kill(c, side, err) {
      const e = c.ends[side];
      const told = e.closed;
      e.closed = true;
      e.queue = [];
      clearTimeout(e.timer);
      clearTimeout(e.rto);
      e.rto = null;
      const error = { errno: err[0], message: err[1] };
      e.waiting.splice(0).forEach((w) => w.fail(err));
      if (!told) e.dev.post({ t: 'closed', conn: c.id, side, error });
      const peer = c.ends[1 - side];
      if (peer.closed && !peer.queue.length) this._drop(c);
      else this._pump(c, 1 - side);
    }

    _drop(c) {
      this.conns.delete(c.id);
      for (const e of c.ends) {
        clearTimeout(e.timer);
        clearTimeout(e.rto);
        e.waiting.splice(0).forEach((w) => w.fail(ERR.RESET));
      }
    }

    // ---- mDNS -------------------------------------------------------------

    _publish(dev, m, ok) {
      let name = m.name;
      const taken = (n) => this.services.some((s) => s.name === n && s.type === m.type && this._reach(s.dev, dev));
      for (let i = 2; taken(name); i++) name = `${m.name} (${i})`;
      const s = { id: 's' + this.nextId++, dev, name, type: m.type, port: m.port, attributes: m.attributes || {} };
      this.services.push(s);
      this._log(dev, `advertises “${name}” (${m.type})`);
      ok({ id: s.id, name });
      for (const b of this.browses) this._scan(b);
    }

    _withdraw(s) {
      this.services = this.services.filter((x) => x !== s);
      this._log(s.dev, `stopped advertising “${s.name}”`);
      for (const b of this.browses) {
        if (b.seen.has(s.id) && this._reach(b.dev, s.dev)) {
          setTimeout(() => this._lose(b, s.id), b.dev === s.dev ? 5 : this._latency());
        } else this._scan(b);
      }
    }

    _browse(dev, m, ok) {
      const b = { id: 'b' + this.nextId++, dev, type: m.type, seen: new Map() };
      this.browses.push(b);
      this._log(dev, `searches for ${m.type}`);
      ok({ id: b.id });
      this._scan(b);
    }

    _stopBrowse(b) {
      this.browses = this.browses.filter((x) => x !== b);
      for (const v of b.seen.values()) { clearTimeout(v.timer); clearTimeout(v.expiry); }
      b.seen.clear();
    }

    _scan(b) {
      const visible = (s) => s.type === b.type && !!b.dev.network && !!s.dev.network && this._reach(b.dev, s.dev);
      for (const s of this.services) {
        const seen = b.seen.get(s.id);
        if (!visible(s)) continue;
        if (seen) { clearTimeout(seen.expiry); seen.expiry = null; continue; }
        const entry = { service: s, told: false, expiry: null };
        b.seen.set(s.id, entry);
        entry.timer = setTimeout(() => {
          if (!this.services.includes(s) || !visible(s)) {
            clearTimeout(entry.expiry);
            return b.seen.delete(s.id);
          }
          entry.told = true;
          b.dev.post({ t: 'service', id: b.id, event: 'found', service: this._describe(s) });
          if (s.dev !== b.dev) this._log(b.dev, `found “${s.name}” from ${s.dev.name}`);
        }, 60 + this._latency());
      }
      for (const [key, v] of b.seen) {
        const alive = this.services.includes(v.service) && visible(v.service);
        if (!alive && !v.expiry) v.expiry = setTimeout(() => this._lose(b, key), this.timers.mdnsTtlMs);
      }
    }

    _lose(b, key) {
      const v = b.seen.get(key);
      if (!v) return;
      clearTimeout(v.timer);
      clearTimeout(v.expiry);
      b.seen.delete(key);
      if (v.told) b.dev.post({ t: 'service', id: b.id, event: 'lost', service: this._describe(v.service) });
    }

    _describe(s) {
      return { name: s.name, type: s.type, port: s.port, attributes: s.attributes };
    }

    _resolve(dev, m, ok, fail) {
      setTimeout(() => {
        const s = this.services.find((x) => x.name === m.name && x.type === m.type && x.dev.network && this._reach(dev, x.dev));
        if (s) ok(Object.assign(this._describe(s), { host: this.ip(s.dev) }));
        else setTimeout(() => fail(ERR.TIMEDOUT), 2000);
      }, this._latency());
    }
  }

  LanHub.QUALITY = QUALITY;
  root.LanHub = LanHub;
  if (typeof module !== 'undefined') module.exports = { LanHub };
})(typeof window !== 'undefined' ? window : globalThis);
