"use strict";

// Run from the repo root after MIX_ENV=test mix compile. See CODEX_REVIEW.md.
// Pass v3.13.0 to swap just the two assets. The worker wrapper and Etcher
// dependency are identical in v3.13.0 and d2b1b31c7.
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { readFileSync } = require("node:fs");
const http = require("node:http");
const { chromium } = require("playwright-core");

const ref = process.argv[2];
const file = name => "priv/static/assets/phoenix_kit" + name + ".js";
const asset = name => ref
  ? execFileSync("git", ["show", ref + ":" + file(name)], { encoding: "utf8" })
  : readFileSync(file(name), "utf8");
const bundle = asset("");
const core = readFileSync(file("_offline_sw"), "utf8");
const compiled = execFileSync("mix", ["run", "--no-start", "--no-compile", "-e",
  'Application.put_env(:phoenix_kit, :url_prefix, "/kit"); IO.write(PhoenixKit.Offline.worker_script())'
], { env: { ...process.env, MIX_ENV: "test" }, encoding: "utf8", maxBuffer: 4194304 });
assert.ok(compiled.includes(core), "Recompile the test worker first");
const worker = compiled.replace(core, () => asset("_offline_sw"));

let version;
const script = () => `<script src="/build-${version}.js"></script>`;
const style = rel => `<link rel="${rel}" as="style" href="/build-${version}.css">`;
const cases = {
  closed: () => `<noscript><p>Enable JS</p></noscript>${script()}`,
  paragraph: () => `<noscript><p>Enable JS</noscript>${script()}`,
  comment: () => `<noscript><!--</noscript>${script()}<!-- -->`,
  svg: () => `<svg><noscript><script href="/build-${version}.js"></script></noscript></svg>`,
  movedBase: () => version === 1
    ? '<base href="/sub/"><script src="build.js"></script>'
    : '<script src="build.js"></script><base href="/sub/">',
  css: () => style("stylesheet"),
  whitespace: () => style("stylesheet "),
  multiple: () => style("preload stylesheet")
};

const server = http.createServer((req, res) => {
  const url = req.url;
  res.setHeader("Cache-Control", "no-store");
  if (url.endsWith(".js")) {
    res.setHeader("Content-Type", "application/javascript");
    if (url === "/kit/sw.js") {
      res.setHeader("Service-Worker-Allowed", "/");
      return res.end(worker);
    }
    return res.end(url === "/phoenix_kit.js" ? bundle : "window.build = " + JSON.stringify(url));
  }
  if (url.endsWith(".css")) {
    res.setHeader("Content-Type", "text/css");
    return res.end(`body { --build: ${url} }`);
  }
  const name = url.slice(5);
  if (!Object.hasOwn(cases, name)) return res.writeHead(404).end();
  res.writeHead(200, { "Content-Type": "text/html", "x-pk-user": "alice" });
  res.end(`<!doctype html><head>${name === "movedBase" ? cases[name]() : ""}</head><body>
    <div data-pk-offline data-pk-offline-user="alice" data-pk-offline-sw="/kit/sw.js"></div>
    <script src="/phoenix_kit.js"></script>${name === "movedBase" ? "" : cases[name]()}</body>`);
});

function build(page) {
  return page.evaluate(() => window.build || getComputedStyle(document.body).getPropertyValue("--build").trim());
}

async function check(browser, name) {
  const context = await browser.newContext();
  try {
    version = 1;
    const url = "http://127.0.0.1:" + server.address().port + "/kit/" + name;
    const page = await context.newPage();
    await page.goto(url);
    const save = () => page.evaluate(() => window.PhoenixKitOffline.worker.keepPage([]));
    const first = await build(page);
    assert.ok(first && (await save()).kept >= 3, "initial load and save");

    version = 2;
    const second = await save();
    const online = await browser.newPage();
    await online.goto(url);
    const next = await build(online);
    await online.close();
    assert.ok(next && next !== first, "a fresh browser loaded the new build");

    await context.setOffline(true);
    await page.reload({ timeout: 8000 });
    assert.ok(await page.locator('meta[name="pk-offline-copy"]').count(), "served offline");
    const offline = await build(page);
    console.log(name, { first, next, reason: second.reason, kept: second.kept, offline });
    assert.equal(second.reason, "reload");
    assert.equal(offline, first);
  } finally {
    await context.close();
  }
}

async function run() {
  const browser = await chromium.launch({ executablePath: process.env.CHROME });
  try {
    await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
    console.log(ref || "working tree", browser.version());
    for (const name of Object.keys(cases)) {
      try {
        await check(browser, name);
      } catch (error) {
        console.error("FAIL", name, error.message);
        process.exitCode = 1;
      }
    }
  } finally {
    server.close();
    await browser.close();
  }
}

run().catch(error => { console.error(error); process.exitCode = 1; });
