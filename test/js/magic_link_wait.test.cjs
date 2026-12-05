"use strict";

// The MagicLinkWait hook in priv/static/assets/phoenix_kit.js: the magic-link
// page's waiting notice reloads the page once when its LiveView reconnects, so
// a tab that was away when the link was used picks up the session cookie with
// a full page load.
//
// Run: mix test.js

const test = require("node:test");
const assert = require("node:assert/strict");
const { createEnv } = require("./support/pk_env.cjs");

function hookOn(env) {
  let reloads = 0;
  env.window.location.reload = () => {
    reloads += 1;
  };
  const hook = Object.create(env.window.PhoenixKitHooks.MagicLinkWait);
  hook.el = {};
  return { hook, reloads: () => reloads };
}

test("is a public hook (the magic-link page is not an admin page)", () => {
  const env = createEnv();
  env.load("phoenix_kit.js");
  const MagicLinkWait = env.window.PhoenixKitHooks.MagicLinkWait;
  assert.ok(MagicLinkWait);
  assert.ok(!MagicLinkWait.__pkAdminStub);
});

test("mounting and updating never reload; a reconnect reloads once", () => {
  const env = createEnv();
  env.load("phoenix_kit.js");
  const { hook, reloads } = hookOn(env);
  if (hook.mounted) hook.mounted();
  if (hook.updated) hook.updated();
  if (hook.disconnected) hook.disconnected();
  assert.equal(reloads(), 0);
  hook.reconnected();
  assert.equal(reloads(), 1);
  hook.reconnected();
  assert.equal(reloads(), 1, "a second reconnect while the reload is under way does nothing");
});
