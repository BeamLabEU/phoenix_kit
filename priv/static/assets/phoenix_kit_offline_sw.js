// PhoenixKit's offline service worker (PhoenixKit.Offline).
//
// Served at PhoenixKit.Offline.worker_url/0 with Etcher's worker after it, in
// one file: a site has one worker per scope, and Etcher's registration (its
// `offline_sw`) already uses that URL, so the browser updates it in place.
// This part's fetch listener runs first; what it does not answer goes on to
// Etcher's, untouched.
//
//   identity   kit pages carry `x-pk-user` (the signed-in person's uuid, or
//              "anon"). The worker takes the person from the last page the
//              NETWORK answered with one, never from a page's message (a
//              stale tab of someone else, or a kept copy running offline,
//              could say anything). "Last" is by when the request STARTED:
//              a slow answer to a request made before a newer one (another
//              tab, signed in as someone else then) is not news, and does
//              not bring the earlier person back. It answers from kept
//              copies only for that person, and nothing once the server
//              said "anon".
//   shell      a page posts {type: "pk-offline:shell", page, urls, optional}:
//              the page and its required scripts and styles become
//              visible together after every write succeeds. Optional
//              files follow the reply. Files on other origins need CORS
//              to be verified (an opaque response may be an error page).
//              Offline the worker serves the saved assets and adds
//              <meta name="pk-offline-copy"> to the page. One page per path,
//              answered for any query (the page itself shows what the query
//              names, PhoenixKitOfflinePage): it wins over Etcher's copy of
//              the URL, which may be older than the last download.
//   files      offline downloads (packs) are caches named
//              "pk-pack:<person>:<pack>", written by the page, holding each
//              file under <origin>/__pk_file__/<uuid>/<variant> (header
//              x-pk-v: the file's version). A file URL
//              (…/file/<uuid>/<variant>/<token>?v=…) is answered from there
//              whatever its token (a private file's token expires): at once
//              when the version matches, else the network first, and the
//              older copy only to show when the network fails. A download
//              (the URL's pk_download=1) never gets an older copy: it
//              would be stored as the new version. Pages post
//              {type: "pk-offline:packs-changed"} after writing one.
//   etcher     a navigation that the network cannot answer and no shell
//              holds falls back to Etcher's kept copy of it (its cache, marked
//              the way Etcher's worker marks it), only when that copy's own
//              x-pk-user (the server's answer Etcher stored) names the person
//              signed in: Etcher's cache is one for the whole browser. Every
//              navigation of this origin is answered here, the host's own
//              pages too (outside the kit's prefix), so Etcher's listener
//              never serves a page copy without this check. When
//              Etcher is asked to keep a page before this worker has seen
//              any page, this part reads the page too, to learn the person.
//   waiting    a navigation gets NETWORK_WAIT_MS before a kept copy answers
//              it; with no kept copy it waits for the network as long as the
//              network takes (a slow page is not an offline one).
//
// Every cache this worker writes is named "pk-…": the logout wipes them all.
(function () {
  "use strict";

  var PREFIX = self.__PK_PREFIX__ || "/";       // the kit's URL prefix (set by the server)
  var STATE_CACHE = "pk-sw-state";
  var STATE_KEY = "/__pk_sw_state__";
  var FILE_KEY = "/__pk_file__/";
  var SHELL = "pk-shell:", PACK = "pk-pack:";
  var ETCHER_CACHE = "etcher-offline-v1";       // Etcher's worker (a test keeps it equal)
  var NETWORK_WAIT_MS = 6000;
  var FILE_RE = /\/file\/([0-9a-fA-F-]{36})\/([A-Za-z0-9_.-]+)(?:\/|$)/;
  var USER_RE = /^[A-Za-z0-9-]{1,64}$/;

  var user;            // undefined: not read yet; null: nobody; else the uuid
  var learned = false; // whether any network answer ever named the person (else null means "not known yet")
  var userAt = 0;      // when the request that named `user` started (asked())
  var lastAsk = 0;
  var userLoad = null;
  var stateWrite = Promise.resolve();
  var index = null;    // { files: Set(key), shell: Set(url) } for the current person
  var indexLoad = null;

  function origin() { return self.location.origin; }

  function strip(url) { return String(url).split("#")[0]; }
  function bare(url) { return strip(url).split("?")[0]; }

  // ── who is signed in ───────────────────────────────────────────────────
  function loadUser() {
    if (user !== undefined) return Promise.resolve(user);
    if (userLoad) return userLoad;
    userLoad = caches.open(STATE_CACHE).then(function (c) { return c.match(STATE_KEY); })
      .then(function (res) { return res ? res.json() : {}; })
      .then(function (st) {
        if (user === undefined) {
          learned = !!st && Object.prototype.hasOwnProperty.call(st, "user");
          user = st && USER_RE.test(st.user || "") ? st.user : null;
          userAt = st && typeof st.at === "number" ? st.at : 0;
        }
        return user;
      },
        function () { if (user === undefined) user = null; return user; });
    return userLoad;
  }

  // A stamp for a request about to go to the network, strictly increasing
  // (the clock, or one past the last stamp if the clock stood still).
  function asked() {
    lastAsk = Math.max(Date.now(), lastAsk + 1, userAt + 1);
    return lastAsk;
  }

  // `at`: when the request whose answer names `u` started. An answer to a
  // request older than the one `user` came from changes nothing.
  function setUser(u, at) {
    return loadUser().then(function () {
      if (at <= userAt) return;
      var first = !learned;
      learned = true;
      userAt = at;
      if (u === user && !first) return persist();
      user = u;
      invalidateIndex();
      return persist();
    });
  }

  // The state is written in turn, each time the latest: two writes can
  // never land the older one last.
  function persist() {
    stateWrite = stateWrite.then(function () {
      var st = JSON.stringify({ user: user, at: userAt });
      return caches.open(STATE_CACHE).then(function (c) {
        return c.put(STATE_KEY, new Response(st, { headers: { "content-type": "application/json" } }));
      });
    }).catch(function () {});
    return stateWrite;
  }

  // A response from the network, to a request started at `at`: the person
  // it was made for.
  function noteUser(res, at) {
    var h = res && res.headers ? res.headers.get("x-pk-user") : null;
    if (h === null || h === undefined) return Promise.resolve();
    return setUser(h !== "anon" && USER_RE.test(h) ? h : null, at);
  }

  // ── what this person keeps ─────────────────────────────────────────────
  function cachesOf(kind) {
    return loadUser().then(function (u) {
      if (!u) return [];
      if (kind === SHELL) return activeShell(u).then(function (name) { return name ? [name] : []; });
      return caches.keys().then(function (names) {
        return names.filter(function (n) {
          return n.indexOf(PACK + u + ":") === 0;
        });
      });
    });
  }

  function invalidateIndex() {
    index = null;
    indexLoad = null;
  }

  function loadIndex() {
    if (index) return Promise.resolve(index);
    if (indexLoad) return indexLoad;
    var next = { files: new Set(), shell: new Set() };
    var loading = Promise.all([cachesOf(PACK), cachesOf(SHELL)]).then(function (r) {
      var jobs = [];
      r[0].forEach(function (name) {
        jobs.push(caches.open(name).then(function (c) { return c.keys(); }).then(function (reqs) {
          reqs.forEach(function (q) { next.files.add(bare(q.url)); });
        }));
      });
      r[1].forEach(function (name) {
        jobs.push(caches.open(name).then(function (c) { return c.keys(); }).then(function (reqs) {
          reqs.forEach(function (q) { next.shell.add(strip(q.url)); });
        }));
      });
      return Promise.all(jobs);
    }).catch(function () {}).then(function () {
      // A publication or account change can invalidate a pending read.
      if (indexLoad !== loading) return loadIndex();
      indexLoad = null;
      index = next;
      return next;
    });
    indexLoad = loading;
    return loading;
  }

  function fileKeyOf(url) {
    var u;
    try { u = new URL(url); } catch (_) { return null; }
    if (u.origin !== origin()) return null;
    var m = FILE_RE.exec(u.pathname);
    if (!m) return null;
    return { key: origin() + FILE_KEY + m[1].toLowerCase() + "/" + m[2], v: u.searchParams.get("v") };
  }

  function fromPacks(key) {
    return cachesOf(PACK).then(function (names) {
      return names.reduce(function (p, name) {
        return p.then(function (hit) {
          return hit || caches.open(name).then(function (c) { return c.match(key); });
        });
      }, Promise.resolve(null));
    });
  }

  function fromShell(url, ignoreSearch) {
    return cachesOf(SHELL).then(function (names) {
      if (!names.length) return null;
      return caches.open(names[0]).then(function (c) { return c.match(strip(url), { ignoreSearch: !!ignoreSearch }); });
    });
  }

  // Etcher's copy of this very URL, for the person signed in. A copy that
  // names a person (a page: the x-pk-user of the answer Etcher stored) is
  // theirs alone. One that names nobody (a script, a picture's tile) is
  // answered while someone is signed in; a page (`page`) must name them.
  function fromEtcher(url, page) {
    return loadUser().then(function (u) {
      if (!u) return null;
      return caches.open(ETCHER_CACHE).then(function (c) { return c.match(strip(url), { ignoreVary: true }); }, function () { return null; })
        .then(function (hit) {
          if (!hit) return null;
          var who = hit.headers.get("x-pk-user");
          if (who === null || who === undefined || who === "") return page ? null : hit;
          return who === u ? hit : null;
        });
    });
  }

  function withTimeout(promise) {
    return new Promise(function (resolve, reject) {
      var t = setTimeout(function () { reject(new Error("timeout")); }, NETWORK_WAIT_MS);
      promise.then(function (r) { clearTimeout(t); resolve(r); }, function (e) { clearTimeout(t); reject(e); });
    });
  }

  // A kept page says so, so the page can start without its LiveView.
  function marked(res, tag) {
    return res.text().then(function (html) {
      var meta = '<meta name="' + tag + '" content="1">';
      var out = /<head[^>]*>/i.test(html) ? html.replace(/<head[^>]*>/i, function (h) { return h + meta; }) : meta + html;
      var headers = new Headers(res.headers);
      headers.delete("content-length");
      return new Response(out, { status: 200, statusText: "OK", headers: headers });
    });
  }

  // ── answering ──────────────────────────────────────────────────────────
  function underPrefix(url) {
    try {
      var u = new URL(url);
      if (u.origin !== origin()) return false;
      var p = PREFIX === "/" ? "/" : PREFIX.replace(/\/$/, "") + "/";
      return u.pathname === PREFIX || u.pathname.indexOf(p) === 0;
    } catch (_) { return false; }
  }

  // The page kept under this path (this very URL first, then with any
  // query): the last download's, which shows what the query names itself.
  // Then Etcher's copy of this very URL, for a path nothing kept (a board):
  // an older copy must not win over a newer download. Null: nothing kept.
  function keptPage(url) {
    return fromShell(url, false).then(function (hit) {
      return hit || fromShell(url, true);
    }).then(function (hit) {
      if (hit) return marked(hit, "pk-offline-copy");
      return fromEtcher(url, true).then(function (e) { return e ? marked(e, "etcher-offline-copy") : null; });
    }).catch(function () { return null; });
  }

  // The network, and a kept copy if it fails or has not answered within
  // NETWORK_WAIT_MS. With nothing kept the network is waited for, however
  // long it takes: cutting it off would only turn a slow page into an error.
  function navigation(request) {
    var at = asked();
    var net = fetch(request).then(function (res) {
      return noteUser(res, at).then(function () { return res; });
    });
    return new Promise(function (resolve, reject) {
      var done = false;
      function finish(fn, v) { if (!done) { done = true; fn(v); } }
      var timer = setTimeout(function () {
        keptPage(request.url).then(function (hit) { if (hit) finish(resolve, hit); });
      }, NETWORK_WAIT_MS);
      net.then(function (res) {
        clearTimeout(timer);
        finish(resolve, res);
      }, function (err) {
        clearTimeout(timer);
        if (done) return;
        keptPage(request.url).then(function (hit) { if (hit) finish(resolve, hit); else finish(reject, err); });
      });
    });
  }

  // A download asks for this version exactly (PhoenixKitOffline.packs marks
  // its URL with pk_download=1, which the file route also reads: a header
  // would make a redirect to a bucket of another origin need a preflight).
  function download(request) {
    try { return new URL(request.url).searchParams.get("pk_download") === "1"; } catch (_) { return false; }
  }

  function file(request, f) {
    return fromPacks(f.key).then(function (hit) {
      if (hit && (!f.v || hit.headers.get("x-pk-v") === f.v)) return hit;
      // Another version: the network. A download takes that answer or none.
      if (download(request)) return fetch(request);
      return withTimeout(fetch(request)).catch(function (err) {
        if (hit) return hit;
        return fromEtcher(request.url, false).then(function (e) { if (e) return e; throw err; });
      });
    });
  }

  function shellFile(request) {
    return withTimeout(fetch(request)).catch(function (err) {
      return fromShell(request.url, false).then(function (hit) {
        if (hit) return hit;
        return fromEtcher(request.url, false).then(function (e) { if (e) return e; throw err; });
      });
    });
  }

  // A request nothing on this device holds, answered before the index was
  // read: the network with no time limit (a slow API call, or LiveView's
  // long-poll, which holds its GET open, must not be cut at
  // NETWORK_WAIT_MS), then Etcher's copy if the network fails.
  function passThrough(request) {
    return fetch(request).catch(function (err) {
      if (download(request)) throw err;
      return fromEtcher(request.url, false).then(function (e) { if (e) return e; throw err; });
    });
  }

  function sameOrigin(url) {
    try { return new URL(url).origin === origin(); } catch (_) { return false; }
  }

  // Answered here: Etcher's listener (after this one) leaves the event alone.
  function answer(event, promise) {
    event.__pkAnswered = true;
    event.respondWith(promise);
  }

  self.addEventListener("fetch", function (event) {
    var request = event.request;
    if (request.method !== "GET") return;
    if (request.mode === "navigate") {
      // Every page of this origin, the host's too: otherwise Etcher's
      // listener would answer its copy of a host page to anyone.
      if (!sameOrigin(request.url)) return;
      answer(event, navigation(request));
      return;
    }
    var f = fileKeyOf(request.url);
    // Decided at once. Until the index is read (the worker just woke, maybe
    // offline; or the person or what they keep just changed), every
    // same-origin request is ours, and once the index is read it gets the
    // same rule as later: what a download or a kept page holds is answered
    // as below, anything else goes to the network unbounded (passThrough),
    // then Etcher's copy. Once it is read, only what a download or a kept
    // page holds is ours; the rest goes on to Etcher (which keeps a viewer's
    // tiles as they load).
    if (!index) {
      var ready = loadIndex();
      // Of another origin, only what a kept page may need (the kit's assets
      // on a CDN): anything else is not ours.
      if (!sameOrigin(request.url) && !/^(script|style)$/.test(request.destination || "")) return;
      answer(event, ready.then(function (ix) {
        if (f) return ix.files.has(f.key) ? file(request, f) : passThrough(request);
        return ix.shell.has(strip(request.url)) ? shellFile(request) : passThrough(request);
      }));
      return;
    }
    if (f) {
      if (index.files.has(f.key)) answer(event, file(request, f));
      return;
    }
    if (index.shell.has(strip(request.url))) answer(event, shellFile(request));
  });

  // ── keeping a page ─────────────────────────────────────────────────────
  function webUrls(list) {
    var out = [];
    (Array.isArray(list) ? list : []).forEach(function (x) {
      try {
        var u = new URL(x);
        if (/^https?:$/.test(u.protocol) && out.indexOf(strip(u.href)) === -1) out.push(strip(u.href));
      } catch (_) {}
    });
    return out;
  }

  // One file a kept page needs, fetched fresh: { key, res, state }, state
  // true when it came, false when it did not. Of this origin with the
  // cookies, as the page asks for it. Of another origin (the kit's assets on
  // a CDN) with CORS, whose answer says whether it came. From an origin that
  // sends no CORS headers, what the page's own <script> gets: an opaque
  // answer that may be an error page, state "opaque", which the page is told
  // about (`unverified`), as its pack cannot be said to work offline.
  function fetchKept(x, signal) {
    var same = new URL(x).origin === origin();
    var got = function (res, state) { return { key: x, res: res, state: state }; };
    var req = new Request(x, same
      ? { credentials: "same-origin", cache: "no-cache", signal: signal }
      : { mode: "cors", credentials: "omit", cache: "no-cache", signal: signal });
    return fetch(req).then(function (r) {
      return r && r.ok ? got(r, true) : got(null, false);
    }, function () {
      if (same) return got(null, false);
      return fetch(new Request(x, { mode: "no-cors", credentials: "omit", cache: "no-cache", signal: signal })).then(function (r) {
        return r && r.type === "opaque" ? got(r, "opaque") : got(null, false);
      }, function () { return got(null, false); });
    });
  }

  // Each account has two slots. Only the pointer in pk-sw-state makes a
  // slot visible. A worker killed during cache.put leaves the other slot
  // active. A missing pointer on upgrade selects the original shell.
  function slotKey(u) { return "/__pk_shell_slot__/" + u; }

  async function activeShell(u) {
    var state = await caches.open(STATE_CACHE);
    var slot = await state.match(slotKey(u));
    var base = SHELL + u;
    if (slot) return (await slot.text()) === "1" ? base + ":1" : base;
    return (await caches.keys()).indexOf(base) === -1 ? null : base;
  }

  // Fetches can overlap. Serialize only publication, so two tabs cannot
  // stage into the same slot or lose another path committed in between.
  var publishing = Promise.resolve();
  function publish(u, required, optional) {
    var job = publishing.then(async function () {
      if (user !== u) throw new Error("account changed");
      var state = await caches.open(STATE_CACHE);
      var base = SHELL + u;
      var current = await activeShell(u);
      var next = current === base ? base + ":1" : base;
      // The first save must also hide a partially written base on restart.
      if (!current) await state.put(slotKey(u), new Response("1"));
      await caches.delete(next);
      var stage = await caches.open(next);
      var refresh = new Set(optional);
      try {
        // Keep the other pages and their assets. A body can fail long
        // after fetch returned 200. cache.put consumes the complete body.
        var replaced = new Set(required.map(function (g) { return g.key; }));
        if (current) {
          var previous = await caches.open(current);
          var keys = await previous.keys();
          for (var key of keys) {
            if (replaced.has(key.url)) continue;
            var saved = await previous.match(key);
            // An optional script here can be essential to another saved
            // path. Protect unmarked legacy entries too, except opaque
            // responses, which were never accepted as required assets.
            if (!key.headers.has("x-pk-optional") && saved.type !== "opaque") refresh.delete(key.url);
            await stage.put(key, saved);
          }
        }
        for (var g of required) {
          refresh.delete(g.key);
          await stage.put(g.key, g.res);
        }
        if (user !== u) throw new Error("account changed");
        await state.put(slotKey(u), new Response(next === base ? "0" : "1"));
      } catch (err) {
        await caches.delete(next);
        throw err;
      }
      invalidateIndex();
      return { cache: stage, optional: Array.from(refresh) };
    });
    publishing = job.catch(function () {});
    return job;
  }

  // Optional third-party files can take arbitrarily long. Reply before
  // starting them and bound the fetch (including the body). A checked answer
  // replaces a previous optional copy, including an unchecked one. An
  // opaque one is kept only where nothing is kept under its address.
  async function keepOptional(cache, urls) {
    if (!urls.length) return;
    var controller = new AbortController();
    var timer = setTimeout(function () { controller.abort(); }, NETWORK_WAIT_MS);
    try {
      await Promise.all(urls.map(async function (url) {
        try {
          var g = await fetchKept(url, controller.signal);
          if (g.state === "opaque" && await cache.match(url)) return;
          if (g.state) {
            // Mark only the stored request. This header never goes to the
            // network and survives copying the entry to the next slot.
            var key = new Request(url, { headers: { "x-pk-optional": "1" } });
            await cache.put(key, g.res);
            invalidateIndex();
          }
        } catch (_) {}
      }));
    } finally { clearTimeout(timer); }
  }

  // ViewerLibraries.facts_js writes a single object of {key: {file: …}}.
  // Compare only libraries the tab is keeping. Allow unquoted keys from
  // host minifiers and never execute script text in the worker.
  function factsMatch(text, files) {
    var facts = /\bPHOENIX_KIT_LIBS\s*=\s*\{((?:[^{}]|\{[^{}]*\})*)\}/.exec(text);
    if (!facts || !files) return true;
    var names = new Map(), entry;
    var re = /["']?([\w-]+)["']?\s*:\s*\{\s*["']?file["']?\s*:\s*["']([^"']+)["']/g;
    while ((entry = re.exec(facts[1]))) names.set(entry[1], entry[2]);
    return Object.keys(files).every(function (k) { return names.get(k) === files[k]; });
  }

  // Worker globals have no DOMParser. Track only elements that change
  // how their children are parsed. HTML can resume inside SVG or MathML,
  // and a foreignObject can itself contain a new SVG.
  function childNamespace(ns, kind, attrs) {
    if (ns === "html" && (kind === "svg" || kind === "math")) return kind;
    if (ns === "svg" && /^(foreignobject|desc|title)$/.test(kind)) return "html";
    if (ns === "math" && /^(mi|mo|mn|ms|mtext)$/.test(kind)) return "html";
    if (ns === "math" && kind === "annotation-xml" &&
        /^(text\/html|application\/xhtml\+xml)$/i.test(tagAttributes(attrs).encoding)) return "html";
    return ns;
  }

  // Read whole attributes so an example inside a quoted value is not
  // mistaken for a script URL. The first occurrence wins, as in HTML.
  function tagAttributes(text) {
    var attrs = Object.create(null), m;
    var re = /([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g;
    while ((m = re.exec(text))) {
      var name = m[1].toLowerCase();
      if (!(name in attrs)) attrs[name] = m[2] || m[3] || m[4] || "";
    }
    return attrs;
  }

  // The HTML start tags that end SVG or MathML content (the HTML standard,
  // "rules for parsing tokens in foreign content"; font only with color,
  // face or size).
  var BREAKOUT = /^(b|big|blockquote|body|br|center|code|dd|div|dl|dt|em|embed|h[1-6]|head|hr|i|img|li|listing|menu|meta|nobr|ol|p|pre|ruby|s|small|span|strong|strike|sub|sup|table|tt|u|ul|var)$/;
  var VOID_HTML = /^(area|base|br|col|embed|hr|img|input|link|meta|param|source|track|wbr)$/;

  // Compare the open tab's asset list with the page we are about to
  // publish. Ignore comments, nested templates and raw text.
  function pageMatches(html, page, urls, data) {
    var assets = new Set(urls);
    var origins = new Set(data.kitOrigins || []);
    var tags = /<!--[\s\S]*?-->|<!\[CDATA\[|<(\/?)([a-z][^\s/>]*)(?=[\s/>])((?:"[^"]*"|'[^']*'|[^'">])*)>/gi;
    var m, depth = 0, ns = "html", stack = [];
    while ((m = tags.exec(html))) {
      // CDATA depends on the enclosing element, not the namespace of
      // the next tag. A foreignObject can contain CDATA directly, but
      // inside an HTML child the declaration ends at the first ">".
      if (m[0] === "<![CDATA[") {
        var foreign = stack.length && (ns !== "html" || !stack[stack.length - 1].htmlDepth);
        var delimiter = foreign ? "]]>" : ">";
        var endText = html.indexOf(delimiter, tags.lastIndex);
        if (endText === -1) break;
        tags.lastIndex = endText + delimiter.length;
        continue;
      }
      if (!m[2]) continue;
      var kind = m[2].toLowerCase(), attrs = m[3];
      // An HTML element inside SVG or MathML (outside an integration point)
      // ends the foreign content, as the browser's parser does: what follows
      // is HTML again, and the stray </svg> later is ignored.
      if (ns !== "html" && (m[1] ? /^(br|p)$/.test(kind) : BREAKOUT.test(kind) ||
          (kind === "font" && /^(color|face|size)$/m.test(Object.keys(tagAttributes(attrs)).join("\n"))))) {
        while (ns !== "html" && stack.length) ns = stack.pop().ns;
        if (m[1]) continue;
      }
      var frame = stack[stack.length - 1];
      if (m[1]) {
        if (frame && frame.kind === kind) ns = stack.pop().ns;
        else if (kind === "template" && ns === "html" && depth) depth--;
        else if (ns === "html" && frame && frame.htmlDepth && !VOID_HTML.test(kind)) frame.htmlDepth--;
        continue;
      }
      var child = childNamespace(ns, kind, attrs);
      // A nested SVG also needs a frame so its end cannot close the outer one.
      if (child !== ns || kind === "svg" || kind === "math") {
        if (!/\/\s*$/.test(attrs)) {
          stack.push({ kind: kind, ns: ns, htmlDepth: 0 });
          ns = child;
        }
        continue;
      }
      if (ns === "html" && kind === "template") { depth++; continue; }
      if (ns === "html" && /^(script|noscript|style|textarea|title|iframe|xmp|noembed|noframes)$/.test(kind)) {
        var end = new RegExp("</" + kind + "(?=[\\s/>])[^>]*>", "ig");
        end.lastIndex = tags.lastIndex;
        var close = end.exec(html);
        if (close) {
          if (!depth && kind === "script" && !factsMatch(html.slice(tags.lastIndex, close.index), data.files)) return false;
          tags.lastIndex = end.lastIndex;
        }
      } else if (ns === "html" && frame && !VOID_HTML.test(kind)) {
        frame.htmlDepth++;
      }
      if (depth || !/^(script|link|base)$/.test(kind)) continue;
      var attr = tagAttributes(attrs);
      var marked = "data-pk-offline-required" in attr;
      if (kind === "link" && !marked && !/^stylesheet$/i.test(attr.rel)) continue;
      var src;
      if (ns === "svg" && kind === "script") src = "href" in attr ? attr.href : attr["xlink:href"];
      else if (ns === "html") src = kind === "script" ? attr.src : attr.href;
      else continue;
      if (!src) continue;
      var url = new URL(src.replace(/&amp;/gi, "&"), page);
      if (kind === "base") { page = url.href; continue; }
      if (!/^https?:$/.test(url.protocol)) continue;
      if (marked || url.origin === origin() || origins.has(url.origin) ||
          /\/phoenix_kit(?:_modules|_admin)?(?:-[0-9a-f]{32})?\.js$/.test(url.pathname)) {
        if (!assets.has(strip(url.href))) return false;
      }
    }
    return true;
  }

  async function keepShell(data) {
    var at = asked();
    var page = data.page && underPrefix(data.page);
    var res;
    if (page) {
      res = await fetch(new Request(data.page, { credentials: "same-origin", cache: "no-cache" }));
      await noteUser(res, at);
    }
    var u = await loadUser();
    if (!u) return { kept: 0, failed: 0, reason: "signed_out" };
    var urls = webUrls(data.urls);
    if (res) {
      if (!res.ok || res.headers.get("x-pk-user") !== u) return { kept: 0, failed: 1 };
      if (!pageMatches(await res.clone().text(), res.url || data.page, urls, data)) {
        return { kept: 0, failed: 1, reason: "reload" };
      }
    }
    var need = await Promise.all(urls.map(function (url) { return fetchKept(url); }));
    var failed = need.filter(function (g) { return !g.state; }).length;
    var unverified = need.filter(function (g) { return g.state === "opaque"; }).length;
    if (failed || unverified) return { kept: 0, failed: failed, unverified: unverified };
    for (var asset of need) {
      if (/\/phoenix_kit_modules(?:-[0-9a-f]{32})?\.js$/.test(new URL(asset.key).pathname) &&
          !factsMatch(await asset.res.clone().text(), data.files)) {
        return { kept: 0, failed: 1, reason: "reload" };
      }
    }
    if (res) need.push({ key: bare(data.page), res: res });
    var saved = await publish(u, need, webUrls(data.optional));
    await loadIndex();
    return { kept: need.length, failed: 0, cache: saved.cache, optional: saved.optional };
  }

  // Etcher is asked to keep a page (its own listener, after this one, does
  // it). A worker that has not yet seen any page (registered a moment ago:
  // the page was loaded before it controlled anything) reads that page too,
  // so it learns the person whose copy Etcher keeps and answers it offline.
  function learnFrom(page) {
    return loadUser().then(function () {
      if (learned || typeof page !== "string" || !sameOrigin(page)) return null;
      var at = asked();
      return fetch(new Request(page, { credentials: "same-origin" })).then(function (res) {
        return noteUser(res, at);
      }, function () {});
    });
  }

  self.addEventListener("message", function (event) {
    var data = event.data || {};
    var reply = function (msg) { if (event.source && event.source.postMessage) event.source.postMessage(msg); };
    if (data.type === "etcher-offline:keep") {
      event.waitUntil(learnFrom(data.page));
    } else if (data.type === "pk-offline:shell") {
      event.waitUntil(keepShell(data).catch(function () {
        return { kept: 0, failed: 1 };
      }).then(function (r) {
        reply({ type: "pk-offline:shell-kept", requestId: data.requestId, page: data.page,
          kept: r.kept, failed: r.failed, unverified: r.unverified || 0, reason: r.reason || null });
        if (r.cache) return keepOptional(r.cache, r.optional);
      }));
    } else if (data.type === "pk-offline:packs-changed") {
      invalidateIndex();
      event.waitUntil(loadIndex().then(function () { reply({ type: "pk-offline:packs-ready" }); }));
    } else if (data.type === "pk-offline:whoami") {
      event.waitUntil(loadUser().then(function (u) { reply({ type: "pk-offline:you", user: u }); }));
    }
  });

  self.addEventListener("activate", function (event) {
    event.waitUntil(loadIndex());
  });
})();
