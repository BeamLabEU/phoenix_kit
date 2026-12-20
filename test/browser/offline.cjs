"use strict";

// mix test.browser runs the generated worker and the public bundle on
// loopback. Install the release-only tools as described in CONTRIBUTING.md.
const { chromium } = require("playwright-core");
const { execFileSync } = require("node:child_process");
const { readFileSync } = require("node:fs");
const http = require("node:http");
const assert = require("node:assert/strict");

const worker = execFileSync("mix", ["run", "--no-start", "--no-compile", "-e",
  'Application.put_env(:phoenix_kit, :url_prefix, "/kit"); IO.write(PhoenixKit.Offline.worker_script())'
], { env: { ...process.env, MIX_ENV: "test" }, encoding: "utf8", maxBuffer: 4 * 1024 * 1024 });
assert.match(worker, /^self.__PK_PREFIX__ = "\/kit";/);
const bundle = readFileSync("priv/static/assets/phoenix_kit.js");
let version, cdn, probes;

// Markup that the 3.13.0 scanner had to special-case, and some it never saw.
function markup() {
  const url = `/build-${version}.js`;
  const script = `<script src="${url}"></script>`;
  const stable = '<script src="/build-1.js"></script>';
  const css = rel => ({
    body: `<link rel="${rel}" ${rel.includes("preload") ? 'as="style"' : ""} href="/build-${version}.css">`,
    expected: "/build-1.css"
  });
  const probe = '<img src="/probe.gif"><pk-probe></pk-probe><script>window.probe = true</script>';
  return {
    closedParagraph: `<noscript><p>Enable JS</p></noscript>${script}`,
    openParagraph: `<noscript><p>Enable JS</noscript>${script}`,
    openComment: `<noscript><!--</noscript>${script}<!-- -->`,
    svgNoscript: `<svg><noscript><script href="${url}"></script></noscript></svg>`,
    movedBase: {
      head: version === 1 ? '<base href="/sub/"><script src="build.js"></script>'
                          : '<script src="build.js"></script><base href="/sub/">',
      body: "", expected: "/sub/build.js"
    },
    cssOnly: css("stylesheet"),
    whitespace: css("stylesheet "),
    multiple: css("preload StyleSheet"),
    // An SVG-namespace <link> loads nothing; counting it made the page
    // unsavable whenever its URL does not answer.
    svgLink: `<svg><link rel="stylesheet" href="/kit/missing"></link></svg>${script}`,
    buildChanged: { body: stable, build: "v" + version },
    buildAdded: { body: stable, build: version === 1 ? null : "v2" },
    buildRemoved: { body: stable, build: version === 1 ? "v1" : null },
    sameBuildNewScript: { body: script, build: "v1" },
    inert: version === 1 ? stable : `<noscript>disabled</noscript><template></template>${probe}${script}`,
    strayEnd: version === 1 ? stable : `<noscript>disabled</noscript></TEMPLATE ></template/>${probe}${script}`,
    excessiveDepth: version === 1 ? stable : `<noscript></noscript>${"</template>".repeat(512)}${probe}${stable}`,
    plain: script,
    comment: `<!-- <script src="/fake.js"></script> -->${script}`,
    noscript: `<noscript><link rel="stylesheet" href="/nojs.css"><script src="/fake.js"></script></noscript>${script}`,
    template: `<template><script src="/fake.js"></script></template>${script}`,
    nestedTemplate: `<template><template><script src="/fake.js"></script></template><script src="/fake2.js"></script></template>${script}`,
    textarea: `<textarea><script src="/fake.js"></script></textarea>${script}`,
    title: `<svg><title/></svg>${script}<svg><title>later</title></svg>`,
    math: `<math><title/></math>${script}<svg><title>later</title></svg>`,
    href: `<svg><script href="${url}"></script></svg>`,
    xlink: `<svg><script xlink:href="${url}"></script></svg>`,
    extensionless: `<svg><script href="/icon-${version}"></script></svg>`,
    precedence: `<svg><script xlink:href="/fallback.js" href="${url}"></script></svg>`,
    nested: `<svg><svg><title>inner</title></svg><script href="${url}"></script></svg>`,
    foreignObject: `<svg><foreignObject><textarea><script src="/fake.js"></script></textarea></foreignObject></svg>${script}`,
    div: `<svg><div>x</div>${script}</svg>`,
    fontColor: `<svg><font color="red">x</font>${script}</svg>`,
    plainFont: `<svg><font><script href="${url}"></script></font></svg>`,
    closeP: `<svg></p>${script}</svg>`,
    mathDiv: `<math><div>x</div>${script}</math>`,
    cdataStyle: `<svg><style><![CDATA[/* <div> */]]></style><script href="${url}"></script></svg>`,
    cdataScript: `<svg><script><![CDATA[const example = '<script href="/unused.js">';]]></script><script href="${url}"></script></svg>`,
    cdataTitle: `<svg><title><![CDATA[<script src="/fake.js">]]></title><script href="${url}"></script></svg>`,
    cdataMath: `<math><mtext><![CDATA[<script src="/fake.js">]]></mtext></math>${script}`,
    htmlChild: `<svg><foreignObject><p><![CDATA[ignore>${script}]]></p></foreignObject></svg>`,
    html: `<script href="/ignored.js" src="${url}"></script>`,
    stray: `<script href="/ignored.js"></script>${script}`,
    unquoted: `<script src=/build-${version}.js></script>`,
    upper: `<SCRIPT SRC="${url}"></SCRIPT>`,
    base: `<base href="/sub/"><script src="../build-${version}.js"></script>`,
    twoBases: `<base href="/sub/"><base href="/other/"><script src="../build-${version}.js"></script>`,
    svgBase: `<svg><base href="/a/b/"></base></svg><script src="../build-${version}.js"></script>`,
    // In <head>, an <img> ends a <noscript> when scripting is off (DOMParser),
    // so the stylesheet and script after it would count; a live page with
    // scripting on reads the whole <noscript> as text.
    headNoscript: { head: `<noscript><img src="/px.gif"><link rel="stylesheet" href="/nojs-${version}.css"><script src="/nojs-${version}.js"></script></noscript>`, body: script },
    marked: `<svg><script data-pk-offline-required href="${cdn}/widget-${version}"></script></svg>`,
    // What the 3.13.0 scanner did not model. HEEx writes ' as &#39;.
    entity: { body: `<script src="/build-${version}.js?x=a&#39;b"></script>`, expected: "/build-1.js?x=a%27b" },
    scriptEscape: `<script><!--<script></script><script src="/fake.js"></script>--></script>${script}`,
    plaintext: `${script}<plaintext><script src="/fake.js"></script>`
  };
}

