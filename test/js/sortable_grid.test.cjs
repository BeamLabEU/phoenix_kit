"use strict";

// The legacy sortable grid loads SortableJS through phoenix_kit.js. A failed
// load is retried by a later mount, which also runs callbacks still queued.
// These tests mount the shipped hook and stand in for the loader.
//
//   node --test test/js/sortable_grid.test.cjs

const test = require("node:test");
const assert = require("node:assert/strict");
const { createEnv, makeHook } = require("./support/pk_env.cjs");

const settle = () => new Promise((r) => setTimeout(r, 150));

function grid(env) {
  const el = env.makeEl("div");
  el.isConnected = true;
  el.dataset.sortableEvent = "reorder_items";
  return el;
}

function hook(env, el) {
  return makeHook(env.window.SortableGridHook, el);
}

test("a load that arrives after a hook was destroyed inits only the hook still on the page", async () => {
  const env = createEnv();
  env.load("phoenix_kit.js");
  const created = [];
  let finish;
  env.window.PhoenixKitLibraries.loadVendored = () =>
    new Promise((resolve) => {
      finish = () => {
        env.window.Sortable = {
          create(el) {
            created.push(el);
            return { destroy() {} };
          },
        };
        resolve();
      };
    });
  env.load("phoenix_kit_sortable.js");

  const gone = grid(env);
  const live = grid(env);
  const deadHook = hook(env, gone);
  deadHook.mounted();
  hook(env, live).mounted();
  deadHook.destroyed();
  gone.isConnected = false;

  finish();
  await settle();
  assert.deepEqual(created, [live]);
});

test("one grid failing to init does not stop the other", async () => {
  const env = createEnv();
  env.load("phoenix_kit.js");
  const created = [];
  env.window.PhoenixKitLibraries.loadVendored = () => {
    env.window.Sortable = {
      create(el) {
        if (el === first) throw new Error("boom");
        created.push(el);
        return { destroy() {} };
      },
    };
    return Promise.resolve();
  };
  env.load("phoenix_kit_sortable.js");

  const first = grid(env);
  const second = grid(env);
  hook(env, first).mounted();
  hook(env, second).mounted();
  await settle();

  assert.deepEqual(created, [second]);
  assert.ok(env.errors.some((line) => line.includes("[PhoenixKitSortable]") && line.includes("boom")));
});

test("with no loader the queue is dropped, and a later mount does not replay it", async () => {
  const env = createEnv();
  env.load("phoenix_kit_sortable.js");
  const created = [];

  const early = grid(env);
  hook(env, early).mounted();
  assert.ok(env.errors.some((line) => line.includes("phoenix_kit.js is not on this page")));

  env.window.PhoenixKitLibraries = {
    loadVendored() {
      env.window.Sortable = {
        create(el) {
          created.push(el);
          return { destroy() {} };
        },
      };
      return Promise.resolve();
    },
  };
  const later = grid(env);
  hook(env, later).mounted();
  await settle();
  assert.deepEqual(created, [later]);
});

test("grids waiting after a failed load recover when another component supplies Sortable", async () => {
  const env = createEnv();
  env.load("phoenix_kit.js");
  env.window.PhoenixKitLibraries.loadVendored = () => Promise.reject(new Error("offline"));
  env.load("phoenix_kit_sortable.js");

  const first = grid(env);
  hook(env, first).mounted();
  await new Promise((resolve) => setImmediate(resolve));

  const created = [];
  env.window.Sortable = {
    create(el) {
      created.push(el);
      return { destroy() {} };
    },
  };
  const later = grid(env);
  hook(env, later).mounted();
  await settle();
  assert.deepEqual(created, [first, later]);
});
