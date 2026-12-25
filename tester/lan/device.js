// Runs inside each virtual phone, before the app. Gives the app `VLAN`: its
// Wi-Fi connection, plus the few phone features a browser tab does not have.
// Flutter apps reach it through flutter/virtual_lan; a React Native Web app
// can call it from its own replacements for native modules.
(function () {
  'use strict';

  const pending = new Map();
  const listeners = new Map(); // port -> onConnection
  const conns = new Map(); // "id/side" -> Conn
  const browses = new Map();
  let openSheet = null; // closes the picker on show
  let nextRid = 1;
  let welcomed;

  const post = (m) => window.parent.postMessage({ vlan: m }, '*');
  const call = (m) => new Promise((resolve, reject) => {
    const rid = nextRid++;
    pending.set(rid, { resolve, reject });
    post(Object.assign({ rid }, m));
  });
  const failure = (e) => Object.assign(new Error(e.message), { errno: e.errno });

  class Conn {
    constructor(d) {
      Object.assign(this, { id: d.conn, side: d.side, meta: d.meta || null, address: d.address, remotePort: d.remotePort, localPort: d.localPort });
      this.closed = false;
      this._backlog = [];
      conns.set(this.id + '/' + this.side, this);
    }

    /** onData(kind, data), onClose(error or null). Anything that came earlier is replayed. */
    listen(onData, onClose) {
      this._onData = onData;
      this._onClose = onClose;
      this._backlog.splice(0).forEach((f) => f());
    }

    _data(kind, data) { this._run(() => this._onData(kind, data)); }

    _closed(error) {
      if (this.closed) return;
      this.closed = true;
      conns.delete(this.id + '/' + this.side);
      this._run(() => this._onClose(error ? failure(error) : null));
    }

    _run(f) { if (this._onData) f(); else this._backlog.push(f); }

    /** Resolves when the network has room for more. */
    send(kind, data) {
      const size = data == null ? 32 : data.byteLength || String(data).length;
      return call({ t: 'send', conn: this.id, side: this.side, kind, data, size });
    }

    close() {
      if (this.closed) return;
      this.closed = true;
      conns.delete(this.id + '/' + this.side);
      post({ t: 'close', conn: this.id, side: this.side });
    }
  }

  window.addEventListener('message', (ev) => {
    if (ev.source !== window.parent || !ev.data || !ev.data.vlan) return;
    const m = ev.data.vlan;
    if (m.t === 'welcome') {
      VLAN.info = m.info;
      for (const [k, v] of m.saved || []) VLAN.saved.set(k, v);
      welcomed(m.info);
    }
    else if (m.t === 'net') { VLAN.info = m.info; VLAN.onNetwork.forEach((f) => f(m.info)); }
    else if (m.t === 'back') { if (openSheet) openSheet(null); else if (VLAN.onBack) VLAN.onBack(); }
    else if (m.t === 'res') {
      const p = pending.get(m.rid);
      pending.delete(m.rid);
      if (p) m.error ? p.reject(failure(m.error)) : p.resolve(m.value);
    } else if (m.t === 'incoming') {
      const conn = new Conn(m);
      const f = listeners.get(m.port);
      if (f) f(conn); else conn.close();
    } else if (m.t === 'data') {
      const c = conns.get(m.conn + '/' + m.side);
      if (c) c._data(m.kind, m.data);
    } else if (m.t === 'closed') {
      const c = conns.get(m.conn + '/' + m.side);
      if (c) c._closed(m.error);
    } else if (m.t === 'service') {
      const f = browses.get(m.id);
      if (f) f(m.event, m.service);
    }
  });

  const VLAN = window.VLAN = {
    info: null,
    showSemantics: !!window.VLAN_SEMANTICS, // set by test scripts
    ready: new Promise((r) => { welcomed = r; }),
    /** An error the app did not catch: one red entry, with the nearest calls. */
    appError(message, stack) {
      const calls = stack.split('\n').filter((l) => l.trim() && !/wrapException|_wrapJs|_async|_Future|_Zone|Zone\./.test(l));
      console.error([message, ...calls.slice(0, 5)].join('\n'));
    },
    onNetwork: [],
    onBack: null,
    /** What this phone kept from before the app was restarted. */
    saved: new Map(),
    save(key, value) { post({ t: 'save', key, value }); },

    async listen(port, address, onConnection) {
      const r = await call({ t: 'listen', port, address });
      listeners.set(r.port, onConnection);
      return { port: r.port, close() { listeners.delete(r.port); post({ t: 'unlisten', port: r.port }); } };
    },

    async connect(host, port, meta) {
      const r = await call({ t: 'connect', host, port, meta });
      return new Conn(r);
    },

    async publish(service) {
      const r = await call(Object.assign({ t: 'publish' }, service));
      return { name: r.name, stop() { post({ t: 'unpublish', id: r.id }); } };
    },

    async browse(type, onEvent) {
      const r = await call({ t: 'browse', type });
      browses.set(r.id, onEvent);
      return { stop() { browses.delete(r.id); post({ t: 'unbrowse', id: r.id }); } };
    },

    resolve(name, type) { return call({ t: 'resolve', name, type }); },

    pickFiles, pickFolder,
  };

  // ---- pickers ------------------------------------------------------------

  const CSS = `.vl{position:fixed;inset:0;z-index:99999;display:flex;align-items:flex-end;background:#0008;font:16px/1.4 Roboto,system-ui,sans-serif}
.vl>div{width:100%;background:#fff;color:#1a1c22;border-radius:20px 20px 0 0;padding:20px 16px;display:grid;gap:8px}
.vl b{font-size:18px;padding:0 8px 4px}.vl button{font:inherit;text-align:left;min-height:48px;padding:8px 14px;border:0;border-radius:12px;background:#eceef4;color:inherit;cursor:pointer}
.vl button:focus-visible{outline:3px solid #0a5cff}.vl small{display:block;color:#555b69;font-size:13px}`;

  function sheet(title, options) {
    return new Promise((resolve) => {
      const el = document.createElement('div');
      el.className = 'vl';
      const style = document.createElement('style');
      style.textContent = CSS;
      const box = document.createElement('div');
      box.setAttribute('role', 'dialog');
      box.setAttribute('aria-label', title);
      const b = document.createElement('b');
      b.textContent = title;
      box.append(b);
      const done = openSheet = (v) => { openSheet = null; el.remove(); resolve(v); };
      el.addEventListener('keydown', (e) => { if (e.key === 'Escape') done(null); });
      for (const [label, note, value] of options.concat([['Cancel', '', null]])) {
        const btn = document.createElement('button');
        btn.textContent = label;
        if (note) { const s = document.createElement('small'); s.textContent = note; btn.append(s); }
        btn.onclick = () => done(value);
        box.append(btn);
      }
      el.append(style, box);
      // Keep taps on the sheet from reaching the app underneath.
      for (const t of ['pointerdown', 'pointerup', 'click', 'keydown']) el.addEventListener(t, (e) => e.stopPropagation());
      document.body.append(el);
      box.querySelector('button').focus();
    });
  }

  /** Resolves to [{name, bytes: Uint8Array}], or null when cancelled. */
  async function pickFiles(extensions, multiple) {
    const ext = (extensions || []).map((e) => e.toLowerCase().replace(/^\./, ''));
    const samples = (window.VLAN_SAMPLES || []).filter((s) => !ext.length || ext.includes(s.name.split('.').pop().toLowerCase()));
    const input = document.createElement('input');
    input.type = 'file';
    input.multiple = !!multiple;
    if (ext.length) input.accept = ext.map((e) => '.' + e).join(',');
    const choice = await sheet('Open from', samples
      .map((s) => [s.name, 'Sample file', s])
      .concat([['Browse this computer', ext.length ? ext.map((e) => '.' + e).join(', ') : 'Any file', 'computer']]));
    if (!choice) return null;
    if (choice !== 'computer') {
      const r = await fetch(choice.url);
      if (!r.ok) throw new Error('Sample file missing: ' + choice.url);
      return [{ name: choice.name, bytes: new Uint8Array(await r.arrayBuffer()) }];
    }
    return new Promise((resolve) => {
      input.oncancel = () => resolve(null);
      input.onchange = async () => resolve(await Promise.all([...input.files].map(async (f) => ({ name: f.name, bytes: new Uint8Array(await f.arrayBuffer()) }))));
      input.click();
    });
  }

  function pickFolder() {
    return sheet('Choose a folder on this phone', ['Download', 'Music', 'Documents'].map((n) => [n, '/storage/emulated/0/' + n, '/storage/emulated/0/' + n]));
  }

  // ---- touch --------------------------------------------------------------

  // The mouse acts as a finger, so dragging scrolls as it does on a phone.
  for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel']) {
    window.addEventListener(type, (e) => {
      if (e.pointerType !== 'mouse' || e.button > 0) return;
      if (type === 'pointermove' && !e.buttons) return e.stopImmediatePropagation(); // a finger does not hover
      Object.defineProperty(e, 'pointerType', { value: 'touch' });
    }, true);
  }

  // ---- app log ------------------------------------------------------------

  for (const level of ['log', 'warn', 'error', 'info']) {
    const original = console[level].bind(console);
    console[level] = (...args) => {
      original(...args);
      try { post({ t: 'log', level, text: args.map(String).join(' ').slice(0, 4000) }); } catch (_) { /* unprintable */ }
    };
  }
  window.addEventListener('error', (e) => post({ t: 'log', level: 'error', text: String((e.error && e.error.stack) || e.message).slice(0, 4000) }));
  window.addEventListener('unhandledrejection', (e) => post({ t: 'log', level: 'error', text: String(e.reason) }));

  if (window.parent === window) document.title = 'Open the tester page, not this file';
  else post({ t: 'hello' });
})();
