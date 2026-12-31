/**
 * Flatpak updates itself (owner 31.12.2026: "обновление одной кнопкой"). A program in a Flatpak may ask Flatpak's own service,
 * org.freedesktop.portal.Flatpak on the session bus, to update it and to start the new version; no permission in the
 * manifest is needed. The system asks the person once ("Update EasyBeat.School?") and remembers the answer.
 *
 * It takes the new version from the source the program was installed from (docs/desktop-updates.md, "Flatpak"). A program
 * installed from an old file has no source: the service answers "empty" or an error, and the window gives the command.
 *
 * Node has no D-Bus, so here is as much of the protocol as these three calls need.
 * Interface: github.com/flatpak/flatpak/blob/main/data/org.freedesktop.portal.Flatpak.xml
 */
const net = require('net');

const DEST = 'org.freedesktop.portal.Flatpak', PATH = '/org/freedesktop/portal/Flatpak', MONITOR = 'org.freedesktop.portal.Flatpak.UpdateMonitor';
const ALIGN = { y: 1, g: 1, v: 1, n: 2, q: 2, b: 4, i: 4, u: 4, s: 4, o: 4, h: 4, a: 4, x: 8, t: 8, d: 8, '(': 8, '{': 8 };
const LATEST_VERSION = 2; // Spawn: the version installed now, not the one that is running
const ANSWER_MS = 25_000;
const SILENT_MS = 10 * 60_000; // no word about an update for so long: it is not coming

/** The end of the one complete type that begins at i. */
const typeEnd = (sig, i) => {
  if (sig[i] === 'a') return typeEnd(sig, i + 1);
  if (sig[i] !== '(' && sig[i] !== '{') return i + 1;
  const close = sig[i] === '(' ? ')' : '}';
  for (i += 1; sig[i] !== close; ) i = typeEnd(sig, i);
  return i + 1;
};
const split = (sig) => { const out = []; for (let i = 0; i < sig.length; ) { const e = typeEnd(sig, i); out.push(sig.slice(i, e)); i = e; } return out; };

class Writer {
  constructor() { this.b = []; }
  align(n) { while (this.b.length % n) this.b.push(0); }
  u32(v) { this.align(4); this.b.push(v & 255, (v >>> 8) & 255, (v >>> 16) & 255, (v >>> 24) & 255); }
  bytes(s) { for (const x of Buffer.from(s, 'utf8')) this.b.push(x); this.b.push(0); }
  put(type, v) {
    const c = type[0];
    if (c === 'y') this.b.push(v);
    else if (c === 'u' || c === 'b') this.u32(Number(v));
    else if (c === 's' || c === 'o') { this.u32(Buffer.byteLength(v)); this.bytes(v); }
    else if (c === 'g') { this.b.push(v.length); this.bytes(v); }
    else if (c === 'v') { this.put('g', v[0]); this.put(v[0], v[1]); }
    else if (c === 'a') {
      const inner = type.slice(1);
      this.u32(0); const at = this.b.length - 4;
      this.align(ALIGN[inner[0]]); const from = this.b.length;
      for (const x of v) this.put(inner, x);
      const n = this.b.length - from;
      for (let k = 0; k < 4; k += 1) this.b[at + k] = (n >>> (8 * k)) & 255;
    } else if (c === '(' || c === '{') { this.align(8); split(type.slice(1, -1)).forEach((t, k) => this.put(t, v[k])); }
    else throw new Error(`dbus: cannot write ${type}`);
  }
}

