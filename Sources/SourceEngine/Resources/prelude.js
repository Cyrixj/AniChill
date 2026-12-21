// Host environment for AniChill modules. Runs before the module's own script.
// Native entry points (__native*) are captured here and then removed.
(function (global) {
  'use strict';
  const send = global.__nativeFetch, startTimer = global.__nativeTimer, stopTimer = global.__nativeClearTimer;
  const log = global.__nativeLog, settle = global.__nativeSettle, random = global.__nativeRandom;
  const baseURL = global.__nativeBaseURL;
  for (const name of ['Fetch', 'Timer', 'ClearTimer', 'Log', 'Settle', 'Random', 'BaseURL']) delete global['__native' + name];

  const define = (name, value) => Object.defineProperty(global, name, { value, writable: true, configurable: true, enumerable: false });
  define('self', global);
  define('global', global);

  // --- console -------------------------------------------------------------
  const show = v => {
    if (typeof v === 'string') return v;
    if (v instanceof Error) return v.name + ': ' + v.message;
    try { return JSON.stringify(v); } catch (_) { return String(v); }
  };
  const writer = level => (...args) => log(level, args.map(show).join(' ').slice(0, 2000));
  define('console', { log: writer('log'), info: writer('info'), warn: writer('warn'), error: writer('error'), debug: writer('debug') });

  // --- timers --------------------------------------------------------------
  const timers = new Map();
  let timerId = 0;
  const schedule = (fn, delay, repeat, args) => {
    const id = ++timerId;
    timers.set(id, { fn, repeat, args });
    startTimer(id, Math.max(0, Number(delay) || 0), repeat);
    return id;
  };
  define('__fireTimer', id => {
    const timer = timers.get(id);
    if (!timer) return;
    if (!timer.repeat) timers.delete(id);
    if (typeof timer.fn === 'function') timer.fn(...timer.args);
  });
  const clear = id => { if (timers.delete(id)) stopTimer(id); };
  define('setTimeout', (fn, delay, ...args) => schedule(fn, delay, false, args));
  define('setInterval', (fn, delay, ...args) => schedule(fn, Math.max(10, Number(delay) || 0), true, args));
  define('clearTimeout', clear);
  define('clearInterval', clear);
  if (typeof global.queueMicrotask !== 'function') define('queueMicrotask', fn => { Promise.resolve().then(fn); });
  const started = Date.now();
  define('performance', { now: () => Date.now() - started, timeOrigin: started });

  // --- text and base64 -----------------------------------------------------
  const utf8Encode = text => {
    const out = [];
    for (const ch of String(text)) {
      let c = ch.codePointAt(0);
      if (c >= 0xd800 && c <= 0xdfff) c = 0xfffd;
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xc0 | c >> 6, 0x80 | c & 63);
      else if (c < 0x10000) out.push(0xe0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63);
      else out.push(0xf0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63);
    }
    return new Uint8Array(out);
  };
  const utf8Decode = bytes => {
    let out = '', i = 0;
    while (i < bytes.length) {
      const a = bytes[i++];
      let need = a < 0x80 ? 0 : a >= 0xc2 && a < 0xe0 ? 1 : a >= 0xe0 && a < 0xf0 ? 2 : a >= 0xf0 && a < 0xf5 ? 3 : -1;
      if (need < 0) { out += '\ufffd'; continue; }
      let c = need === 0 ? a : a & (0x3f >> need), ok = true;
      for (let k = 0; k < need; k++) {
        if (i >= bytes.length || (bytes[i] & 0xc0) !== 0x80) { ok = false; break; }
        c = c << 6 | bytes[i++] & 63;
      }
      out += ok ? String.fromCodePoint(c) : '\ufffd';
    }
    return out;
  };
  class TextEncoder { get encoding() { return 'utf-8'; } encode(text = '') { return utf8Encode(text); } }
  class TextDecoder {
    get encoding() { return 'utf-8'; }
    decode(input) {
      if (input == null) return '';
      const bytes = input instanceof Uint8Array ? input
        : ArrayBuffer.isView(input) ? new Uint8Array(input.buffer, input.byteOffset, input.byteLength) : new Uint8Array(input);
      const text = utf8Decode(bytes);
      return text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
    }
  }
  define('TextEncoder', TextEncoder);
  define('TextDecoder', TextDecoder);

  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  define('btoa', input => {
    const text = String(input);
    let out = '';
    for (let i = 0; i < text.length; i += 3) {
      const a = text.charCodeAt(i), b = text.charCodeAt(i + 1), c = text.charCodeAt(i + 2);
      if (a > 255 || b > 255 || c > 255) throw new Error('btoa: character out of range');
      const n = a << 16 | (b || 0) << 8 | (c || 0);
      out += alphabet[n >> 18] + alphabet[n >> 12 & 63] + (i + 1 < text.length ? alphabet[n >> 6 & 63] : '=') + (i + 2 < text.length ? alphabet[n & 63] : '=');
    }
    return out;
  });
  define('atob', input => {
    const text = String(input).replace(/[\t\n\f\r ]/g, '').replace(/={1,2}$/, '');
    if (text.length % 4 === 1 || /[^A-Za-z0-9+/]/.test(text)) throw new Error('atob: invalid base64');
    let out = '', bits = 0, value = 0;
    for (const ch of text) {
      value = value << 6 | alphabet.indexOf(ch);
      bits += 6;
      if (bits >= 8) { bits -= 8; out += String.fromCharCode(value >> bits & 255); }
      value &= (1 << bits) - 1;
    }
    return out;
  });

  // --- URL -----------------------------------------------------------------
  const encodeForm = v => encodeURIComponent(v).replace(/%20/g, '+').replace(/[!'()~]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase());
  const decodeForm = v => { const t = v.replace(/\+/g, ' '); try { return decodeURIComponent(t); } catch (_) { return t; } };
  class URLSearchParams {
    constructor(init = '') {
      this._list = [];
      this._changed = null;
      if (typeof init === 'string') {
        for (const pair of init.replace(/^\?/, '').split('&')) {
          if (!pair) continue;
          const at = pair.indexOf('=');
          this._list.push(at < 0 ? [decodeForm(pair), ''] : [decodeForm(pair.slice(0, at)), decodeForm(pair.slice(at + 1))]);
        }
      } else if (init && typeof init[Symbol.iterator] === 'function') {
        for (const [k, v] of init) this._list.push([String(k), String(v)]);
      } else if (init) {
        for (const k of Object.keys(init)) this._list.push([k, String(init[k])]);
      }
      Object.defineProperty(this, '_list', { enumerable: false });
      Object.defineProperty(this, '_changed', { enumerable: false });
    }
    _touch() { if (this._changed) this._changed(); }
    append(k, v) { this._list.push([String(k), String(v)]); this._touch(); }
    delete(k) { const kept = this._list.filter(p => p[0] !== k); this._list.splice(0, this._list.length, ...kept); this._touch(); }
    get(k) { const hit = this._list.find(p => p[0] === k); return hit ? hit[1] : null; }
    getAll(k) { return this._list.filter(p => p[0] === k).map(p => p[1]); }
    has(k) { return this._list.some(p => p[0] === k); }
    set(k, v) {
      const at = this._list.findIndex(p => p[0] === k);
      if (at < 0) this._list.push([String(k), String(v)]);
      else {
        this._list[at] = [String(k), String(v)];
        for (let i = this._list.length - 1; i > at; i--) if (this._list[i][0] === k) this._list.splice(i, 1);
      }
      this._touch();
    }
    sort() { this._list.sort((a, b) => a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0); this._touch(); }
    forEach(fn, self) { for (const [k, v] of this._list) fn.call(self, v, k, this); }
    keys() { return this._list.map(p => p[0])[Symbol.iterator](); }
    values() { return this._list.map(p => p[1])[Symbol.iterator](); }
    entries() { return this._list.map(p => [p[0], p[1]])[Symbol.iterator](); }
    [Symbol.iterator]() { return this.entries(); }
    get size() { return this._list.length; }
    toString() { return this._list.map(p => encodeForm(p[0]) + '=' + encodeForm(p[1])).join('&'); }
  }
  const ports = { 'http:': '80', 'https:': '443', 'ws:': '80', 'wss:': '443' };
  const absolute = /^([A-Za-z][A-Za-z0-9+.-]*:)(?:\/\/(?:([^\/?#@]*)@)?(\[[^\]]*\]|[^\/?#:]*)(?::(\d*))?)?([^?#]*)(\?[^#]*)?(#.*)?$/;
  const escapePath = p => p.replace(/[^\x21-\x7e]|["<>`{}]/gu, c => encodeURIComponent(c)).replace(/ /g, '%20');
  const squash = path => {
    const out = [], parts = path.split('/');
    parts.forEach((part, i) => {
      const last = i === parts.length - 1;
      if (part === '..') { if (out.length > 1) out.pop(); if (last) out.push(''); }
      else if (part === '.') { if (last) out.push(''); }
      else out.push(part);
    });
    return out.join('/') || '/';
  };
  class URL {
    constructor(input, base) {
      let text = String(input instanceof URL ? input.href : input).trim();
      let hit = absolute.exec(text);
      if (!hit || (hit[3] === undefined && /^https?:$/i.test(hit[1]))) {
        if (base === undefined) throw new TypeError('Invalid URL: ' + text);
        const b = new URL(base);
        const origin = b.protocol + '//' + (b.username ? b.username + (b.password ? ':' + b.password : '') + '@' : '') + b.host;
        if (text.startsWith('//')) text = b.protocol + text;
        else if (text.startsWith('/')) text = origin + text;
        else if (text.startsWith('?')) text = origin + b.pathname + text;
        else if (text.startsWith('#')) text = origin + b.pathname + b.search + text;
        else if (text === '') text = origin + b.pathname + b.search;
        else text = origin + b.pathname.replace(/[^/]*$/, '') + text;
        hit = absolute.exec(text);
        if (!hit) throw new TypeError('Invalid URL: ' + input);
      }
      this.protocol = hit[1].toLowerCase();
      const [user = '', pass = ''] = (hit[2] || '').split(':');
      this.username = user; this.password = pass;
      this.hostname = (hit[3] || '').toLowerCase();
      if (ports[this.protocol] && !this.hostname) throw new TypeError('Invalid URL: ' + input);
      this.port = hit[4] && hit[4] !== ports[this.protocol] ? hit[4] : '';
      this._special = this.protocol in ports;
      this.pathname = this._special ? squash(escapePath(hit[5] || '/')) : hit[5] || '';
      this._search = hit[6] && hit[6].length > 1 ? escapePath(hit[6]) : '';
      this.hash = hit[7] && hit[7].length > 1 ? hit[7] : '';
      this._params = null;
    }
    get host() { return this.hostname + (this.port ? ':' + this.port : ''); }
    get origin() { return this._special ? this.protocol + '//' + this.host : 'null'; }
    get search() { return this._search; }
    set search(v) { const t = String(v); this._search = !t || t === '?' ? '' : (t[0] === '?' ? t : '?' + t); this._params = null; }
    get searchParams() {
      if (!this._params) {
        const params = new URLSearchParams(this._search);
        params._changed = () => { const t = params.toString(); this._search = t ? '?' + t : ''; };
        this._params = params;
      }
      return this._params;
    }
    get href() {
      const auth = this.username ? this.username + (this.password ? ':' + this.password : '') + '@' : '';
      return this.protocol + (this._special || this.hostname ? '//' + auth + this.host : '') + this.pathname + this._search + this.hash;
    }
    toString() { return this.href; }
    toJSON() { return this.href; }
    static canParse(input, base) { try { new URL(input, base); return true; } catch (_) { return false; } }
  }
  define('URLSearchParams', URLSearchParams);
  define('URL', URL);

  // --- abort ---------------------------------------------------------------
  class AbortSignal {
    constructor() { this.aborted = false; this.reason = undefined; this._listeners = []; this.onabort = null; }
    addEventListener(type, fn) { if (type === 'abort') this._listeners.push(fn); }
    removeEventListener(type, fn) { this._listeners = this._listeners.filter(f => f !== fn); }
    throwIfAborted() { if (this.aborted) throw this.reason; }
    static timeout(ms) { const c = new AbortController(); setTimeout(() => c.abort(new Error('TimeoutError')), ms); return c.signal; }
  }
  class AbortController {
    constructor() { this.signal = new AbortSignal(); }
    abort(reason) {
      const s = this.signal;
      if (s.aborted) return;
      s.aborted = true;
      s.reason = reason || Object.assign(new Error('The operation was aborted'), { name: 'AbortError' });
      const event = { type: 'abort', target: s };
      if (typeof s.onabort === 'function') s.onabort(event);
      s._listeners.slice().forEach(fn => fn(event));
    }
  }
  define('AbortSignal', AbortSignal);
  define('AbortController', AbortController);

  // --- fetch ---------------------------------------------------------------
  class Headers {
    constructor(init) {
      this._map = {};
      Object.defineProperty(this, '_map', { enumerable: false });
      if (init instanceof Headers) init.forEach((v, k) => this.append(k, v));
      else if (Array.isArray(init)) init.forEach(([k, v]) => this.append(k, v));
      else if (init) for (const k of Object.keys(init)) if (init[k] != null) this.append(k, init[k]);
    }
    append(k, v) { k = String(k).toLowerCase(); this._map[k] = this._map[k] === undefined ? String(v) : this._map[k] + ', ' + v; }
    set(k, v) { this._map[String(k).toLowerCase()] = String(v); }
    get(k) { const v = this._map[String(k).toLowerCase()]; return v === undefined ? null : v; }
    has(k) { return String(k).toLowerCase() in this._map; }
    delete(k) { delete this._map[String(k).toLowerCase()]; }
    forEach(fn, self) { for (const k of Object.keys(this._map)) fn.call(self, this._map[k], k, this); }
    keys() { return Object.keys(this._map)[Symbol.iterator](); }
    values() { return Object.values(this._map)[Symbol.iterator](); }
    entries() { return Object.entries(this._map)[Symbol.iterator](); }
    [Symbol.iterator]() { return this.entries(); }
  }
  define('Headers', Headers);

  const plain = headers => {
    const out = {};
    new Headers(headers).forEach((v, k) => { out[k] = v; });
    return out;
  };
  const waiting = new Map();
  let fetchId = 0;
  define('__finishFetch', (id, json) => {
    const done = waiting.get(id);
    waiting.delete(id);
    if (done) done(JSON.parse(json));
  });
  const resolveURL = url => new URL(String(url && url.href || url && url.url || url), baseURL || undefined).href;
  const request = (url, headers, method, body, options) => new Promise(resolve => {
    const sent = plain(headers);
    let payload = null;
    if (body != null && method !== 'GET' && method !== 'HEAD') {
      if (typeof body === 'string') payload = body;
      else if (body instanceof URLSearchParams) {
        payload = body.toString();
        if (!sent['content-type']) sent['content-type'] = 'application/x-www-form-urlencoded;charset=UTF-8';
      } else {
        payload = JSON.stringify(body);
        if (!sent['content-type']) sent['content-type'] = 'application/json';
      }
    }
    const id = ++fetchId;
    waiting.set(id, resolve);
    send(id, JSON.stringify({
      url, headers: sent, method, body: payload,
      followRedirects: options.followRedirects !== false,
      timeoutMs: Number(options.timeoutMs) || 0,
      maxBytes: Number(options.maxBytesHint) || 0
    }));
  });
  const parseJSON = text => JSON.parse(text.charCodeAt(0) === 0xfeff ? text.slice(1) : text);

  // Documented module request. Never rejects for transport failures: status is 0.
  define('fetchv2', async (url, headers, method, body, options) => {
    const verb = String(method || 'GET').toUpperCase();
    let raw;
    try { raw = await request(resolveURL(url), headers || {}, verb, body, options || {}); }
    catch (error) { raw = { status: 0, headers: {}, body: '', error: String(error && error.message || error) }; }
    const text = raw.body || '';
    return {
      status: raw.status, statusCode: raw.status, ok: raw.status >= 200 && raw.status < 300,
      headers: raw.headers || {}, body: text, error: raw.error || null,
      url: raw.finalUrl || String(url), finalUrl: raw.finalUrl || String(url), finalUrlKnown: !!raw.finalUrl,
      bodyDropped: !!raw.dropped, dropReason: raw.dropped ? 'too_large' : null,
      bodyBytes: raw.bytes || 0, contentType: (raw.headers || {})['content-type'] || '',
      text: async () => text, json: async () => parseJSON(text)
    };
  });

  define('fetch', async (input, init = {}) => {
    const signal = init.signal;
    if (signal) signal.throwIfAborted();
    const work = request(resolveURL(input), init.headers || input && input.headers || {},
      String(init.method || input && input.method || 'GET').toUpperCase(), init.body, { followRedirects: init.redirect !== 'manual' });
    const raw = await (signal ? Promise.race([work, new Promise((_, no) => signal.addEventListener('abort', () => no(signal.reason)))]) : work);
    if (!raw.status) throw new TypeError(raw.error || 'Network request failed');
    if (raw.dropped) throw new TypeError('Response is larger than this module may receive');
    const make = () => ({
      status: raw.status, ok: raw.status >= 200 && raw.status < 300, statusText: '', headers: new Headers(raw.headers),
      url: raw.finalUrl, redirected: raw.finalUrl !== String(input), type: 'basic', bodyUsed: false,
      text: async () => raw.body, json: async () => parseJSON(raw.body), clone: make
    });
    return make();
  });

  define('crypto', {
    getRandomValues(array) {
      const bytes = random(array.byteLength);
      new Uint8Array(array.buffer, array.byteOffset, array.byteLength).set(bytes);
      return array;
    },
    randomUUID() {
      const b = random(16);
      b[6] = b[6] & 15 | 64; b[8] = b[8] & 63 | 128;
      const h = Array.from(b, x => x.toString(16).padStart(2, '0')).join('');
      return [h.slice(0, 8), h.slice(8, 12), h.slice(12, 16), h.slice(16, 20), h.slice(20)].join('-');
    }
  });
  if (typeof global.structuredClone !== 'function') define('structuredClone', v => v === undefined ? undefined : JSON.parse(JSON.stringify(v)));

  // --- CommonJS shape and handler calls ------------------------------------
  const module = { exports: {} };
  define('module', module);
  define('exports', module.exports);
  const lexical = (0, eval);
  const find = name => {
    if (typeof global[name] === 'function') return global[name];
    const out = module.exports;
    if (out && typeof out[name] === 'function') return out[name].bind(out);
    if (out && out.default && typeof out.default[name] === 'function') return out.default[name].bind(out.default);
    try { const v = lexical('typeof ' + name + " === 'function' ? " + name + ' : undefined'); return v; } catch (_) { return undefined; }
  };
  define('__has', name => typeof find(name) === 'function');
  define('__invoke', (id, name, argsJSON) => {
    const fail = e => settle(id, false, String(e && e.message || e || 'The source stopped with an error').slice(0, 600));
    try {
      const fn = find(name);
      if (!fn) { fail('missing handler ' + name); return; }
      Promise.resolve(fn.apply(global, JSON.parse(argsJSON))).then(value => {
        const json = JSON.stringify(value === undefined ? null : value);
        settle(id, true, json === undefined ? 'null' : json);
      }).catch(fail);
    } catch (e) { fail(e); }
  });
})(globalThis);
