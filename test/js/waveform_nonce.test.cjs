"use strict";

// WaveSurfer renders into a shadow root and puts its own <style> there, which
// `style-src 'nonce-…'` drops unless the library is given the page's style
// nonce (`cspNonce`). These tests run both shipped bundles and mount the
// `WaveformPlayer` hook with a stand-in for the library.
//
//   node --test test/js/waveform_nonce.test.cjs

const test = require("node:test");
const assert = require("node:assert/strict");
const { createEnv, makeHook } = require("./support/pk_env.cjs");

const tick = () => new Promise((r) => setTimeout(r, 0));

// Mounts the hook and returns the options it called `WaveSurfer.create` with.
async function createdWith({ scriptNonce, pageStyles, withoutGetter } = {}) {
  const env = createEnv();
  env.load("phoenix_kit.js", { nonce: scriptNonce });
  if (pageStyles) {
    env.document.getElementsByTagName = (tag) => (tag === "style" ? pageStyles : []);
  }

  const calls = [];
  const WaveSurfer = {
    create(options) {
      calls.push(options);
      return { on() {}, destroy() {}, playPause() {} };
    },
  };
  // The admin file captures the loader as it evaluates, so the stand-in goes in
  // before it. The real one uses import(), which a vm context cannot run.
  env.window.PhoenixKitInternals.loadVendored = () => Promise.resolve({ default: WaveSurfer });
  // A phoenix_kit.js from before the admin bundle could ask for the nonce.
  if (withoutGetter) delete env.window.PhoenixKitInternals.styleNonce;
  env.load("phoenix_kit_admin.js");

  const parts = {
    "[data-waveform]": env.makeEl("div"),
    "[data-waveform-audio]": env.makeEl("audio"),
  };
  const el = env.makeEl("div");
  el.querySelector = (selector) => parts[selector] || null;

  makeHook(env.window.PhoenixKitAdminHooks.WaveformPlayer, el).mounted();
  await tick();

  assert.equal(calls.length, 1, "WaveSurfer.create was not called once");
  return calls[0];
}

test("WaveSurfer is given the page's style nonce for its shadow-root <style>", async () => {
  const options = await createdWith({ scriptNonce: "page-nonce" });
  assert.equal(options.cspNonce, "page-nonce");
});

test("a style nonce on the page wins over the nonce of the script that loaded the kit", async () => {
  const options = await createdWith({ scriptNonce: "script-only", pageStyles: [{ nonce: "style-only" }] });
  assert.equal(options.cspNonce, "style-only");
});

test("a page without a nonce passes no cspNonce at all", async () => {
  const options = await createdWith();
  assert.ok(!("cspNonce" in options));
});

test("a phoenix_kit.js without the getter passes no cspNonce and does not break the hook", async () => {
  const options = await createdWith({ scriptNonce: "page-nonce", withoutGetter: true });
  assert.ok(!("cspNonce" in options));
});