class Reader {
  constructor(buf, little) { this.b = buf; this.p = 0; this.le = little; }
  align(n) { this.p = Math.ceil(this.p / n) * n; }
  int(n, signed) { this.align(n); const at = this.p; this.p += n; return this.le ? (signed ? this.b.readIntLE(at, n) : this.b.readUIntLE(at, n)) : (signed ? this.b.readIntBE(at, n) : this.b.readUIntBE(at, n)); }
  text(n) { const s = this.b.toString('utf8', this.p, this.p + n); this.p += n + 1; return s; }
  get(type) {
    const c = type[0];
    if (c === 'y') return this.b[this.p++];
    if (c === 'u' || c === 'h') return this.int(4);
    if (c === 'b') return this.int(4) !== 0;
    if (c === 'i') return this.int(4, true);
    if (c === 'q') return this.int(2);
    if (c === 'n') return this.int(2, true);
    if (c === 'x' || c === 't') { this.align(8); this.p += 8; return this.b[`read${c === 't' ? 'BigUInt64' : 'BigInt64'}${this.le ? 'LE' : 'BE'}`](this.p - 8); }
    if (c === 'd') { this.align(8); this.p += 8; return this.b[this.le ? 'readDoubleLE' : 'readDoubleBE'](this.p - 8); }
    if (c === 's' || c === 'o') return this.text(this.int(4));
    if (c === 'g') return this.text(this.b[this.p++]);
    if (c === 'v') return this.get(this.get('g'));
    if (c === 'a') {
      const n = this.int(4), inner = type.slice(1); this.align(ALIGN[inner[0]]);
      const end = this.p + n, out = [];
      while (this.p < end) out.push(this.get(inner));
      return inner[0] === '{' ? Object.fromEntries(out) : out;
    }
    if (c === '(' || c === '{') { this.align(8); return split(type.slice(1, -1)).map((t) => this.get(t)); }
    throw new Error(`dbus: cannot read ${type}`);
  }
}

const FIELD = { path: 1, iface: 2, member: 3, error: 4, reply: 5, dest: 6, sender: 7, sig: 8 };
/** A method call as bytes. */
const encodeCall = ({ serial, dest, path, iface, member, sig = '', args = [] }) => {
  const body = new Writer(); split(sig).forEach((t, i) => body.put(t, args[i]));
  const head = new Writer();
  head.b.push(0x6c, 1, 0, 1); head.u32(body.b.length); head.u32(serial);
  const fields = [[FIELD.path, ['o', path]], [FIELD.dest, ['s', dest]], [FIELD.iface, ['s', iface]], [FIELD.member, ['s', member]]];
  if (sig) fields.push([FIELD.sig, ['g', sig]]);
  head.put('a(yv)', fields); head.align(8);
  return Buffer.from([...head.b, ...body.b]);
};
/** The first message in the bytes, or null while it is not all here. */
const decode = (buf) => {
  if (buf.length < 16) return null;
  const little = buf[0] === 0x6c, u = (at) => (little ? buf.readUInt32LE(at) : buf.readUInt32BE(at));
  const start = Math.ceil((16 + u(12)) / 8) * 8, size = start + u(4);
  if (buf.length < size) return null;
  const r = new Reader(buf, little); r.p = 12;
  const f = new Map(r.get('a(yv)')), body = new Reader(buf.subarray(start, size), little);
  return { size, type: buf[1], serial: u(8), path: f.get(FIELD.path), iface: f.get(FIELD.iface), member: f.get(FIELD.member), error: f.get(FIELD.error), reply: f.get(FIELD.reply),
    body: split(f.get(FIELD.sig) || '').map((t) => body.get(t)) };
};