function script(res, text) {
  res.setHeader("Content-Type", "application/javascript");
  res.setHeader("Cache-Control", "no-store");
  res.end(text);
}

const assets = http.createServer((req, res) => {
  res.setHeader("Access-Control-Allow-Origin", "*");
  script(res, "window.loaded = " + JSON.stringify(req.url));
});
const app = http.createServer((req, res) => {
  if (req.url === "/kit/sw.js") {
    res.setHeader("Service-Worker-Allowed", "/");
    return script(res, worker);
  }
  if (req.url === "/phoenix_kit.js") return script(res, bundle);
  if (req.url === "/probe.gif") probes++;
  if (req.url.endsWith(".gif")) return res.end("");
  if (req.url.endsWith(".css")) {
    res.writeHead(200, { "Content-Type": "text/css", "Cache-Control": "no-store" });
    return res.end(`body { --build: ${req.url} }`);
  }
  if (req.url === "/kit/build.js" || !req.url.startsWith("/kit/")) return script(res, "window.loaded = " + JSON.stringify(req.url));
  const m = markup()[req.url.slice(5)];
  if (!m) return res.writeHead(404).end();
  if (m.build) res.setHeader("x-pk-build", m.build);
  res.writeHead(200, { "Content-Type": "text/html", "Cache-Control": "no-store", "x-pk-user": "alice" });
  const attr = m.build ? `data-pk-offline-build="${m.build}"` : "";
  res.end(`<!doctype html><html><head>${m.head || ""}</head><body>
    <div data-pk-offline data-pk-offline-user="alice" data-pk-offline-sw="/kit/sw.js" ${attr}></div>
    <script src="/phoenix_kit.js"></script>${m.body ?? m}</body></html>`);
});

function listen(server) {
  return new Promise(resolve => server.listen(0, "127.0.0.1",
    () => resolve("http://127.0.0.1:" + server.address().port)));
}

async function check(browser, base, name) {
  const context = await browser.newContext();
  try {
    version = 1;
    probes = 0;
    const page = await context.newPage();
    await page.addInitScript(() => customElements.define("pk-probe", class extends HTMLElement {
      constructor() { super(); window.probe = true; }
    }));
    await page.goto(base + "/kit/" + name);
    const expected = markup()[name].expected ||
      (name === "extensionless" ? "/icon-1" : name === "marked" ? "/widget-1" : "/build-1.js");
    const loaded = () => page.evaluate(() =>
      window.loaded || getComputedStyle(document.body).getPropertyValue("--build").trim());
    assert.equal(await loaded(), expected, "online asset");
    const save = () => page.evaluate(() => window.PhoenixKitOffline.worker.keepPage([]));
    const first = await save();
    // Page, public bundle and fixture script; more when Chromium's preload
    // scanner guessed a URL too (it reads an SVG <base> as a base: svgBase).
    assert.ok(first.kept >= 3 && !first.failed && !first.reason, "kept: " + JSON.stringify(first));
    version = 2;
    if (name === "buildChanged") {
      // A reconnect can replace the marker while the old bundle is running.
      await page.evaluate(() => document.querySelector("[data-pk-offline]").dataset.pkOfflineBuild = "v2");
    }
    const second = await save();
    assert.deepEqual([second.reason, second.kept], ["reload", 0], "stale tab");
    assert.equal(await page.evaluate(() => !!window.probe), false, "inert scripts and custom elements");
    assert.equal(probes, 0, "no image fetched while checking");
    await context.setOffline(true);
    await page.reload({ timeout: 8000 });
    assert.equal(await page.locator('meta[name="pk-offline-copy"]').count(), 1);
    assert.equal(await loaded(), expected, "original asset offline");
    // A real reload should make the next download usable with no connection.
    if (name === "movedBase" || name === "buildChanged") {
      await context.setOffline(false);
      await page.reload();
      const current = name === "movedBase" ? "/kit/build.js" : expected;
      assert.equal(await loaded(), current);
      assert.ok((await save()).kept >= 3, "new tab can save");
      await context.setOffline(true);
      await page.reload({ timeout: 8000 });
      assert.equal(await loaded(), current, "new asset offline");
    }
  } finally {
    await context.close();
  }
}

async function run() {
  const browser = await chromium.launch({ executablePath: process.env.CHROME });
  try {
    cdn = await listen(assets);
    const base = await listen(app);
    console.log("Chromium", browser.version());
    for (const name of Object.keys(markup())) {
      try {
        await check(browser, base, name);
        console.log("PASS", name);
      } catch (error) {
        process.exitCode = 1;
        console.error("FAIL", name, error);
      }
    }
  } finally {
    await browser.close();
    app.close();
    assets.close();
  }
}

run().catch(error => { console.error(error); process.exitCode = 1; });
