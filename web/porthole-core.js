(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.PortholeCore = api;
})(typeof self !== 'undefined' ? self : this, function () {
  const KEYS = {KeyA:0,KeyS:1,KeyD:2,KeyF:3,KeyH:4,KeyG:5,KeyZ:6,KeyX:7,KeyC:8,KeyV:9,IntlBackslash:10,KeyB:11,KeyQ:12,KeyW:13,KeyE:14,KeyR:15,KeyY:16,KeyT:17,Digit1:18,Digit2:19,Digit3:20,Digit4:21,Digit6:22,Digit5:23,Equal:24,Digit9:25,Digit7:26,Minus:27,Digit8:28,Digit0:29,BracketRight:30,KeyO:31,KeyU:32,BracketLeft:33,KeyI:34,KeyP:35,Enter:36,KeyL:37,KeyJ:38,Quote:39,KeyK:40,Semicolon:41,Backslash:42,Comma:43,Slash:44,KeyN:45,KeyM:46,Period:47,Tab:48,Space:49,Backquote:50,Backspace:51,Escape:53,MetaRight:54,MetaLeft:55,ShiftLeft:56,CapsLock:57,AltLeft:58,ControlLeft:59,ShiftRight:60,AltRight:61,ControlRight:62,NumpadDecimal:65,NumpadMultiply:67,NumpadAdd:69,NumLock:71,NumpadDivide:75,NumpadEnter:76,NumpadSubtract:78,NumpadEqual:81,Numpad0:82,Numpad1:83,Numpad2:84,Numpad3:85,Numpad4:86,Numpad5:87,Numpad6:88,Numpad7:89,Numpad8:91,Numpad9:92,F5:96,F6:97,F7:98,F3:99,F8:100,F9:101,F11:103,F13:105,F14:107,F10:109,F12:111,F15:113,Help:114,Insert:114,Home:115,PageUp:116,Delete:117,F4:118,End:119,F2:120,PageDown:121,F1:122,ArrowLeft:123,ArrowRight:124,ArrowDown:125,ArrowUp:126,F16:106,F17:64,F18:79,F19:80,F20:90,IntlYen:93,IntlRo:94,NumpadComma:95,Lang1:104,Lang2:102,AudioVolumeUp:72,AudioVolumeDown:73,AudioVolumeMute:74,ContextMenu:110,Fn:63};

  const MODIFIER_CODES = new Set(['MetaLeft', 'MetaRight', 'ShiftLeft', 'ShiftRight', 'AltLeft', 'AltRight',
    'ControlLeft', 'ControlRight', 'CapsLock', 'Fn']);
  const MOVE_INTERVAL = 16;
  const PIXELS_PER_LINE = 16;
  const RETRY = { list: { every: 1000, times: 10 }, open: { every: 2000, times: 5 } };

  function mods(e, isMac) {
    let m = 0;
    if (e.shiftKey) m |= 1;
    if (e.altKey) m |= 4;
    if (isMac) { if (e.ctrlKey) m |= 2; if (e.metaKey) m |= 8; }
    else { if (e.ctrlKey) m |= 8; if (e.metaKey) m |= 2; }
    return m;
  }

  function pictureIn(r, videoWidth, videoHeight) {
    const vw = videoWidth || r.width, vh = videoHeight || r.height;
    const s = Math.min(r.width / vw, r.height / vh);
    const width = vw * s, height = vh * s;
    return { left: r.left + (r.width - width) / 2, top: r.top + (r.height - height) / 2, width, height };
  }

  function norm(clientX, clientY, r, videoWidth, videoHeight, clamp) {
    const { left, top, width, height } = pictureIn(r, videoWidth, videoHeight);
    if (!(width > 0 && height > 0)) return clamp ? { x: 0.5, y: 0.5 } : null;
    let x = (clientX - left) / width, y = (clientY - top) / height;
    if (clamp) return { x: Math.min(Math.max(x, 0), 1), y: Math.min(Math.max(y, 0), 1) };
    return (x < 0 || y < 0 || x > 1 || y > 1) ? null : { x, y };
  }

  const btnOf = (e) => [0, 2, 1, 3, 4][e.button] ?? null;

  const bit = (btn) => 1 << btn;

  const dragButton = (held) => [1, 2, 0, 3, 4].find(btn => held & bit(btn));

  function countClick(prev, now, x, y) {
    const near = Math.abs(x - prev.x) < 5 && Math.abs(y - prev.y) < 5;
    const count = (now - prev.t < 450 && near) ? prev.count + 1 : 1;
    return { t: now, x, y, count };
  }

  const shouldSendMove = (now, last) => now - last >= MOVE_INTERVAL;

  function scrollDelta(e) {
    const k = e.deltaMode === 1 ? PIXELS_PER_LINE : 1;
    return { dx: -e.deltaX * k, dy: -e.deltaY * k };
  }

  function createPointer(winId, isMac) {
    let held = 0, owner = null, last = null, lastMove = 0;
    const clicks = {};
    const at = (e, g, clamp) => norm(e.clientX, e.clientY, g.rect, g.vw, g.vh, clamp);
    const mouse = (kind, btn, p, rest) => ({ msg: { t: 'mouse', win: winId, kind, btn: Math.min(btn, 2), ...(btn > 2 && { code: btn }), x: p.x, y: p.y, ...rest }, reliable: kind !== 'move' });
    function press(e, g, now) {
      const btn = btnOf(e);
      const p = btn === null ? null : at(e, g, false);
      if (!p) return [];
      held |= bit(btn); owner = e.pointerId; last = p;
      clicks[btn] = countClick(clicks[btn] || { t: 0, x: 0, y: 0, count: 0 }, now, e.clientX, e.clientY);
      return [mouse('down', btn, p, { clicks: clicks[btn].count, mods: mods(e, isMac) })];
    }
    function letGo(which, p, m) {
      held &= ~which;
      return [0, 1, 2, 3, 4].filter(btn => which & bit(btn)).map(btn => mouse('up', btn, p, { clicks: clicks[btn].count, mods: m }));
    }
    return {
      get held() { return held; },
      down(e, g, now) { return [...letGo(held, last, 0), ...press(e, g, now)]; },
      up(e, g) { return held && e.pointerId === owner ? letGo(held, at(e, g, true), mods(e, isMac)) : []; },
      move(e, g, now) {
        if (held && e.pointerId !== owner) return [];
        const btn = btnOf(e);
        const pressed = btn !== null && e.buttons & bit(btn);
        if (pressed && !(held & bit(btn))) return press(e, g, now);
        const gone = !e.buttons ? held : btn !== null && !pressed ? held & bit(btn) : 0;
        if (gone) return letGo(gone, at(e, g, true), mods(e, isMac));
        if (!shouldSendMove(now, lastMove)) return [];
        lastMove = now;
        const p = at(e, g, !!held);
        if (!p) return [];
        if (!held) return [mouse('move', 0, p, { mods: mods(e, isMac) })];
        last = p;
        return [mouse('drag', dragButton(held), p, { mods: mods(e, isMac) })];
      },
      lost(e) { return held && e.pointerId === owner ? letGo(held, last, 0) : []; },
      release() { return letGo(held, last, 0); },
    };
  }

  const NEAR_MARGIN = 48;

  function placeDialog({ x, y, w, h, pw, ph }, picture, tab) {
    const scale = picture.width / pw;
    const size = Math.min(scale, tab.width / w, tab.height / h);
    const width = Math.round(w * size), height = Math.round(h * size);
    const near = x < pw + NEAR_MARGIN && x + w > -NEAR_MARGIN && y < ph + NEAR_MARGIN && y + h > -NEAR_MARGIN;
    const left = picture.left + (near ? x * scale : (picture.width - width) / 2);
    const top = picture.top + (near ? y * scale : Math.max(0, (picture.height - height) / 3));
    const inside = (at, start, room) => Math.round(Math.min(Math.max(at, start), start + Math.max(0, room)));
    return { left: inside(left, tab.left, tab.width - width), top: inside(top, tab.top, tab.height - height), width, height };
  }

  function createPictures(main) {
    const order = [main];
    const remove = (picture) => { if (order.includes(picture)) order.splice(order.indexOf(picture), 1); };
    return {
      order,
      get focused() { return order[order.length - 1]; },
      focus(picture) { remove(picture); order.push(picture); },
      remove,
      forKey(code, down) {
        if (!down) return order.find(p => p.keys.has(code)) || this.focused;
        for (const p of order) if (p !== this.focused) p.keys.delete(code);
        return this.focused;
      },
    };
  }

  const isChar = (k) => [...k].length === 1;

  const keyUps = (codes, winId, held) => codes.map(code => {
    held.delete(code);
    return { t: 'key', win: winId, code: KEYS[code], down: false, mods: 0 };
  });

  const releaseKeys = (winId, held) => keyUps([...held].reverse(), winId, held);

  const isAltGr = (e, isMac) => !isMac && !!e.getModifierState?.('AltGraph');

  function keyMessages(e, down, isMac, winId, held) {
    if (down && isAltGr(e, isMac)) {
      if (isChar(e.key)) return { prevent: true, send: [{ t: 'text', win: winId, s: e.key }] };
      if (e.key === 'Dead') return { prevent: true, send: [] };
    }
    const shortcut = isMac ? e.metaKey : e.ctrlKey;
    if (shortcut && e.code === 'KeyV' && (down || !held.has(e.code))) return { prevent: false, send: [] };
    const code = KEYS[e.code];
    if (code === undefined) {
      return { prevent: true, send: (down && isChar(e.key)) ? [{ t: 'text', win: winId, s: e.key }] : [] };
    }
    if (!down && !held.delete(e.code)) return { prevent: true, send: [] };
    const msg = { t: 'key', win: winId, code, down, mods: mods(e, isMac), s: isChar(e.key) ? e.key : undefined };
    if (!down) {
      const missed = isMac && e.code.startsWith('Meta') ? [...held].filter(c => !MODIFIER_CODES.has(c)) : [];
      return { prevent: true, send: [...keyUps(missed, winId, held), msg] };
    }
    if (isMac && e.metaKey && !MODIFIER_CODES.has(e.code)) {
      held.delete(e.code);
      return { prevent: true, send: [msg, { ...msg, down: false }] };
    }
    held.add(e.code);
    return { prevent: true, send: [msg] };
  }

  async function retry(fn, done, every, times, sleep = (ms) => new Promise(r => setTimeout(r, ms))) {
    for (let i = 0; i < times && !done(); i++) { fn(); await sleep(every); }
  }

  const pickerStatus = (n) => n === 0 ? 'No windows to share on the host.'
    : `${n} window${n === 1 ? '' : 's'} on the host. Each opens in its own tab.`;

  const windowLink = (id) => `?win=${id}`;

  const PASSWORD_CHANNEL = 'porthole-password';

  const cameFromPage = (referrer, origin) => referrer.startsWith(`${origin}/`);

  function answerPassword(channel, current) {
    channel.onmessage = (e) => {
      const pw = e.data === 'ask' && current();
      if (pw) channel.postMessage({ pw });
    };
  }

  function askPassword(channel, wait = 1000) {
    return new Promise(resolve => {
      const done = (pw) => { clearTimeout(timer); channel.close(); resolve(pw); };
      const timer = setTimeout(() => done(null), wait);
      channel.onmessage = (e) => { if (e.data.pw) done(e.data.pw); };
      channel.postMessage('ask');
    });
  }

  function passwordInAddress(search, hash) {
    const fromHash = new URLSearchParams(String(hash || '').replace(/^#/, '')).get('pw');
    const query = new URLSearchParams(search || '');
    const pw = fromHash || query.get('pw');
    if (!pw) return null;
    query.delete('pw');
    const rest = query.toString();
    return { pw, clean: rest ? `?${rest}` : '?' };
  }

  const guestWindowLink = (share, id) => `?share=${encodeURIComponent(share)}&win=${id}`;

  const guestPickerLink = (share) => `?share=${encodeURIComponent(share)}`;

  function tokenPath(cred) {
    if (cred && cred.share) {
      const cid = /^[0-9a-z]{6,24}$/.test(cred.cid || '') ? `&cid=${cred.cid}` : '';
      return `/token?share=${encodeURIComponent(cred.share)}${cid}&name=browser`;
    }
    return `/token?pw=${encodeURIComponent((cred && cred.pw) || '')}&name=browser`;
  }

  function clientId(cryptoObj) {
    const b = cryptoObj.getRandomValues(new Uint8Array(6));
    return [...b].map(x => x.toString(16).padStart(2, '0')).join('');
  }

  const mayInput = (guest, controlling) => !guest || !!controlling;

  function askButton(guest, controlling, asking) {
    if (!guest || controlling) return { show: false, text: '', disabled: true };
    return asking ? { show: true, text: 'Asking\u2026', disabled: true } : { show: true, text: 'Ask to Control', disabled: false };
  }

  function guestNotice(guest, controlling) {
    if (!guest) return 'Connected. Click the window to control it.';
    return controlling ? 'Connected. You may type and click in this window.' : 'Connected, view only. Choose Ask to Control to type and click.';
  }

  function linkRefusal(status, body) {
    if (status !== 403) return null;
    if (body && body.expired) return body.error || 'This link has expired or was turned off.';
    return null;
  }

  const sizeLabel = (w, h) => `${Math.round(w)}\u00d7${Math.round(h)}`;

  function randomUUID(cryptoObj) {
    const b = cryptoObj.getRandomValues(new Uint8Array(16));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    const h = [...b].map(x => x.toString(16).padStart(2, '0')).join('');
    return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
  }

  function ensureRandomUUID(cryptoObj) {
    if (cryptoObj && typeof cryptoObj.randomUUID !== 'function') cryptoObj.randomUUID = () => randomUUID(cryptoObj);
    return cryptoObj;
  }

  const CLIP_TOPIC = 'porthole-clip';
  const CLIP_MAX_BYTES = 1000000;
  const COMMAND = 8;

  function clipFits(text) {
    return typeof text === 'string' && text.length > 0 && new TextEncoder().encode(text).length <= CLIP_MAX_BYTES;
  }

  function pasteKeys(winId) {
    return [
      { t: 'key', win: winId, code: KEYS.MetaLeft, down: true, mods: COMMAND },
      { t: 'key', win: winId, code: KEYS.KeyV, down: true, mods: COMMAND },
      { t: 'key', win: winId, code: KEYS.KeyV, down: false, mods: COMMAND },
      { t: 'key', win: winId, code: KEYS.MetaLeft, down: false, mods: 0 },
    ];
  }

  const isCopyShortcut = (e, isMac) => (isMac ? e.metaKey : e.ctrlKey) && !isAltGr(e, isMac) && (e.code === 'KeyC' || e.code === 'KeyX');

  const sameLines = (text) => text.replace(/\r\n?/g, '\n');

  function createClipboard() {
    let onMac = null, here = null, copied = null;
    return {
      waiting: () => copied && copied.text,
      copying() { copied = { text: copied && copied.text, stale: here, away: false }; },
      macCopied(text, focused) { onMac = sameLines(text); copied = { text: onMac, stale: here, away: !focused }; },
      taken(text) { here = sameLines(text); copied = null; },
      left() {
        here = null;
        if (copied && copied.text === null) copied = null;
        if (copied) copied.away = true;
      },
      paste(text, guest) {
        const fits = clipFits(text);
        if (guest) return { text: fits, keys: fits, unsure: false };
        text = here = sameLines(text);
        if (copied && text === copied.text) copied = null;
        if (copied && (copied.stale === null || copied.stale === text)) {
          const unsure = copied.stale === null && copied.away;
          copied.stale = text;
          return { text: false, keys: true, unsure };
        }
        if (text === '' || text === onMac) return { text: false, keys: true, unsure: false };
        return { text: fits, keys: fits, unsure: false };
      },
      sent(text) { onMac = sameLines(text); copied = null; },
    };
  }

  function createSequence() {
    let last = null;
    const add = (job) => {
      const mine = last = (last || Promise.resolve()).then(job).catch(() => {}).then(() => { if (last === mine) last = null; });
    };
    return {
      now(job) { if (last) add(job); else job(); },
      wait: add,
    };
  }

  const AUDIO_TRACK = 'aud-mix';

  const isAudioTrack = (name) => name === AUDIO_TRACK;

  const soundLabel = (canPlay, muted) => !canPlay ? 'Click for sound' : muted ? 'Sound off' : 'Sound on';

  const RECONNECT_DELAYS = [1000, 2000, 4000, 8000, 15000, 30000, 30000, 30000];
  const FINAL_DISCONNECTS = new Set([1, 2, 4, 5, 10]);
  function reconnectDelay(reason, attempt) {
    if (FINAL_DISCONNECTS.has(reason) || !(attempt >= 1) || attempt > RECONNECT_DELAYS.length) return null;
    return RECONNECT_DELAYS[attempt - 1];
  }

  const STABLE_CONNECTION = 30000;
  function nextReconnectAttempt(previous, upForMs) {
    if (upForMs >= STABLE_CONNECTION) return 1;
    return (Number(previous) || 0) + 1;
  }

  function createHostWatch() {
    let sid = null;
    return {
      arrived(p) {
        if (!p || p.identity !== 'host' || p.sid === sid) return false;
        sid = p.sid;
        return true;
      },
      left(p) {
        if (p.identity !== 'host') return false;
        sid = null;
        return true;
      },
    };
  }

  async function hostReachable(fetchFn) {
    try {
      const r = await fetchFn('/hello', { cache: 'no-store' });
      return !!(r && r.ok);
    } catch (e) {
      return false;
    }
  }

  const THUMB_TOPIC = 'porthole-thumb';
  const ICON_TOPIC = 'porthole-icon';
  const LOCKED_LIST = "This Mac's screen is locked, and macOS hides all windows while it is locked. Unlock it to see them.";

  const LOCKED_CONTROL = "This Mac's screen is locked, so typing and clicks go to the lock screen. Unlock it to control windows.";
  const UNLOCK_MAX = 256;
  const UNLOCK_WORKING = 'Typing the password into the lock screen\u2026';
  const UNLOCK_NO_ANSWER = "The host didn't answer. It may run an older Porthole that can't unlock its screen yet.";
  const UNLOCK_ANSWER_MS = 25000;
  const UNLOCK_HINT = "Type the Mac's login password. Porthole types it into the lock screen and doesn't keep it.";

  const isLockNotice = (msg) => msg === LOCKED_LIST || msg === LOCKED_CONTROL;

  const mayUnlock = (guest) => !guest;

  function unlockTypeable(pw) {
    return typeof pw === 'string' && pw.length > 0 && pw.length <= UNLOCK_MAX && !/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(pw);
  }

  const unlockMessage = (pw) => unlockTypeable(pw) ? { t: 'unlock', s: pw } : null;

  function unlockOutcome(m) {
    const ok = !!(m && m.on);
    return { ok, text: (m && m.msg) || (ok ? 'This Mac is unlocked.' : 'The screen is still locked.') };
  }

  const fold = (s) => String(s).normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

  function filterWindows(list, query) {
    const tokens = String(query || '').split(/\s+/).filter(Boolean).map(fold);
    if (!tokens.length) return list.slice();
    return list.filter(w => { const hay = fold(`${w.app} ${w.title}`); return tokens.every(t => hay.includes(t)); });
  }

  function pickerNotice(loaded, total, shown, query, error) {
    if (total === 0 && error) return error === LOCKED_LIST
      ? { kind: 'locked', title: 'Screen Is Locked', message: LOCKED_LIST }
      : { kind: 'error', title: "Can't Show Windows", message: error };
    if (!loaded) return { kind: 'loading', title: 'Connecting…', message: 'Asking the host for its windows.' };
    if (total === 0) return { kind: 'empty', title: 'No Windows to Share', message: 'Open a window on the host, then refresh.' };
    if (shown === 0) return { kind: 'nomatch', title: 'No Matches', message: `No window matches \u201C${String(query).trim()}\u201D.` };
    return null;
  }

  function countLabel(total, shown) {
    const all = `${total} window${total === 1 ? '' : 's'}`;
    return shown === total ? all : `${shown} of ${all}`;
  }

  function statusLine(link, loaded, total, shown) {
    if (link) return link;
    if (loaded) return { text: countLabel(total, shown), state: 'ok' };
    return null;
  }

  function staleIds(ids, list) {
    const listed = new Set(list.map(w => w.id));
    return [...ids].filter(id => !listed.has(id));
  }

  const portalTitle = (w) => w.title ? `${w.app} \u2014 ${w.title}` : w.app;

  function streamWindow(attributes) {
    const s = attributes && attributes.win;
    if (typeof s !== 'string' || !/^\d+$/.test(s)) return null;
    const n = Number(s);
    return n <= 0xFFFFFFFF && String(n) === s ? n : null;
  }

  const SCREEN_FIRST_ID = 0xFFFFFF00, SCREEN_COUNT = 16;
  const isScreenId = (id) => Number.isInteger(id) && id >= SCREEN_FIRST_ID && id < SCREEN_FIRST_ID + SCREEN_COUNT;
  const isScreen = (w) => !!w && (w.screen === true || isScreenId(w.id));

  function iconRequests(list, limit = 24) {
    const seen = new Set(), out = [];
    for (const w of list) {
      if (out.length >= limit) break;
      if (isScreen(w)) continue;
      if (seen.has(w.app)) continue;
      seen.add(w.app); out.push(w.id);
    }
    return out;
  }

  function ipv4(s) {
    const parts = s.split('.');
    if (parts.length !== 4 || !parts.every(p => /^\d{1,3}$/.test(p) && Number(p) <= 255)) return null;
    return parts.map(Number);
  }

  function ipv4Scope(b) {
    if (b[0] === 127) return 'loopback';
    if (b[0] === 100 && b[1] >= 64 && b[1] <= 127) return 'tailscale';
    if (b[0] === 10 || (b[0] === 172 && b[1] >= 16 && b[1] <= 31) || (b[0] === 192 && b[1] === 168) || (b[0] === 169 && b[1] === 254)) return 'local';
    return 'other';
  }

  function bareHost(host) {
    let h = String(host || '').trim().toLowerCase();
    if (h.startsWith('[') && h.endsWith(']')) h = h.slice(1, -1);
    const pct = h.indexOf('%');
    if (pct >= 0) h = h.slice(0, pct);
    if (h.endsWith('.')) h = h.slice(0, -1);
    return h;
  }

  function addressScope(host) {
    const h = bareHost(host);
    const v4 = ipv4(h);
    if (v4) return ipv4Scope(v4);
    if (h.includes(':')) {
      if (h === '::1') return 'loopback';
      const mapped = h.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/);
      if (mapped && ipv4(mapped[1])) return ipv4Scope(ipv4(mapped[1]));
      if (/^fd7a:115c:a1e0(:|$)/.test(h)) return 'tailscale';
      if (/^fe[89ab][0-9a-f]:/.test(h) || /^f[cd][0-9a-f]{2}:/.test(h)) return 'local';
      return 'other';
    }
    if (h === 'localhost') return 'loopback';
    if (h.endsWith('.local')) return 'local';
    if (h.endsWith('.ts.net')) return 'tailscale';
    return 'other';
  }

  const ROUTE_LABELS = { thisMac: 'This Mac', sameNetwork: 'Same network', tailscale: 'Tailscale', relayed: 'Relayed', internet: 'Internet' };

  function ipv6Groups(host) {
    const h = bareHost(host);
    if (!h.includes(':') || /[^0-9a-f:]/.test(h)) return null;
    const halves = h.split('::');
    if (halves.length > 2) return null;
    const head = halves[0] ? halves[0].split(':') : [];
    const tail = halves.length === 2 && halves[1] ? halves[1].split(':') : [];
    const fill = 8 - head.length - tail.length;
    if (halves.length === 1 ? fill !== 0 : fill < 1) return null;
    const groups = [...head, ...Array(halves.length === 2 ? fill : 0).fill('0'), ...tail];
    if (groups.length !== 8 || !groups.every(g => /^[0-9a-f]{1,4}$/.test(g))) return null;
    return groups.map(g => parseInt(g, 16));
  }

  function sameIPv6Subnet(a, b) {
    const x = ipv6Groups(a), y = ipv6Groups(b);
    if (!x || !y || x.slice(0, 5).every(g => g === 0)) return false;
    return x.slice(0, 4).every((g, i) => g === y[i]);
  }

  function routeKind(remoteAddress, remoteType, localType, localAddress) {
    if (remoteType === 'relay' || localType === 'relay') return 'relayed';
    const kind = { loopback: 'thisMac', local: 'sameNetwork', tailscale: 'tailscale', other: 'internet' }[addressScope(remoteAddress)];
    if (kind === 'internet' && remoteType === 'host' && localType === 'host' && sameIPv6Subnet(remoteAddress, localAddress)) return 'sameNetwork';
    return kind;
  }

  function selectedRoute(report) {
    const all = report ? [...(typeof report.values === 'function' ? report.values() : report)] : [];
    const byId = new Map(all.map(s => [s.id, s]));
    const transport = all.find(s => s.type === 'transport' && s.selectedCandidatePairId);
    let pair = transport && byId.get(transport.selectedCandidatePairId);
    if (!pair) pair = all.find(s => s.type === 'candidate-pair' && (s.selected || (s.nominated && s.state === 'succeeded')));
    if (!pair) return null;
    const remote = byId.get(pair.remoteCandidateId), local = byId.get(pair.localCandidateId);
    const address = remote && (remote.address || remote.ip);
    if (!address) return null;
    const kind = routeKind(address, remote.candidateType, local && local.candidateType, local && (local.address || local.ip));
    const host = bareHost(address);
    return { kind, address: host, label: ROUTE_LABELS[kind], text: `${ROUTE_LABELS[kind]} (${host})` };
  }

  return { addressScope, routeKind, sameIPv6Subnet, selectedRoute, ROUTE_LABELS, THUMB_TOPIC, ICON_TOPIC, LOCKED_LIST, filterWindows, pickerNotice, countLabel, statusLine, staleIds, portalTitle, streamWindow, iconRequests, isScreen, isScreenId, randomUUID, ensureRandomUUID, AUDIO_TRACK, isAudioTrack, soundLabel, CLIP_TOPIC, CLIP_MAX_BYTES, clipFits, pasteKeys, isCopyShortcut, createClipboard, createSequence, KEYS, MODIFIER_CODES, MOVE_INTERVAL, PIXELS_PER_LINE, RETRY, mods, pictureIn, norm, placeDialog, createPictures, btnOf, dragButton, countClick, shouldSendMove, scrollDelta, createPointer, keyMessages, releaseKeys, retry, pickerStatus, windowLink, PASSWORD_CHANNEL, cameFromPage, answerPassword, askPassword, passwordInAddress, guestWindowLink, guestPickerLink, tokenPath, clientId, mayInput, askButton, guestNotice, linkRefusal, sizeLabel, reconnectDelay, RECONNECT_DELAYS, nextReconnectAttempt, STABLE_CONNECTION, createHostWatch, hostReachable, LOCKED_CONTROL, UNLOCK_MAX, UNLOCK_WORKING, UNLOCK_HINT, UNLOCK_NO_ANSWER, UNLOCK_ANSWER_MS, isLockNotice, mayUnlock, unlockTypeable, unlockMessage, unlockOutcome };
});