/** One connection to the session bus. */
const connect = (address = process.env.DBUS_SESSION_BUS_ADDRESS || '') => new Promise((resolve, reject) => {
  const one = address.split(';').map((a) => /^unix:(?:.*,)?(path|abstract)=([^,]+)/.exec(a)).find(Boolean);
  if (!one) { reject(new Error('no session bus')); return; }
  const place = decodeURIComponent(one[2]);
  const socket = net.connect(one[1] === 'abstract' ? `\0${place}` : place);
  const waiting = new Map(), listeners = new Set();
  let buf = Buffer.alloc(0), ready = false, serial = 0;
  const fail = (e) => { reject(e); for (const w of waiting.values()) w.no(e); waiting.clear(); for (const l of listeners) l(null, e); };
  const bus = {
    call: (m) => new Promise((ok, no) => {
      serial += 1; const mine = serial;
      const timer = setTimeout(() => { waiting.delete(mine); no(new Error(`${m.member}: no answer`)); }, ANSWER_MS);
      waiting.set(mine, { ok: (v) => { clearTimeout(timer); ok(v); }, no: (e) => { clearTimeout(timer); no(e); } });
      socket.write(encodeCall({ ...m, serial: mine }));
    }),
    onSignal: (fn) => { listeners.add(fn); return () => listeners.delete(fn); },
    close: () => socket.destroy(),
  };
  socket.on('connect', () => socket.write(`\0AUTH EXTERNAL ${Buffer.from(String(process.getuid())).toString('hex')}\r\n`));
  socket.on('error', fail);
  socket.on('close', () => fail(new Error('the bus closed')));
  socket.on('data', (d) => {
    buf = Buffer.concat([buf, d]);
    if (!ready) {
      const end = buf.indexOf('\r\n'); if (end < 0) return;
      const line = buf.toString('latin1', 0, end); buf = buf.subarray(end + 2);
      if (!line.startsWith('OK')) { fail(new Error(`bus: ${line}`)); socket.destroy(); return; }
      ready = true; socket.write('BEGIN\r\n');
      bus.call({ dest: 'org.freedesktop.DBus', path: '/org/freedesktop/DBus', iface: 'org.freedesktop.DBus', member: 'Hello' }).then(() => resolve(bus), fail);
    }
    try {
      for (let m = decode(buf); m; m = decode(buf)) {
        buf = buf.subarray(m.size);
        const w = waiting.get(m.reply);
        if (m.type === 4) for (const l of [...listeners]) l(m);
        else if (w) { waiting.delete(m.reply); if (m.type === 3) w.no(new Error(`${m.error}: ${m.body[0] || ''}`)); else w.ok(m.body); }
      }
    } catch (e) { fail(e); socket.destroy(); }
  });
});

/**
 * Asks Flatpak to update this program. Resolves with true: the new version is installed (this one runs on);
 * false: the source has nothing newer, or there is no source. Throws when it is refused or breaks.
 */
const updateSelf = async ({ onProgress = () => {}, address } = {}) => {
  const bus = await connect(address);
  try {
    let handle = null; const early = []; let heard = () => {};
    const done = new Promise((ok, no) => {
      let quiet; const still = () => { clearTimeout(quiet); quiet = setTimeout(() => no(new Error('no word from Flatpak')), SILENT_MS); };
      const end = (fn, v) => { clearTimeout(quiet); fn(v); };
      still();
      heard = (m, broke) => {
        if (broke) { end(no, broke); return; }
        if (m.iface !== MONITOR || m.member !== 'Progress') return;
        if (!handle) { early.push(m); return; }
        if (m.path !== handle) return;
        still();
        const { status = 0, op = 0, n_ops: ops = 0, progress = 0, error, error_message: words } = m.body[0] || {};
        if (status === 0) { if (ops) onProgress(Math.min(1, (op + progress / 100) / ops)); }
        else if (status === 1) end(ok, false);
        else if (status === 2) end(ok, true);
        else end(no, new Error(`${error || 'failed'}: ${words || ''}`));
      };
    });
    done.catch(() => {}); // it may break before anybody waits for it
    bus.onSignal((m, broke) => heard(m, broke));
    [handle] = await bus.call({ dest: DEST, path: PATH, iface: DEST, member: 'CreateUpdateMonitor', sig: 'a{sv}', args: [[]] });
    early.splice(0).forEach((m) => heard(m));
    await bus.call({ dest: DEST, path: handle, iface: MONITOR, member: 'Update', sig: 'sa{sv}', args: ['', []] });
    return await done;
  } finally { bus.close(); }
};

/** Starts the installed (new) version once `lock`, the running one's mark that it is open, is gone. */
const startLatest = async ({ lock, address }) => {
  const z = (s) => [...Buffer.from(s, 'utf8'), 0];
  const wait = 'i=0; while [ -L "$0" ] && [ $i -lt 60 ]; do sleep 0.5; i=$((i+1)); done; exec easybeat-school';
  const bus = await connect(address);
  try {
    await bus.call({ dest: DEST, path: PATH, iface: DEST, member: 'Spawn', sig: 'ayaaya{uh}a{ss}ua{sv}', args: [z('/'), ['sh', '-c', wait, lock].map(z), [], [], LATEST_VERSION, []] });
  } finally { bus.close(); }
};

module.exports = { updateSelf, startLatest, encodeCall, decode };
