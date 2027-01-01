// What Yorin's extensions (github.com/harold0011/ext-index, Apache-2.0) are written against: the manga host
// (__host, API level 2, its sdk/src/host.ts) and the media host (__mediaHost, mediaApi 1, its docs/MEDIA-HOST.md),
// over nuvio.js's fetch and the app's own pages (Jsoup, Ksoup on iPhone) and crypto. Run before an extension, then
// __myo_call, whose calls and answers are mangayomi.js's, so that the app reads both the same way.
// __YORIN__ is {kind: "manga" | "media", index: the source's place in its extension, id: a media source's id}.
(function (G) {
  var Y = G.__YORIN__ || {};
  var INDEX = Number(Y.index) || 0;
  var kept = G.__MYO_STORE__ || {};
  var nuvioFetch = G.fetch;
  function has(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
  function send(channel, payload) { return G.sendMessage(channel, JSON.stringify(payload === undefined ? {} : payload)); }
  function keep(key, text) {
    if (text === null) delete kept[key]; else kept[key] = text;
    try { send('sky_pref', { key: String(key), value: text }); } catch (e) {}
  }
  function log(level, message) { try { G.sendMessage('nuvio_log', '[' + level + '] ' + String(message)); } catch (e) {} }

  // ---------------------------------------------------------------- bytes, Base64, UTF-8, hex
  var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  function utf8(text) {
    var s = String(text), out = [];
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i);
      if (c >= 0xd800 && c < 0xdc00 && i + 1 < s.length) { var d = s.charCodeAt(i + 1); if (d >= 0xdc00 && d < 0xe000) { c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00); i++; } }
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xc0 | c >> 6, 0x80 | c & 63);
      else if (c < 0x10000) out.push(0xe0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63);
      else out.push(0xf0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63);
    }
    return out;
  }
  // null where the bytes aren't UTF-8.
  function fromUtf8(b) {
    var s = '';
    for (var i = 0; i < b.length;) {
      var c = b[i++], n = c < 0x80 ? 0 : c >= 0xf0 && c < 0xf8 ? 3 : c >= 0xe0 ? 2 : c >= 0xc0 ? 1 : -1;
      if (n < 0 || i + n > b.length) return null;
      var v = n === 0 ? c : c & (0x3f >> n);
      for (var j = 0; j < n; j++) { var x = b[i++]; if ((x & 0xc0) !== 0x80) return null; v = v << 6 | x & 63; }
      if (v >= 0x10000) { v -= 0x10000; s += String.fromCharCode(0xd800 + (v >> 10), 0xdc00 + (v & 1023)); } else s += String.fromCharCode(v);
    }
    return s;
  }
  function toB64(b) {
    var s = '';
    for (var i = 0; i < b.length; i += 3) {
      var n = b[i] << 16 | (i + 1 < b.length ? b[i + 1] << 8 : 0) | (i + 2 < b.length ? b[i + 2] : 0);
      s += B64[n >> 18 & 63] + B64[n >> 12 & 63] + (i + 1 < b.length ? B64[n >> 6 & 63] : '=') + (i + 2 < b.length ? B64[n & 63] : '=');
    }
    return s;
  }
  function fromB64(text) {
    var s = String(text).replace(/-/g, '+').replace(/_/g, '/').replace(/[^A-Za-z0-9+/]/g, ''), out = [], bits = 0, n = 0;
    for (var i = 0; i < s.length; i++) { n = n << 6 | B64.indexOf(s[i]); bits += 6; if (bits >= 8) { bits -= 8; out.push(n >> bits & 255); } }
    return out;
  }
  function toHex(b) { var s = ''; for (var i = 0; i < b.length; i++) s += (b[i] < 16 ? '0' : '') + b[i].toString(16); return s; }
  function fromHex(h) { var out = []; for (var i = 0; i + 1 < h.length; i += 2) out.push(parseInt(h.substr(i, 2), 16)); return out; }
  function crypto(o) {
    var r = G.sendMessage('nuvio_crypto', JSON.stringify(o));
    if (typeof r === 'string' && r.indexOf('__NUVIO_ERR__') === 0) throw new Error(r.slice(13));
    return String(r);
  }

  // ---------------------------------------------------------------- pages, as Jsoup's elements (HostElement)
  // Each element is a node of a page the app keeps while the call runs; "" is the page itself.
  function El(doc, node) { this._d = doc; this._n = node; }
  function ask(el, fn, arg) {
    var r = G.sendMessage('nuvio_dom_y', JSON.stringify({ doc: el._d, node: el._n, fn: fn, arg: arg == null ? '' : String(arg) }));
    r = r == null ? '' : String(r);
    if (r.charAt(0) === '!') throw new Error(r.slice(1));
    return r;
  }
  function one(el, id) { return id ? new El(el._d, id) : null; }
  function many(el, text) { return JSON.parse(text || '[]').map(function (id) { return new El(el._d, id); }); }
  El.prototype = {
    select: function (css) { return many(this, ask(this, 'select', css)); },
    selectFirst: function (css) { return one(this, ask(this, 'selectFirst', css)); },
    text: function () { return ask(this, 'text'); },
    ownText: function () { return ask(this, 'ownText'); },
    wholeText: function () { return ask(this, 'wholeText'); },
    html: function () { return ask(this, 'html'); },
    outerHtml: function () { return ask(this, 'outerHtml'); },
    attr: function (name) { return ask(this, 'attr', name); },
    hasAttr: function (name) { return ask(this, 'hasAttr', name) === '1'; },
    absUrl: function (name) { return ask(this, 'absUrl', name); },
    tagName: function () { return ask(this, 'tagName'); },
    id: function () { return ask(this, 'id'); },
    hasClass: function (name) { return ask(this, 'hasClass', name) === '1'; },
    data: function () { return ask(this, 'data'); },
    val: function () { return ask(this, 'val'); },
    parent: function () { return one(this, ask(this, 'parent')); },
    children: function () { return many(this, ask(this, 'children')); },
    nextElementSibling: function () { return one(this, ask(this, 'next')); },
    previousElementSibling: function () { return one(this, ask(this, 'prev')); },
    location: function () { return ask(this, 'location'); },
  };
  function parseHtml(html, base) {
    var doc = G.sendMessage('nuvio_dom_load', JSON.stringify({ html: html == null ? '' : String(html), base: base == null ? '' : String(base) }));
    return new El(String(doc), '');
  }

  // ---------------------------------------------------------------- requests
  function headersOf(res) { var out = {}; res.headers.forEach(function (v, k) { out[String(k).toLowerCase()] = v; }); return out; }
  function hostOf(url) { var m = /^[a-z]+:\/\/([^/?#]+)/i.exec(String(url)); return m ? m[1] : String(url); }
  function headerKey(h, name) { var l = name.toLowerCase(); for (var k in h) if (k.toLowerCase() === l) return k; return null; }
  function bodyAs(res, type) {
    if (type !== 'base64') return res._body;
    return res._base64 || toB64(utf8(res._body));
  }
  function request(url, init) {
    var r = nuvioFetch(String(url), init);
    return r && typeof r.then === 'function' ? r : Promise.resolve(r);
  }
  // A rule of its client's (rateLimit): at most permits in periodMs, intervalMs apart; for this call only.
  var limits = null, times = {};
  function limited(rule) {
    if (rule == null) return Promise.resolve();
    if (limits === null) { try { limits = JSON.parse(ext().describe(INDEX)).client.rateLimits || []; } catch (e) { limits = []; } }
    var l = limits[rule]; if (!l) return Promise.resolve();
    var t = times[rule] || (times[rule] = []), now = Date.now();
    while (t.length && now - t[0] >= l.periodMs) t.shift();
    var wait = 0;
    if (t.length >= l.permits) wait = t[0] + l.periodMs - now;
    if (t.length && l.intervalMs) wait = Math.max(wait, t[t.length - 1] + l.intervalMs - now);
    t.push(now + Math.max(0, wait));
    return wait > 0 ? new Promise(function (go) { G.setTimeout(go, wait); }) : Promise.resolve();
  }
  var ACCEPT = { document: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8', image: 'image/avif,image/webp,image/png,image/*;q=0.8,*/*;q=0.5', xhr: '*/*' };
  function http(payloadJSON, callback) {
    var done = false;
    function answer(error, json) { if (done) return; done = true; try { callback(error, json); } catch (e) { log('error', e); } }
    var p;
    try { p = JSON.parse(payloadJSON); } catch (e) { Promise.resolve().then(function () { answer('Invalid HTTP request', null); }); return; }
    var h = {};
    Object.keys(p.headers || {}).forEach(function (k) { if (p.headers[k] != null) h[k] = String(p.headers[k]); });
    if (p.fetch && ACCEPT[p.fetch] && headerKey(h, 'accept') === null) h.Accept = ACCEPT[p.fetch];
    if (p.initiator && headerKey(h, 'referer') === null) h.Referer = String(p.initiator);
    if (p.cookies && p.cookies.length) {
      var k = headerKey(h, 'cookie');
      var own = p.cookies.map(function (c) { return c[0] + '=' + c[1]; }).join('; ');
      if (k === null) h.Cookie = own; else h[k] = h[k] + '; ' + own;
    }
    var init = { method: String(p.method || 'GET').toUpperCase(), headers: h };
    if (p.bodyBase64 != null) init.body = new Uint8Array(fromB64(p.bodyBase64));
    else if (p.body != null) init.body = String(p.body);
    limited(p.rateLimit).then(function () { return request(p.url, init); }).then(function (res) {
      if (res._networkError) { answer(String(res._networkError) + ' (' + init.method + ' ' + p.url + ')', null); return; }
      if (p.ensureSuccess !== false && (res.status < 200 || res.status > 299)) { answer('HTTP ' + res.status + ' from ' + hostOf(res.url || p.url), null); return; }
      answer(null, JSON.stringify({ status: res.status, url: res.url || p.url, headers: headersOf(res), body: bodyAs(res, p.responseType) }));
    }, function (e) { answer(String((e && e.message) || e), null); });
  }

  // ---------------------------------------------------------------- the manga host
  function digest(alg, text) { return crypto({ op: 'digest', alg: alg, data: toHex(utf8(text)) }); }
  // The runner's own __host can't be written over, only defined anew (sendMessage kept its own already).
  Object.defineProperty(G, '__host', { configurable: true, enumerable: true, writable: true, value: {
    apiLevel: 2,
    http: http,
    parseHtml: parseHtml,
    // Kept with the extension, as a Mangayomi extension's preferences are: "y<source>:<key>" → JSON.
    prefGet: function (source, key) { var k = 'y' + source + ':' + key; return has(kept, k) ? kept[k] : null; },
    prefSet: function (source, key, valueJSON) { keep('y' + source + ':' + key, valueJSON == null || valueJSON === 'null' ? null : String(valueJSON)); },
    // A site's own script: in this engine, as there is no other to give it.
    evaluate: function (script) { var v = (0, eval)(String(script)); return v === undefined || v === null ? null : String(v); },
    md5: function (text) { return digest('MD5', text); },
    sha256: function (text) { return digest('SHA256', text); },
    base64Encode: function (text) { return toB64(utf8(text)); },
    base64Decode: function (text) { return fromUtf8(fromB64(text)); },
    log: log,
    // A page in the app's own browser, hidden (Comix's): what it posted, its poll's answer, its HTML.
    webview: function (payloadJSON, callback) {
      var id = 'w' + (++G.__nuvio_seq), over = false, o;
      function answer(e, t) { if (over) return; over = true; callback(e, t); }
      try { o = JSON.parse(payloadJSON); } catch (e) { answer('Its page was not understood', null); return; }
      G.__nuvio_pending[id] = { resolve: function (t) { answer(null, String(t)); }, reject: function (e) { answer(String(e), null); } };
      G.sendMessage('sky_ask', JSON.stringify({ id: id, what: 'webview', payload: o }));
    },
  } });

  // ---------------------------------------------------------------- the media host
  var timers = {}, seq = 0;
  G.__mediaHost = {
    apiLevel: 1,
    http: function (requestJSON, callback) {
      var done = false;
      function answer(error, json) { if (done) return; done = true; try { callback(error, json); } catch (e) { log('error', e); } }
      var r;
      try { r = JSON.parse(requestJSON); } catch (e) { Promise.resolve().then(function () { answer('invalid request', null); }); return; }
      var init = { method: String(r.method || 'GET').toUpperCase(), headers: r.headers || {}, redirect: r.followRedirects === false ? 'manual' : 'follow' };
      if (r.body != null) init.body = String(r.body);
      request(r.url, init).then(function (res) {
        if (res._networkError) { answer(String(res._networkError), null); return; }
        var headers = headersOf(res), cookies = headers['set-cookie'] ? [headers['set-cookie']] : [];
        delete headers['set-cookie'];
        answer(null, JSON.stringify({ status: res.status, statusText: res.statusText || '', url: res.url || r.url, headers: headers, setCookie: cookies, body: bodyAs(res, r.responseType) }));
      }, function (e) { answer(String((e && e.message) || e), null); });
    },
    setTimer: function (ms, fn) {
      var id = ++seq; timers[id] = 1;
      G.__sleep(Math.max(0, Number(ms) || 0)).then(function () { if (!timers[id]) return; delete timers[id]; fn(); });
      return id;
    },
    clearTimer: function (id) { delete timers[id]; },
    aes: function (requestJSON) {
      try {
        var r = JSON.parse(requestJSON);
        var mode = String(r.mode || 'cbc').toUpperCase() + (r.padding === 'none' ? '/NOPADDING' : '');
        var out = crypto({ op: 'aes_decrypt', mode: mode, key: r.keyHex, iv: r.ivHex || '', data: toHex(fromB64(r.dataB64)) });
        return JSON.stringify({ dataB64: toB64(fromHex(out)) });
      } catch (e) { return JSON.stringify({ error: String((e && e.message) || e) }); }
    },
    log: log,
    parseHtml: parseHtml,
  };

  // ---------------------------------------------------------------- the calls the app makes, as mangayomi.js answers them
  function ext() {
    var e = G.__yorin_ext && G.__yorin_ext['default'];
    if (!e || typeof e.invoke !== 'function') throw new Error('streamlah:unsupported');
    return e;
  }
  function media() { if (!G.__mediaRuntime) throw new Error('streamlah:unsupported'); return G.__mediaRuntime; }
  function invoke(method, args) {
    return new Promise(function (resolve, reject) {
      ext().invoke(INDEX, method, JSON.stringify(args), function (error, json) { if (error != null) reject(new Error(String(error))); else resolve(json == null ? null : JSON.parse(json)); });
    });
  }
  function play(method, args) {
    return new Promise(function (resolve, reject) {
      media().invoke(method, JSON.stringify(args), function (error, json) { if (error != null) reject(new Error(String(error))); else resolve(json == null ? null : JSON.parse(json)); });
    });
  }
  function text(x) { return x === undefined || x === null || x === '' ? null : String(x); }
  function list(x) { return Array.isArray(x) ? x : []; }
  function described(i) { return JSON.parse(ext().describe(i)); }
  function base() { try { return Y.kind === 'media' ? JSON.parse(media().describe()).info.baseUrl : described(INDEX).baseUrl; } catch (e) { return ''; } }
  function abs(url) {
    url = String(url || '');
    if (/^[a-z][a-z0-9+.-]*:/i.test(url)) return url;
    var b = String(base() || '').replace(/\/+$/, '');
    if (url.indexOf('//') === 0) return 'https:' + url;
    return b ? b + (url.charAt(0) === '/' ? '' : '/') + url : url;
  }
  function headersText(h) { var out = {}; if (h && typeof h === 'object') Object.keys(h).forEach(function (k) { if (h[k] != null) out[k] = String(h[k]); }); return out; }
  function mangas(p) {
    var items = list(p && p.mangas).filter(function (m) { return m && m.url && m.title; })
      .map(function (m) { return { name: String(m.title), link: String(m.url), imageUrl: text(m.thumbnail_url) }; });
    return { list: items, hasNextPage: !!(p && p.hasNextPage) };
  }
  function items(got) {
    var all = list(got).filter(function (m) { return m && m.url && m.title; })
      .map(function (m) { return { name: String(m.title), link: String(m.url), imageUrl: text(m.cover) }; });
    return { list: all, hasNextPage: all.length > 0 };
  }
  // Mihon's status as Mangayomi's: 0 ongoing, 1 completed, 2 on hiatus, 3 cancelled, 4 publishing finished.
  var STATUS = { 1: 0, 2: 1, 4: 4, 5: 3, 6: 2 };
  function statusOf(s) {
    if (typeof s === 'number') return has(STATUS, s) ? STATUS[s] : null;
    var t = String(s || '').toLowerCase();
    return /complet|finish|ended/.test(t) ? 1 : /hiatus/.test(t) ? 2 : /cancel/.test(t) ? 3 : /ongoing|airing|releas|current/.test(t) ? 0 : null;
  }
  function genres(g) { return Array.isArray(g) ? g.map(String) : typeof g === 'string' ? g.split(',').map(function (x) { return x.trim(); }).filter(Boolean) : []; }

  // Settings, as the settings page draws a Mihon extension's.
  function value(key, fallback) { if (!has(kept, key)) return fallback; try { return JSON.parse(kept[key]); } catch (e) { return fallback; } }
  function mangaSettings() {
    return list(described(INDEX).preferences).filter(function (p) { return p && p.key; }).map(function (p) {
      var v = value('y' + INDEX + ':' + p.key, p['default']);
      var entries = list(p.entries).map(function (e) { return String(e.title); }), values = list(p.entries).map(function (e) { return String(e.value); });
      if (p.type === 'toggle') return { key: p.key, type: 'switch', title: text(p.title), summary: text(p.summary), value: !!v };
      if (p.type === 'list') return { key: p.key, type: 'list', title: text(p.title), summary: text(p.summary), value: v == null ? null : String(v), entries: entries, values: values };
      if (p.type === 'multiselect') return { key: p.key, type: 'multi', title: text(p.title), summary: text(p.summary), value: list(v).map(String), entries: entries, values: values };
      if (p.type === 'text') return { key: p.key, type: 'text', title: text(p.title), summary: text(p.summary), message: null, value: v == null ? '' : String(v) };
      return { key: p.key, type: 'info', title: text(p.title) || p.key };
    });
  }
  function mediaDefs() { try { return list(JSON.parse(media().describe()).settings); } catch (e) { return []; } }
  function mediaSettings() {
    return mediaDefs().filter(function (p) { return p && p.key; }).map(function (p) {
      var v = value('m:' + p.key, p['default']);
      if (p.type === 'bool') return { key: p.key, type: 'switch', title: text(p.label), summary: null, value: !!v };
      if (p.type === 'enum') return { key: p.key, type: 'list', title: text(p.label), summary: null, value: v == null ? null : String(v), entries: list(p.options).map(function (o) { return String(o.label); }), values: list(p.options).map(function (o) { return String(o.value); }) };
      return { key: p.key, type: 'text', title: text(p.label), summary: null, message: null, value: v == null ? '' : String(v) };
    });
  }
  // What a media source is told of its settings: those set, else their defaults.
  if (Y.kind === 'media') {
    var mine = {};
    Object.keys(kept).forEach(function (k) { if (k.indexOf('m:') === 0) { try { mine[k.slice(2)] = JSON.parse(kept[k]); } catch (e) {} } });
    G.__SOURCE_ID = String(Y.id || '');
    G.__settings = {}; G.__settings[G.__SOURCE_ID] = mine;
  }

  function pool(all, n, fn) {
    var at = 0, out = new Array(all.length);
    function next() { if (at >= all.length) return Promise.resolve(); var i = at++; return Promise.resolve(fn(all[i], i)).then(function (v) { out[i] = v; return next(); }); }
    var runs = []; for (var k = 0; k < Math.min(n, all.length); k++) runs.push(next());
    return Promise.all(runs).then(function () { return out; });
  }

  var manga = {
    about: function () {
      var e = ext();
      var sources = list(e.sources).map(function (_, i) { var d = described(i); return { index: i, name: d.name, lang: d.lang, baseUrl: d.baseUrl, supportsLatest: d.supportsLatest !== false, settings: list(d.preferences).length > 0, transform: !!d.hasImageTransform }; });
      return { supportsLatest: sources.length ? sources[INDEX].supportsLatest : true, headers: {}, settings: sources.some(function (s) { return s.settings; }), sources: sources };
    },
    popular: function (n) { return invoke('getPopularManga', [n]).then(mangas); },
    latest: function (n) { return invoke('getLatestUpdates', [n]).then(mangas); },
    search: function (query, n) { return invoke('getSearchManga', [n, String(query), []]).then(mangas); },
    // Its filters as Mihon's host gives them (MangaParts.category reads both): select, check, tri, sort, text and group's items.
    filters: function () { return invoke('getFilterList', []).then(function (all) { return list(all).map(mihonFilter); }); },
    // A page of its search with filters set as the app's category page keeps them: by place ("3", "5.12" in a group), a
    // select its choice, a check "1", a tri 1 or 2, a sort "its choice|desc" or "|asc". The rest keep the source's own.
    filtered: function (n, query, set) {
      return invoke('getFilterList', []).then(function (all) {
        var states = JSON.parse(JSON.stringify(list(all)));
        Object.keys(set || {}).forEach(function (path) {
          var at = path.split('.').map(Number), f = { state: states };
          for (var i = 0; i < at.length && f; i++) f = list(f.state)[at[i]];
          if (!f) return;
          var v = String(set[path]);
          if (f.type === 'select' || f.type === 'tristate') f.state = Number(v) || 0;
          else if (f.type === 'checkbox') f.state = v === '1' || v === 'true';
          else if (f.type === 'text') f.state = v;
          else if (f.type === 'sort') f.state = { index: Number(v.split('|')[0]) || 0, ascending: v.split('|')[1] === 'asc' };
        });
        return invoke('getSearchManga', [n, String(query || ''), states]);
      }).then(mangas);
    },
    detail: function (url, name) {
      return invoke('getMangaUpdate', [{ url: String(url), title: name == null ? '' : String(name) }, [], true, true]).then(function (u) {
        var m = (u && u.manga) || {};
        var chapters = list(u && u.chapters).filter(function (c) { return c && c.url; }).map(function (c) {
          return { name: text(c.name), url: String(c.url), dateUpload: c.date_upload ? String(c.date_upload) : null, scanlator: text(c.scanlator), number: typeof c.chapter_number === 'number' && c.chapter_number >= 0 ? c.chapter_number : null };
        });
        return { name: text(m.title), imageUrl: text(m.thumbnail_url), description: text(m.description), author: text(m.author), artist: text(m.artist), status: statusOf(m.status), genre: genres(m.genre), link: abs(m.url || url), chapters: chapters };
      });
    },
    // A source that scrambles its pictures (Asura Scans) gives each page as it was, to ask "transform" of it once it has come.
    pages: function (url) {
      var scrambles = !!described(INDEX).hasImageTransform;
      return invoke('getPageList', [{ url: String(url) }]).then(function (pages) {
        return pool(list(pages), 4, function (p) {
          var image = p.imageUrl ? Promise.resolve(p.imageUrl) : invoke('getImageUrl', [p]);
          return image.then(function (imageUrl) {
            var page = { index: p.index, url: p.url || '', imageUrl: imageUrl };
            var mine = scrambles ? page : undefined;
            return invoke('getImageRequest', [page]).then(function (r) { return { url: String((r && r.url) || imageUrl || ''), headers: r && r.headers ? headersText(r.headers) : null, page: mine }; }, function () { return { url: String(imageUrl || ''), headers: null, page: mine }; });
          });
        });
      }).then(function (all) { var seen = {}; return all.filter(function (p) { return p && p.url && !seen[p.url] && (seen[p.url] = true); }); });
    },
    // How a scrambled page goes back together, its picture having come [w] by [h]: {width, height, tiles}, or null.
    transform: function (page, w, h) { return invoke('getImageTransform', [page, w, h]).then(function (t) { return t || null; }); },
    settings: function () { return mangaSettings(); },
    setting: function (key, v) { keep('y' + INDEX + ':' + key, v === null || v === undefined ? null : JSON.stringify(v)); return mangaSettings(); },
  };

  function mihonFilter(f) {
    f = f || {};
    var kind = { select: 'select', checkbox: 'check', tristate: 'tri', sort: 'sort', text: 'text', group: 'group' }[f.type];
    var o = { type: kind || 'header', name: text(f.name) || '' };
    if (f.type === 'select' || f.type === 'sort') o.values = list(f.values).map(String);
    if (f.type === 'group') o.items = list(f.state).map(mihonFilter);
    return o;
  }

  var video = {
    about: function () {
      var d = JSON.parse(media().describe());
      var info = d.info || {};
      return { supportsLatest: false, headers: {}, settings: list(d.settings).length > 0, sources: [{ index: 0, name: info.name, lang: info.lang, baseUrl: info.baseUrl, supportsLatest: false, settings: list(d.settings).length > 0 }] };
    },
    // Its home's rows, each with the name to page through it by where it has one.
    home: function () {
      return play('getHome', [{}]).then(function (rows) {
        return list(rows).map(function (r) { var p = items(r && r.items); return { name: text(r && r.title) || '', section: r && r.id != null ? String(r.id) : null, list: p.list, hasNextPage: r && r.id != null && p.list.length > 0 }; })
          .filter(function (r) { return r.list.length > 0; });
      });
    },
    row: function (id, n) { return play('getHomePage', [String(id), n, {}]).then(items); },
    popular: function (n) { return play('popular', [n, {}]).then(items); },
    latest: function (n) { return play('latest', [n, {}]).then(items); },
    search: function (query, n) { return play('search', [String(query), n, {}]).then(items); },
    detail: function (url) {
      return play('getDetail', [String(url), {}]).then(function (d) {
        d = d || {};
        var episodes = list(d.episodes).length ? Promise.resolve(d.episodes) : play('getEpisodes', [String(url), {}]);
        return episodes.then(function (eps) {
          // Newest first, as Mangayomi's are: the app turns them round.
          var all = list(eps).filter(function (e) { return e && e.url; }).map(function (e) {
            return { name: text(e.title), url: String(e.url), number: typeof e.number === 'number' ? e.number : null, thumbnailUrl: text(e.thumbnail), description: null, dateUpload: text(e.airDate), isFiller: !!e.filler };
          }).reverse();
          return { name: text(d.title), imageUrl: text(d.cover), description: text(d.description), author: list(d.studios).join(', ') || null, artist: null, status: statusOf(d.status), genre: genres(d.genres), link: abs(d.url || url), chapters: all, malId: d.malId || null, anilistId: d.anilistId || null };
        });
      });
    },
    videos: function (url) {
      return play('getVideoSources', [String(url), {}]).then(function (got) {
        return list(got).filter(function (v) { return v && v.url; }).map(function (v) {
          var kind = v.kind === 'dub' ? 'Dub' : v.kind === 'raw' ? 'Raw' : v.kind === 'sub' ? 'Sub' : '';
          var name = [text(v.label), v.quality && v.quality !== 'auto' ? String(v.quality) : null, kind || null].filter(Boolean).join(' · ');
          return { url: String(v.url), originalUrl: String(v.url), quality: name, container: text(v.container), headers: headersText(v.headers),
            subtitles: list(v.subtitles).filter(function (s) { return s && s.url; }).map(function (s) { return { file: String(s.url), label: text(s.label) || text(s.lang) }; }), audios: [] };
        });
      });
    },
    settings: function () { return mediaSettings(); },
    setting: function (key, v) { keep('m:' + key, v === null || v === undefined ? null : JSON.stringify(v)); return mediaSettings(); },
  };

  G.__myo_call = function (name, args) {
    var done = false;
    function answer(v) { if (done) return; done = true; send('sky_result', { value: v === undefined ? null : v }); }
    function fail(e) { if (done) return; done = true; send('sky_result', { error: String((e && (e.message || e)) || 'It failed') }); }
    try {
      var calls = Y.kind === 'media' ? video : manga;
      var fn = calls[name];
      if (!fn) { fail('No such call: ' + name); return; }
      Promise.resolve().then(function () { return fn.apply(null, args || []); }).then(answer, fail);
    } catch (e) { fail(e); }
  };
})(globalThis);
