// Shiori media prelude, mediaApi 1. Part of tachiyomi-ios-extensions (Apache-2.0).
//
// The apps load this file into each media source's own JavaScript context, before the source's
// script. It turns the native bridge (`__mediaHost`, docs/MEDIA-HOST.md) into the globals media
// sources use: fetch, timers, base64, hashing, AES, the packer unpacker and HTML helpers. Then it
// registers the source: an SDK bundle (`__mediaExtension`, from defineMediaExtension) or a
// Zangetsu-format script (plain global functions). The host talks to the source only through
// `__mediaRuntime.describe()` and `__mediaRuntime.invoke()`.
//
// Written for this repository from the Zangetsu provider contract (its providers' README and how
// the providers call these globals). The apps bundle a copy and check its SHA-256, so any change
// here is a new prelude: update sdk/media/media-prelude.sha256 and the apps together.
(function (g) {
  "use strict";

  var MEDIA_API = 1;
  var DEFAULT_TIMEOUT_MS = 20000;
  var MAX_TIMEOUT_MS = 60000;
  var H = g.__mediaHost;
  if (!H || typeof H.http !== "function") throw new Error("media prelude: the host bridge __mediaHost is missing");

  if (typeof g.__SOURCE_ID === "undefined" || g.__SOURCE_ID === null) g.__SOURCE_ID = "";
  if (!g.__settings || typeof g.__settings !== "object") g.__settings = {};

  // ── Logging ──────────────────────────────────────────────────────────────

  function show(value) {
    if (typeof value === "string") return value;
    if (value instanceof Error) return value.name + ": " + value.message;
    try {
      return JSON.stringify(value);
    } catch (e) {
      return String(value);
    }
  }

  function log(level, args) {
    try {
      var parts = [];
      for (var i = 0; i < args.length; i++) parts.push(show(args[i]));
      H.log(level, parts.join(" "));
    } catch (e) {
      // Logging never breaks a source.
    }
  }

  g.console = {
    log: function () { log("info", arguments); },
    info: function () { log("info", arguments); },
    debug: function () { log("debug", arguments); },
    warn: function () { log("warn", arguments); },
    error: function () { log("error", arguments); },
  };

  // ── Timers ───────────────────────────────────────────────────────────────

  g.setTimeout = function (fn, ms) {
    if (typeof fn !== "function") throw new TypeError("setTimeout needs a function");
    var extra = Array.prototype.slice.call(arguments, 2);
    var delay = Math.max(0, Number(ms) || 0);
    return H.setTimer(delay, function () {
      try {
        fn.apply(null, extra);
      } catch (e) {
        log("error", ["setTimeout callback threw:", e]);
      }
    });
  };

  g.clearTimeout = function (id) {
    if (id !== undefined && id !== null) H.clearTimer(id);
  };

  // ── Bytes, Base64, UTF-8 ─────────────────────────────────────────────────

  var B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  var B64_INDEX = {};
  for (var bi = 0; bi < 64; bi++) B64_INDEX[B64.charAt(bi)] = bi;
  B64_INDEX["-"] = 62;
  B64_INDEX["_"] = 63;

  /** Base64 (standard or URL-safe, padding optional, whitespace ignored) → array of byte values. */
  function base64ToBytes(text) {
    var s = String(text === undefined || text === null ? "" : text).replace(/[\s=]/g, "");
    var out = [];
    var buffer = 0;
    var bits = 0;
    for (var i = 0; i < s.length; i++) {
      var v = B64_INDEX[s.charAt(i)];
      if (v === undefined) throw new Error("base64ToBytes: invalid character " + JSON.stringify(s.charAt(i)));
      buffer = (buffer << 6) | v;
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        out.push((buffer >> bits) & 0xff);
      }
    }
    return out;
  }

  function bytesToB64(bytes) {
    var out = "";
    var n = bytes.length;
    for (var i = 0; i < n; i += 3) {
      var a = bytes[i] & 0xff;
      var b = i + 1 < n ? bytes[i + 1] & 0xff : 0;
      var c = i + 2 < n ? bytes[i + 2] & 0xff : 0;
      out += B64.charAt(a >> 2) + B64.charAt(((a & 3) << 4) | (b >> 4));
      out += i + 1 < n ? B64.charAt(((b & 15) << 2) | (c >> 6)) : "=";
      out += i + 2 < n ? B64.charAt(c & 63) : "=";
    }
    return out;
  }

  function bytesToHex(bytes) {
    var out = "";
    for (var i = 0; i < bytes.length; i++) {
      var h = (bytes[i] & 0xff).toString(16);
      out += h.length === 1 ? "0" + h : h;
    }
    return out;
  }

  function hexToBytes(hex) {
    var s = String(hex || "");
    if (s.length % 2 !== 0 || /[^0-9a-fA-F]/.test(s)) throw new Error("not a hex string");
    var out = [];
    for (var i = 0; i < s.length; i += 2) out.push(parseInt(s.substr(i, 2), 16));
    return out;
  }

  function utf8Encode(text) {
    var s = String(text);
    var out = [];
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i);
      if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
        var d = s.charCodeAt(i + 1);
        if (d >= 0xdc00 && d <= 0xdfff) {
          c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
          i++;
        }
      }
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
      else if (c < 0x10000) out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      else out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    }
    return out;
  }

  /** Lenient UTF-8 decoding: a malformed sequence becomes U+FFFD. */
  function utf8Decode(bytes) {
    var out = "";
    var i = 0;
    var n = bytes.length;
    while (i < n) {
      var c = bytes[i++] & 0xff;
      var cp;
      var need;
      if (c < 0x80) {
        out += String.fromCharCode(c);
        continue;
      } else if (c >= 0xc2 && c < 0xe0) {
        cp = c & 0x1f;
        need = 1;
      } else if (c >= 0xe0 && c < 0xf0) {
        cp = c & 0x0f;
        need = 2;
      } else if (c >= 0xf0 && c < 0xf5) {
        cp = c & 0x07;
        need = 3;
      } else {
        out += "�";
        continue;
      }
      var ok = i + need <= n;
      for (var k = 0; ok && k < need; k++) {
        var x = bytes[i + k] & 0xff;
        if ((x & 0xc0) !== 0x80) ok = false;
        else cp = (cp << 6) | (x & 0x3f);
      }
      if (!ok) {
        out += "�";
        continue;
      }
      i += need;
      if (cp >= 0x10000) {
        cp -= 0x10000;
        out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
      } else {
        out += String.fromCharCode(cp);
      }
    }
    return out;
  }

  /** As in browsers: Base64 → a "binary string" (one char per byte). Lenient about padding. */
  g.atob = function (text) {
    var bytes = base64ToBytes(text);
    var out = "";
    for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
    return out;
  };

  /** As in browsers: a "binary string" → Base64. Characters above U+00FF throw. */
  g.btoa = function (text) {
    var s = String(text);
    var bytes = [];
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i);
      if (c > 0xff) throw new Error("btoa: character outside Latin-1 at index " + i);
      bytes.push(c);
    }
    return bytesToB64(bytes);
  };

  g.base64ToBytes = base64ToBytes;
  g.bytesToB64 = bytesToB64;
  g.bytesToHex = bytesToHex;

  // ── SHA-256 (FIPS 180-4), in JavaScript ──────────────────────────────────

  var K256 = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];

  function sha256Bytes(input) {
    var bytes = input.slice();
    var bitLength = bytes.length * 8;
    bytes.push(0x80);
    while (bytes.length % 64 !== 56) bytes.push(0);
    var high = Math.floor(bitLength / 0x100000000);
    var low = bitLength >>> 0;
    bytes.push((high >>> 24) & 255, (high >>> 16) & 255, (high >>> 8) & 255, high & 255);
    bytes.push((low >>> 24) & 255, (low >>> 16) & 255, (low >>> 8) & 255, low & 255);
    var h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
    var w = new Array(64);
    for (var off = 0; off < bytes.length; off += 64) {
      for (var t = 0; t < 16; t++) {
        var j = off + t * 4;
        w[t] = ((bytes[j] << 24) | (bytes[j + 1] << 16) | (bytes[j + 2] << 8) | bytes[j + 3]) >>> 0;
      }
      for (t = 16; t < 64; t++) {
        var x = w[t - 15];
        var y = w[t - 2];
        var s0 = ((x >>> 7) | (x << 25)) ^ ((x >>> 18) | (x << 14)) ^ (x >>> 3);
        var s1 = ((y >>> 17) | (y << 15)) ^ ((y >>> 19) | (y << 13)) ^ (y >>> 10);
        w[t] = (w[t - 16] + s0 + w[t - 7] + s1) >>> 0;
      }
      var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], gg = h[6], hh = h[7];
      for (t = 0; t < 64; t++) {
        var S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
        var ch = (e & f) ^ (~e & gg);
        var t1 = (hh + S1 + ch + K256[t] + w[t]) >>> 0;
        var S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
        var maj = (a & b) ^ (a & c) ^ (b & c);
        var t2 = (S0 + maj) >>> 0;
        hh = gg;
        gg = f;
        f = e;
        e = (d + t1) >>> 0;
        d = c;
        c = b;
        b = a;
        a = (t1 + t2) >>> 0;
      }
      h[0] = (h[0] + a) >>> 0;
      h[1] = (h[1] + b) >>> 0;
      h[2] = (h[2] + c) >>> 0;
      h[3] = (h[3] + d) >>> 0;
      h[4] = (h[4] + e) >>> 0;
      h[5] = (h[5] + f) >>> 0;
      h[6] = (h[6] + gg) >>> 0;
      h[7] = (h[7] + hh) >>> 0;
    }
    var out = [];
    for (var k = 0; k < 8; k++) out.push((h[k] >>> 24) & 255, (h[k] >>> 16) & 255, (h[k] >>> 8) & 255, h[k] & 255);
    return out;
  }

  function sha256HexSync(message) {
    var bytes = typeof message === "string" ? utf8Encode(message) : Array.prototype.slice.call(message || []);
    return bytesToHex(sha256Bytes(bytes));
  }

  /** SHA-256 of a string's UTF-8 bytes (or of a byte array), as hex. A Promise, as in Zangetsu. */
  g.sha256Hex = function (message) {
    try {
      return Promise.resolve(sha256HexSync(message));
    } catch (e) {
      return Promise.reject(e);
    }
  };

  // ── AES (native) ─────────────────────────────────────────────────────────

  /**
   * aesDecrypt({mode: "cbc"|"ctr"|"ecb", keyHex, ivHex, dataB64, padding?, output?}) → Promise.
   * ivHex is the IV for CBC and the initial counter block for CTR (`counterHex` is accepted too).
   * padding: "pkcs7" (default for CBC/ECB) or "none" (always for CTR). output: "utf8" (default),
   * "base64", "hex" or "bytes".
   */
  g.aesDecrypt = function (opts) {
    return new Promise(function (resolve, reject) {
      var o = opts || {};
      var mode = String(o.mode || "cbc").toLowerCase();
      if (mode !== "cbc" && mode !== "ctr" && mode !== "ecb") throw new Error("aesDecrypt: unknown mode " + mode);
      var keyHex = String(o.keyHex || "");
      var ivHex = String(o.ivHex || o.counterHex || "");
      if (!/^[0-9a-fA-F]+$/.test(keyHex) || [32, 48, 64].indexOf(keyHex.length) < 0) {
        throw new Error("aesDecrypt: keyHex must be 16, 24 or 32 bytes of hex");
      }
      if (mode !== "ecb" && !/^[0-9a-fA-F]{32}$/.test(ivHex)) throw new Error("aesDecrypt: ivHex must be 16 bytes of hex");
      var padding = mode === "ctr" ? "none" : o.padding === "none" ? "none" : "pkcs7";
      var request = {
        op: "decrypt",
        mode: mode,
        keyHex: keyHex.toLowerCase(),
        ivHex: mode === "ecb" ? "" : ivHex.toLowerCase(),
        dataB64: bytesToB64(base64ToBytes(o.dataB64 || "")),
        padding: padding,
      };
      var reply = JSON.parse(H.aes(JSON.stringify(request)));
      if (!reply || reply.error || typeof reply.dataB64 !== "string") {
        throw new Error("aesDecrypt: " + ((reply && reply.error) || "no result"));
      }
      var output = o.output || "utf8";
      if (output === "base64") resolve(reply.dataB64);
      else if (output === "hex") resolve(bytesToHex(base64ToBytes(reply.dataB64)));
      else if (output === "bytes") resolve(base64ToBytes(reply.dataB64));
      else resolve(utf8Decode(base64ToBytes(reply.dataB64)));
    });
  };

  // ── HTML and URL helpers ─────────────────────────────────────────────────

  var ENTITIES = {
    amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", ndash: "–", mdash: "—",
    hellip: "…", lsquo: "‘", rsquo: "’", ldquo: "“", rdquo: "”", laquo: "«",
    raquo: "»", middot: "·", bull: "•", copy: "©", reg: "®", trade: "™",
    times: "×", deg: "°", eacute: "é", egrave: "è", agrave: "à", ouml: "ö",
    uuml: "ü", auml: "ä", szlig: "ß", star: "☆",
  };

  function codePoint(n) {
    if (!(n > 0 && n <= 0x10ffff)) return "�";
    if (n < 0x10000) return String.fromCharCode(n);
    n -= 0x10000;
    return String.fromCharCode(0xd800 + (n >> 10), 0xdc00 + (n & 0x3ff));
  }

  function decodeEntities(text) {
    return String(text).replace(/&(#[xX][0-9a-fA-F]+|#\d+|[a-zA-Z][a-zA-Z0-9]*);/g, function (whole, name) {
      if (name.charAt(0) === "#") {
        var hex = name.charAt(1) === "x" || name.charAt(1) === "X";
        return codePoint(parseInt(name.slice(hex ? 2 : 1), hex ? 16 : 10));
      }
      var value = ENTITIES[name] !== undefined ? ENTITIES[name] : ENTITIES[name.toLowerCase()];
      return value === undefined ? whole : value;
    });
  }

  /** Visible text of an HTML fragment: tags removed, entities decoded, whitespace collapsed. */
  g.htmlText = function (html) {
    if (html === undefined || html === null) return "";
    var s = String(html)
      .replace(/<(script|style)\b[\s\S]*?<\/\1\s*>/gi, " ")
      .replace(/<br\s*\/?>/gi, " ")
      .replace(/<[^>]*>/g, "");
    return decodeEntities(s).replace(/[\s ]+/g, " ").replace(/^ | $/g, "");
  };

  function removeDotSegments(path) {
    var input = path.split("/");
    var out = [];
    for (var i = 0; i < input.length; i++) {
      var seg = input[i];
      if (seg === "..") {
        if (out.length > 1) out.pop();
        if (i === input.length - 1) out.push("");
      } else if (seg === ".") {
        if (i === input.length - 1) out.push("");
      } else {
        out.push(seg);
      }
    }
    return out.join("/");
  }

  /** Resolves `href` against `base` (RFC 3986). Absolute URLs come back unchanged; "" for no href. */
  g.absUrl = function (href, base) {
    var h = String(href === undefined || href === null ? "" : href).replace(/^\s+|\s+$/g, "");
    if (!h) return "";
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(h)) return h;
    var b = String(base || "");
    var m = /^([a-zA-Z][a-zA-Z0-9+.-]*:)(\/\/[^\/?#]*)?([^?#]*)(\?[^#]*)?/.exec(b);
    if (!m) return h.indexOf("//") === 0 ? "https:" + h : h;
    var scheme = m[1];
    var authority = m[2] || "";
    var path = m[3] || "";
    var query = m[4] || "";
    if (h.indexOf("//") === 0) return scheme + h;
    if (h.charAt(0) === "#") return scheme + authority + path + query + h;
    if (h.charAt(0) === "?") return scheme + authority + (path || "/") + h;
    var tail = /^([^?#]*)(.*)$/.exec(h);
    var target;
    if (tail[1].charAt(0) === "/") target = tail[1];
    else if (authority && !path) target = "/" + tail[1];
    else target = path.slice(0, path.lastIndexOf("/") + 1) + tail[1];
    return scheme + authority + removeDotSegments(target) + tail[2];
  };

  // ── Dean Edwards packer: unpackJs ────────────────────────────────────────

  var BASE62 = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";

  /** Reads a JS string literal starting at s[i] (a quote). Returns {value, end} or null. */
  function readLiteral(s, i) {
    var quote = s.charAt(i);
    if (quote !== "'" && quote !== '"') return null;
    var out = "";
    for (var j = i + 1; j < s.length; j++) {
      var c = s.charAt(j);
      if (c === quote) return { value: out, end: j + 1 };
      if (c !== "\\") {
        out += c;
        continue;
      }
      var n = s.charAt(++j);
      if (n === "n") out += "\n";
      else if (n === "r") out += "\r";
      else if (n === "t") out += "\t";
      else if (n === "x" && /^[0-9a-fA-F]{2}$/.test(s.substr(j + 1, 2))) {
        out += String.fromCharCode(parseInt(s.substr(j + 1, 2), 16));
        j += 2;
      } else if (n === "u" && /^[0-9a-fA-F]{4}$/.test(s.substr(j + 1, 4))) {
        out += String.fromCharCode(parseInt(s.substr(j + 1, 4), 16));
        j += 4;
      } else out += n;
    }
    return null;
  }

  function unbase(word, radix) {
    if (radix <= 36) {
      if (!/^[0-9a-zA-Z]+$/.test(word)) return -1;
      var v = parseInt(word, radix);
      return isNaN(v) ? -1 : v;
    }
    var total = 0;
    for (var i = 0; i < word.length; i++) {
      var d = BASE62.indexOf(word.charAt(i));
      if (d < 0 || d >= radix) return -1;
      total = total * radix + d;
    }
    return total;
  }

  /** Unpacks the first `eval(function(p,a,c,k,e,d){…}('…',a,c,'…'.split('|'),…))` in s, or null. */
  function unpackOnce(s) {
    var head = /eval\(\s*function\s*\(\s*p\s*,\s*a\s*,\s*c\s*,\s*k\s*,\s*e\s*,\s*[rd]\s*\)/.exec(s);
    if (!head) return null;
    var call = s.indexOf("}(", head.index);
    if (call < 0) return null;
    var i = call + 2;
    while (/\s/.test(s.charAt(i))) i++;
    var payload = readLiteral(s, i);
    if (!payload) return null;
    var nums = /^\s*,\s*(\d+|\[\])\s*,\s*(\d+)\s*,\s*/.exec(s.slice(payload.end));
    if (!nums) return null;
    var radix = nums[1] === "[]" ? 62 : parseInt(nums[1], 10);
    var count = parseInt(nums[2], 10);
    if (!(radix >= 2 && radix <= 62)) return null;
    var dictAt = payload.end + nums[0].length;
    var dict = readLiteral(s, dictAt);
    if (!dict) return null;
    var split = /^\s*\.split\(\s*(['"])\|\1\s*\)/.exec(s.slice(dict.end));
    if (!split) return null;
    var words = dict.value.split("|");
    // The rest of the call: `,0,{}))` or `))`. End after the parenthesis that closes eval(.
    var rest = s.slice(dict.end + split[0].length);
    var close = /^[^)]*\)\s*\)/.exec(rest);
    var end = dict.end + split[0].length + (close ? close[0].length : 0);
    var code = payload.value.replace(/\b\w+\b/g, function (word) {
      var n = unbase(word, radix);
      return n >= 0 && n < count && words[n] ? words[n] : word;
    });
    return s.slice(0, head.index) + code + s.slice(end);
  }

  /** Every packed block in `source` replaced by its unpacked code; unpacked input comes back as is. */
  g.unpackJs = function (source) {
    var s = String(source === undefined || source === null ? "" : source);
    for (var guard = 0; guard < 16; guard++) {
      var next = unpackOnce(s);
      if (next === null || next === s) break;
      s = next;
    }
    return s;
  };

  // ── Network ──────────────────────────────────────────────────────────────

  function hostOf(url) {
    var m = /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/(?:[^@\/?#]*@)?(\[[^\]]*\]|[^:\/?#]*)/.exec(String(url));
    return m ? m[1].toLowerCase() : "";
  }

  /** Why a URL may not be fetched (non-HTTP scheme, loopback or private network), or null. */
  function blockedReason(url) {
    if (!/^https?:\/\//i.test(url)) return "only http and https URLs can be fetched";
    var host = hostOf(url).replace(/\.$/, "");
    if (!host) return "the URL has no host";
    if (host === "localhost" || /\.(localhost|local|internal|lan|home\.arpa)$/.test(host)) return "local hosts cannot be fetched";
    var v4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(host);
    if (v4) {
      var a = +v4[1];
      var b = +v4[2];
      if (a === 0 || a === 10 || a === 127 || (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) ||
        (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127) || a >= 224) {
        return "private and loopback addresses cannot be fetched";
      }
    }
    if (host.charAt(0) === "[") {
      var v6 = host.slice(1, -1);
      if (v6 === "::1" || v6 === "::" || /^f[cd]/.test(v6) || /^fe[89ab]/.test(v6) || /^::ffff:/.test(v6)) {
        return "private and loopback addresses cannot be fetched";
      }
    }
    return null;
  }

  // Cloudflare and captcha checks are never solved here (the house rule). They fail the request,
  // and an invoke that comes back empty because of one fails with a "challenge:" error, which the
  // apps answer by offering the page in a WebView for the user to pass.
  var challenges = [];

  function challengeOf(status, headers, body, url) {
    if (headers["cf-mitigated"] === "challenge") return hostOf(url);
    if (status !== 403 && status !== 429 && status !== 503) return null;
    var head = String(body || "").slice(0, 20000);
    return /Just a moment\.\.\.|cf-browser-verification|challenge-platform|cf_chl_|cf-turnstile|g-recaptcha|h-captcha|hcaptcha\.com/i.test(head)
      ? hostOf(url)
      : null;
  }

  function challengeError(host) {
    var error = new Error("challenge: " + host + " is showing a Cloudflare or captcha check");
    error.name = "ChallengeError";
    error.challengeHost = host;
    return error;
  }

  function makeResponse(raw, requestUrl) {
    var headers = {};
    var source = raw.headers || {};
    for (var name in source) {
      if (Object.prototype.hasOwnProperty.call(source, name)) headers[name.toLowerCase()] = String(source[name]);
    }
    var setCookie = Array.isArray(raw.setCookie) ? raw.setCookie.map(String) : [];
    if (setCookie.length && headers["set-cookie"] === undefined) headers["set-cookie"] = setCookie.join(", ");
    var body = typeof raw.body === "string" ? raw.body : "";
    var status = Number(raw.status) || 0;
    return {
      ok: status >= 200 && status < 300,
      status: status,
      statusText: String(raw.statusText || ""),
      headers: headers,
      setCookie: setCookie,
      url: String(raw.url || requestUrl),
      redirected: Boolean(raw.url) && raw.url !== requestUrl,
      body: body,
      text: function () {
        return Promise.resolve(body);
      },
      json: function () {
        try {
          return Promise.resolve(JSON.parse(body));
        } catch (e) {
          return Promise.reject(new Error("Invalid JSON from " + requestUrl + ": " + e.message));
        }
      },
    };
  }

  /**
   * fetch(url, {method, headers, body, timeoutMs, followRedirects | redirect: "manual",
   * responseType: "text" | "base64"}). Resolves for every HTTP status; rejects on network
   * errors, timeouts, blocked addresses and Cloudflare/captcha checks.
   */
  g.fetch = function (input, opts) {
    return new Promise(function (resolve, reject) {
      var o = opts || {};
      var url = String(input === undefined || input === null ? "" : input);
      var blocked = blockedReason(url);
      if (blocked) throw new Error("fetch refused " + url + ": " + blocked);
      var method = String(o.method || "GET").toUpperCase();
      var headers = {};
      var given = o.headers || {};
      for (var name in given) {
        if (Object.prototype.hasOwnProperty.call(given, name) && given[name] !== undefined && given[name] !== null) {
          headers[name] = String(given[name]);
        }
      }
      var body = null;
      if (o.body !== undefined && o.body !== null) {
        if (typeof o.body === "string") body = o.body;
        else {
          body = JSON.stringify(o.body);
          var typed = false;
          for (var h in headers) if (h.toLowerCase() === "content-type") typed = true;
          if (!typed) headers["Content-Type"] = "application/json";
        }
      }
      var timeoutMs = Number(o.timeoutMs) > 0 ? Math.min(Number(o.timeoutMs), MAX_TIMEOUT_MS) : DEFAULT_TIMEOUT_MS;
      var request = {
        url: url,
        method: method,
        headers: headers,
        body: body,
        timeoutMs: timeoutMs,
        followRedirects: !(o.followRedirects === false || o.redirect === "manual"),
        responseType: o.responseType === "base64" ? "base64" : "text",
        sourceId: String(g.__SOURCE_ID || ""),
      };
      var settled = false;
      // The host enforces timeoutMs; this is the backstop if its callback never comes.
      var backstop = g.setTimeout(function () {
        if (settled) return;
        settled = true;
        reject(new Error("fetch timed out after " + timeoutMs + " ms (" + method + " " + url + ")"));
      }, timeoutMs + 2000);
      H.http(JSON.stringify(request), function (error, json) {
        if (settled) return;
        settled = true;
        g.clearTimeout(backstop);
        if (error !== null && error !== undefined) {
          reject(new Error(String(error) + " (" + method + " " + url + ")"));
          return;
        }
        var raw;
        try {
          raw = JSON.parse(json);
        } catch (e) {
          reject(new Error("fetch: the host sent an unreadable response for " + url));
          return;
        }
        var response = makeResponse(raw, url);
        var challenged = challengeOf(response.status, response.headers, response.body, response.url);
        if (challenged) {
          challenges.push(challenged);
          reject(challengeError(challenged));
          return;
        }
        resolve(response);
      });
    });
  };

  /** Shared extractors are not part of mediaApi 1: every call rejects. */
  g.extractVideo = function (url) {
    return Promise.reject(new Error("extractVideo: unsupported host " + (hostOf(url) || String(url))));
  };

  // A minimal `__host` so the SDK's HTML parser (sdk/src/html.ts) works in a media context.
  if (typeof g.__host === "undefined") {
    g.__host = {
      apiLevel: 0,
      parseHtml: function (html, baseUri) {
        if (typeof H.parseHtml !== "function") throw new Error("this host has no HTML parser");
        return H.parseHtml(String(html), String(baseUri || ""));
      },
      log: function (level, message) {
        H.log(level, String(message));
      },
      sha256: sha256HexSync,
      base64Encode: function (text) {
        return bytesToB64(utf8Encode(text));
      },
      base64Decode: function (text) {
        try {
          return utf8Decode(base64ToBytes(text));
        } catch (e) {
          return null;
        }
      },
      prefGet: function () {
        return null;
      },
      prefSet: function () {},
      http: function (_payload, callback) {
        callback("media sources use fetch(), not the manga host's http", null);
      },
    };
  }

  // ── Registration and the host-facing runtime ─────────────────────────────

  var METHODS = ["getInfo", "getHome", "getHomePage", "popular", "latest", "search", "getDetail", "getEpisodes", "getVideoSources", "getSettings"];
  var REQUIRED = ["getInfo", "search", "getDetail", "getVideoSources"];
  var registered = null;

  function register() {
    if (registered) return registered;
    var impl = {};
    var format;
    var ext = typeof g.__mediaExtension !== "undefined" && g.__mediaExtension ? g.__mediaExtension : null;
    if (ext) {
      ext = ext["default"] || ext;
      if (typeof ext.mediaApi === "number" && ext.mediaApi > MEDIA_API) {
        throw new Error("this source needs mediaApi " + ext.mediaApi + "; the app has " + MEDIA_API);
      }
      format = "sdk";
      for (var i = 0; i < METHODS.length; i++) if (typeof ext[METHODS[i]] === "function") impl[METHODS[i]] = ext[METHODS[i]].bind(ext);
    } else {
      format = "zangetsu";
      for (var j = 0; j < METHODS.length; j++) if (typeof g[METHODS[j]] === "function") impl[METHODS[j]] = g[METHODS[j]];
    }
    var missing = REQUIRED.filter(function (name) {
      return !impl[name];
    });
    if (missing.length) throw new Error("not a media source: " + missing.join(", ") + " missing");
    registered = { format: format, impl: impl };
    return registered;
  }

  function guessContainer(url) {
    if (/\.m3u8(?:[?#]|$)/i.test(url)) return "hls";
    if (/\.mkv(?:[?#]|$)/i.test(url)) return "mkv";
    return "mp4";
  }

  function guessSubtitleFormat(url) {
    if (/\.srt(?:[?#]|$)/i.test(url)) return "srt";
    if (/\.(ass|ssa)(?:[?#]|$)/i.test(url)) return "ass";
    return "vtt";
  }

  function stringMap(object) {
    var out = {};
    for (var k in object || {}) {
      if (Object.prototype.hasOwnProperty.call(object, k) && object[k] !== undefined && object[k] !== null) out[k] = String(object[k]);
    }
    return out;
  }

  /** getVideoSources results in one shape for the players, whatever the source format. */
  function normalizeSources(list) {
    if (!Array.isArray(list)) return [];
    var out = [];
    for (var i = 0; i < list.length; i++) {
      var s = list[i];
      if (!s || typeof s.url !== "string" || !s.url) continue;
      var v = {};
      for (var key in s) if (Object.prototype.hasOwnProperty.call(s, key)) v[key] = s[key];
      v.quality = s.quality ? String(s.quality) : "auto";
      v.container = s.container === "hls" || s.container === "mp4" || s.container === "mkv" ? s.container : guessContainer(s.url);
      v.headers = stringMap(s.headers);
      v.kind = s.kind === "dub" || s.kind === "raw" ? s.kind : "sub";
      v.audioLang = s.audioLang ? String(s.audioLang) : null;
      v.label = s.label ? String(s.label) : null;
      var subs = Array.isArray(s.subtitles) ? s.subtitles : [];
      v.subtitles = [];
      for (var j = 0; j < subs.length; j++) {
        var t = subs[j];
        if (!t || typeof t.url !== "string" || !t.url) continue;
        v.subtitles.push({
          url: t.url,
          lang: String(t.lang || t.label || "und"),
          label: String(t.label || t.lang || "Subtitles"),
          format: t.format === "srt" || t.format === "ass" || t.format === "vtt" ? t.format : guessSubtitleFormat(t.url),
          default: Boolean(t["default"]),
        });
      }
      if (s.skips !== undefined && !Array.isArray(s.skips)) delete v.skips;
      out.push(v);
    }
    return out;
  }

  function isEmpty(value) {
    return value === null || value === undefined || (Array.isArray(value) && value.length === 0);
  }

  function errorText(error) {
    if (error instanceof Error) return error.message + (error.stack ? "\n" + error.stack : "");
    return String(error);
  }

  function sourceName() {
    try {
      var info = register().impl.getInfo();
      return (info && info.name) || String(g.__SOURCE_ID || "source");
    } catch (e) {
      return String(g.__SOURCE_ID || "source");
    }
  }

  function call(method, args) {
    var impl = register().impl;
    var fn = impl[method];
    if (fn) return fn.apply(null, args);
    if (method === "getHome" || method === "getHomePage" || method === "getSettings") return [];
    if (method === "getEpisodes") {
      return Promise.resolve(impl.getDetail.apply(null, args)).then(function (detail) {
        return (detail && detail.episodes) || [];
      });
    }
    throw new Error(method + " is not supported by this source");
  }

  g.__mediaRuntime = {
    mediaApi: MEDIA_API,

    /** JSON: {mediaApi, format, info, settings, methods}. Run once after the script loads. */
    describe: function () {
      var r = register();
      var settings = r.impl.getSettings ? r.impl.getSettings() : [];
      return JSON.stringify({
        mediaApi: MEDIA_API,
        format: r.format,
        info: r.impl.getInfo(),
        settings: Array.isArray(settings) ? settings : [],
        methods: METHODS.filter(function (name) {
          return Boolean(r.impl[name]);
        }),
      });
    },

    /** Calls `method` with the JSON array `argsJSON`; `callback(error, resultJSON)` runs once. */
    invoke: function (method, argsJSON, callback) {
      var mark = challenges.length;
      var finished = false;
      function finish(error, value) {
        if (finished) return;
        finished = true;
        callback(error, error === null ? JSON.stringify(value === undefined ? null : value) : null);
      }
      function challengeSince() {
        return challenges.length > mark ? challenges[challenges.length - 1] : null;
      }
      Promise.resolve()
        .then(function () {
          if (METHODS.indexOf(method) < 0) throw new Error("unknown method " + method);
          var args = JSON.parse(argsJSON || "[]");
          if (!Array.isArray(args)) throw new Error("arguments must be a JSON array");
          return call(method, args);
        })
        .then(
          function (value) {
            var result = method === "getVideoSources" ? normalizeSources(value) : value;
            var host = challengeSince();
            if (host && isEmpty(result)) finish(challengeError(host).message, null);
            else finish(null, result);
          },
          function (error) {
            var host = challengeSince();
            var message = host ? challengeError(host).message : sourceName() + " " + method + " failed: " + errorText(error);
            log("error", [message]);
            finish(message, null);
          },
        );
    },
  };
})(typeof globalThis !== "undefined" ? globalThis : this);
