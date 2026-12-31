// ============================================================================
// UploadManager — a queue, a speed readout and per-file controls for any
// Phoenix LiveView upload
// ============================================================================
//
// LiveView's own uploader starts every picked file at once, each on a channel
// of its own. A hundred files is a hundred simultaneous transfers: slower for
// all of them, heavy on the server, and with nothing to pause, reorder or
// skip. This hook sits in front of the upload's file input instead. Files
// picked or dropped are held here and handed to LiveView a few at a time:
//
//   * AUTO concurrency. One file goes first, alone, as a speed probe. The
//     queue then adds a transfer at a time for as long as the total speed
//     keeps rising, up to the cap the page names (`data-max`), and backs off
//     when an extra transfer stops paying for itself.
//   * A panel with the number in flight, the live total speed, how many are
//     done, and a list of every file with what it is doing.
//   * Per-file controls: pause / resume, skip / restore, move to the front
//     (prioritise), cancel, retry a failure; and pause all / cancel all.
//
// It knows nothing about the page it is on. Everything it learns about an
// upload it reads from the rows `PhoenixKitWeb.Components.Core.UploadManager`
// renders (one element per LiveView upload entry, with its ref, key, size,
// progress and errors), and it cancels an entry by pushing one event, whose
// name and target the component names. Take the component and this file to
// another project and they work there.
//
// Pausing: LiveView's upload channel cannot resume, so pausing a file that is
// already sending stops it and sends it again from the start when resumed.
// A file still waiting is simply held.
//
// SETUP (in a project outside PhoenixKit; PhoenixKit's own pages get this file
// inside phoenix_kit_admin.js and need none of it):
//
//   import "../../deps/phoenix_kit/priv/static/assets/phoenix_kit_upload_manager.js"
//   let liveSocket = new LiveSocket("/live", Socket, {
//     hooks: { ...window.PhoenixKitHooks, ... }
//   })
// ----------------------------------------------------------------------------
(function() {
  "use strict";

  if (window.PhoenixKitUploadManager) return;

  var HARD_CAP = 20;
  // A file handed to LiveView whose row never shows up was refused (or lost)
  // somewhere between the browser and the server; say so instead of waiting.
  // Time with the LiveView connection down does not count (see `offline`).
  var UNSEEN_GRACE_MS = 8000;
  // A dead socket looks alive until a heartbeat (every 30 s) goes unanswered
  // (30 s more), so the page can notice a drop up to about a minute late. A
  // file fed within this long before the page noticed the drop may have got its
  // "not_accepted" verdict from the drop.
  var DROP_LOOKBACK_MS = 70000;
  // Files are handed to LiveView one batch at a time: the next goes only once
  // the last has started to move. Preflights that overlap can leave an entry
  // registered on the server that the browser never starts sending — it sits
  // at 0% for good. A batch that has not started within this long is judged
  // stalled (see `START_WAIT_MS` use in `observe`).
  var START_WAIT_MS = 6000;
  // A file that has shown no progress at all for this long is stalled too: a
  // dead connection, a server that stopped reading.
  var STALL_MS = 20000;
  // A stalled file is sent again by itself this many times before it is
  // reported as failed.
  var AUTO_RETRIES = 1;
  var TICK_MS = 250;
  // How long one concurrency level is measured before deciding about the next.
  var TUNE_WINDOW_MS = 3000;
  // An extra transfer has to add at least this much total speed to be kept.
  var TUNE_GAIN = 1.15;
  // The probe ends after this long even if its file has not finished, and
  // once at least this many bytes have moved (enough to read a speed from).
  var PROBE_MIN_MS = 2500;
  var PROBE_MIN_BYTES = 128 * 1000;
  var PROBE_MAX_MS = 6000;
  // Re-test whether one more transfer would help, every so often, once the
  // level has settled: the connection or the server's load may have changed.
  var RETUNE_MS = 20000;
  var SPEED_WINDOW_MS = 5000;
  // A stale entry is cancelled once, and again if it is still there this long
  // after (the cancel may not have landed).
  var GHOST_RETRY_MS = 1500;
  var GHOST_TRIES = 4;

  function clamp(n, lo, hi) {
    n = parseInt(n, 10);
    if (!isFinite(n)) return lo;
    return Math.max(lo, Math.min(hi, n));
  }

  // The same three things LiveView sends and the server's `client_key/1`
  // reads off an entry.
  function fileKey(file) {
    return file.name + "|" + file.size + "|" + file.lastModified;
  }

  var ACTIVE = { queued: 1, uploading: 1, paused: 1 };

  // --------------------------------------------------------------------------
  // The queue: pure state and policy, no DOM. Everything time-dependent takes
  // `now`, so the policy can be run in a test as fast as the test likes.
  // --------------------------------------------------------------------------
  function UploadQueue(opts) {
    opts = opts || {};
    this.cap = clamp(opts.cap == null ? 5 : opts.cap, 1, HARD_CAP);
    // How many entries the upload takes at once (`max_entries`).
    this.limit = opts.limit == null ? Infinity : clamp(opts.limit, 1, Infinity);
    // Files travel in resumable chunks (see ChunkJob): pausing one keeps its
    // place, and the transfer retries by itself, so the stall watchdog stands
    // down.
    this.resumable = !!opts.resumable;
    // Whether a transfer was ever started for an entry ref.
    this.asked = opts.asked || function() { return true; };
    this.items = [];
    this.nextId = 1;
    this.paused = false;
    // The page has lost its LiveView connection: nothing is handed over (it
    // would be dropped), and waiting for an entry to show up proves nothing.
    this.offline = false;
    // When the page noticed the drop.
    this.offlineSince = null;
    this.samples = [];
    this.ghosts = {};
    this.stale = {};
    // Files stopped before their entry showed up: {key, at}. LiveView
    // registers the entry all the same, so it is let go of when it appears.
    this.unborn = [];
    // Finished entries the page has not taken yet, which hold their places.
    this.untaken = 0;
    // Entries the queue is done with that the server has not dropped yet.
    this.lingering = 0;
    this.doneBytes = 0;
    this.tune = freshTune(this.cap);
  }

  function freshTune(cap) {
    return {
      phase: cap > 1 ? "probe" : "hold",
      target: 1,
      level: {},
      windowStart: null,
      windowAt: null,
      settledAt: null,
      probeStart: null
    };
  }

  UploadQueue.prototype.add = function(files) {
    var added = [];
    for (var i = 0; i < files.length; i++) {
      var f = files[i];
      var item = {
        id: this.nextId++,
        key: fileKey(f),
        name: f.name,
        size: f.size || 0,
        file: f,
        state: "queued",
        bytes: 0,
        ref: null,
        // Of the entry under `ref`: LiveView's own name for that registration.
        uuid: null,
        fedAt: null,
        seen: false,
        started: false,
        progressAt: null,
        attempts: 0,
        // Times handed to LiveView, a re-send after a reconnect included.
        // Unlike `attempts`, neither a Retry nor a reconnect takes it back.
        feeds: 0,
        error: null,
        // Paused or skipped while sending, keeping its place (resumable only).
        soft: false,
        // Bytes the server already had when this transfer started.
        base: 0
      };
      this.items.push(item);
      added.push(item);
    }
    return added;
  };

  UploadQueue.prototype.get = function(id) {
    for (var i = 0; i < this.items.length; i++) if (this.items[i].id === id) return this.items[i];
    return null;
  };

  UploadQueue.prototype.count = function(state) {
    var n = 0;
    for (var i = 0; i < this.items.length; i++) if (this.items[i].state === state) n++;
    return n;
  };

  // A paused or skipped resumable transfer keeps its entry, and with it one of
  // the upload's `max_entries` places. The files that do, or those of them in
  // one state.
  UploadQueue.prototype.kept = function(state) {
    return this.items.filter(function(it) { return it.soft && (!state || it.state === state); }).length;
  };

  // A skip says "go on with the next one", so a skipped file keeps its entry
  // only while there is a place to spare. When the kept ones leave none for a
  // file that is waiting, the skipped give theirs up: still listed as skipped,
  // and sent again from whatever the server has of it once added back. A paused
  // file keeps its place. Returns the refs of the entries to cancel.
  UploadQueue.prototype.release = function() {
    var refs = [];
    var waiting = this.count("queued");
    if (this.paused || this.offline || !waiting) return refs;
    var sending = this.count("uploading");
    var want = Math.min(waiting, this.tune.target - sending);
    // No transfer is free for the waiting file anyway.
    if (want <= 0) return refs;
    // Paused and untaken entries never yield, so if they fill the limit alone
    // releasing skipped ones cannot open a slot.
    var floor = sending + this.kept("paused") + this.untaken;
    if (floor >= this.limit) return refs;
    var needed = Math.min(want, this.limit - floor);
    for (var i = 0; i < this.items.length; i++) {
      if (this.limit - (sending + this.kept() + this.untaken) >= needed) break;
      var it = this.items[i];
      if (it.state !== "skipped" || !it.soft) continue;
      var ref = this._stop(it, "skipped");
      if (!ref) continue;
      refs.push(ref);
      this.lingering += 1;
    }
    return refs;
  };

  // What to say of a waiting file: that it waits its turn, or that no place is
  // left, held by paused files or by uploads the page has not taken.
  UploadQueue.prototype.waitKey = function() {
    var paused = this.kept("paused");
    if (paused >= this.limit) return "st_queued_held";
    if (this.untaken && paused + this.untaken >= this.limit) return "st_queued_full";
    return "st_queued";
  };

  // Whether the entry of a stopped file with this key may still show up. The
  // same file sent now would be taken for it and cancelled.
  UploadQueue.prototype._awaited = function(key) {
    return this.unborn.some(function(u) { return u.key === key; });
  };

  // The files to hand to LiveView now: as many as the current level has room
  // for, in queue order. Marks them as sent.
  UploadQueue.prototype.next = function(now) {
    if (this.paused || this.offline) return [];
    // One batch at a time: wait for the last one to start moving.
    for (var j = 0; j < this.items.length; j++) {
      var f = this.items[j];
      if (f.state === "uploading" && !f.started && now - f.fedAt < START_WAIT_MS) return [];
    }
    var sending = this.count("uploading");
    // An entry on its way out still counts: with one place LiveView would
    // replace it with the next file while its upload channel is closing, and go
    // down on the call to it.
    var room = Math.min(this.tune.target - sending, this.limit - sending - this.kept() - this.lingering);
    var out = [];
    for (var i = 0; i < this.items.length && out.length < room; i++) {
      var it = this.items[i];
      if (it.state !== "queued" || this._awaited(it.key)) continue;
      it.state = "uploading";
      it.attempts += 1;
      it.feeds += 1;
      it.fedAt = now;
      it.seen = false;
      it.started = false;
      it.progressAt = now;
      it.ref = null;
      it.bytes = 0;
      it.base = 0;
      out.push(it);
    }
    if (out.length && this.tune.probeStart == null) this.tune.probeStart = now;
    return out;
  };

  // Reconcile what LiveView reports (`rows`, one per upload entry it holds:
  // {ref, key, size, progress, done, error, errorText}) with what was handed to it.
  // Returns the refs of entries that must be cancelled on the server.
  UploadQueue.prototype.observe = function(rows, now) {
    var cancel = [];
    var pool = {};
    var i;
    for (i = 0; i < rows.length; i++) {
      (pool[rows[i].key] = pool[rows[i].key] || []).push(rows[i]);
    }

    var sending = this.items.filter(function(it) { return it.state === "uploading"; });
    sending.sort(function(a, b) { return a.fedAt - b.fedAt; });

    // Items that already know their entry claim it first, so two files with
    // the same name, size and date cannot swap rows.
    var matched = {};
    sending.forEach(function(it) {
      if (!it.ref) return;
      var list = pool[it.key] || [];
      for (var j = 0; j < list.length; j++) {
        if (list[j].ref === it.ref) { matched[it.id] = list.splice(j, 1)[0]; break; }
      }
    });
    // A file with no entry yet takes one by its key, but not one that another
    // file holds or that the queue is over with: a second copy of a saved file
    // would be counted as saved on the strength of the first one's row.
    var held = {};
    var stale = this.stale;
    this.items.forEach(function(it) { if (it.ref) held[it.ref] = true; });
    // The entry of a file stopped before it showed up is the first of its key
    // that nobody holds: it goes with the other ghosts. One that never shows
    // (LiveView refused the file) is forgotten after a while.
    var offline = this.offline;
    this.unborn = this.unborn.filter(function(u) {
      if (u.at == null) u.at = now;
      var list = pool[u.key] || [];
      for (var j = 0; j < list.length; j++) {
        if (held[list[j].ref] || stale[list[j].ref]) continue;
        stale[list[j].ref] = true;
        return false;
      }
      return offline || now - u.at <= UNSEEN_GRACE_MS;
    });
    sending.forEach(function(it) {
      if (matched[it.id] || it.ref) return;
      var list = pool[it.key] || [];
      for (var j = 0; j < list.length; j++) {
        if (held[list[j].ref] || stale[list[j].ref]) continue;
        matched[it.id] = list.splice(j, 1)[0];
        break;
      }
    });

    for (i = 0; i < sending.length; i++) {
      var item = sending[i];
      var row = matched[item.id];
      if (item.progressAt == null) item.progressAt = now;

      if (row) {
        // Another entry under the ref this file already had: a form change that
        // still listed the file reached the server after the host had consumed
        // it, and LiveView registered it anew. The form's lock can hide the row
        // ever being gone. The new registration has a new uuid; a row without
        // one gives it away only by falling back to 0%, which LiveView never
        // does to an entry.
        var reentered = item.ref === row.ref && (row.uuid && item.uuid
          ? row.uuid !== item.uuid
          : item.bytes > 0 && !(row.progress > 0));
        item.uuid = row.uuid;
        item.seen = true;
        item.ref = row.ref;
        if (row.error) {
          item.state = "failed";
          item.error = row.error;
          item.errorText = row.errorText || null;
          this.stale[row.ref] = true;
          cancel.push(row.ref);
        } else if (row.done || (reentered && !this.offline)) {
          // The new entry is cancelled below, with the other ghosts.
          this._finish(item);
        } else {
          var bytes = Math.min(item.size, Math.round(item.size * (row.progress || 0) / 100));
          if (bytes > item.bytes) item.progressAt = now;
          item.bytes = bytes;
          // Moving means bytes have gone: a registered entry at 0% is not.
          item.started = bytes > 0;
          // Sent in full and waiting for the host: not a stall of ours.
          if (row.progress >= 100) item.progressAt = now;
        }
      } else if (item.seen) {
        // It was there and now it is not: the host consumed it. Done. Not
        // while the connection is down: a rejoined LiveView does not know the
        // entry, and that is not consumption (see `requeueSeen`).
        if (!this.offline) this._finish(item);
      } else if (!this.offline && now - item.fedAt > UNSEEN_GRACE_MS) {
        item.state = "failed";
        item.error = "not_accepted";
      }

      if (item.state === "uploading") {
        // A silent connection is not a stalled file: the clock waits.
        if (this.offline) item.progressAt = now;
        var waited = now - item.progressAt;
        var limit = item.bytes > 0 ? STALL_MS : START_WAIT_MS;
        // A resumable transfer retries by itself, but only one that exists.
        // Right after a reconnect LiveView can swap the file input under a
        // file just handed to it: the entry is registered and never sent.
        var silent = !this.resumable || (item.rejoined && !this.asked(item.ref));
        if (item.seen && waited > limit && silent) {
          if (item.ref) cancel.push(item.ref);
          this._stalled(item);
        }
      }
    }

    // A page can learn that a file was not saved one message after its entry
    // has gone, and a file whose entry has gone reads as uploaded. The refused
    // row that follows says otherwise. Only such a row has no uuid: an entry
    // under a finished file's ref is a ghost, and goes below. The row is
    // cancelled there too.
    for (i = 0; i < rows.length; i++) {
      var late = rows[i];
      if (!late.error || late.uuid) continue;
      for (var k = 0; k < this.items.length; k++) {
        var over = this.items[k];
        if (over.state !== "done" || over.ref !== late.ref) continue;
        over.state = "failed";
        over.error = late.error;
        over.errorText = late.errorText || null;
        over.bytes = 0;
        this.doneBytes = Math.max(0, this.doneBytes - Math.max(0, over.size - over.base));
      }
    }

    // An entry that belongs to a file this queue is finished with, or stopped,
    // should not be on the server. LiveView can put one back after the fact:
    // the browser's form-change message listing the file was built before the
    // server's reply that dropped it (consumed, or cancelled), and the server
    // adds any entry it is told of and does not know. The re-added one sits at
    // 0% for good, holds one of the upload's `max_entries` slots and keeps the
    // file "active" in the browser; over a hundred-file batch those add up to
    // the limit. A cancel can also land while the entry's transfer is only
    // starting, and not take. Either way: cancel it again, a few times.
    for (i = 0; i < rows.length; i++) {
      var r = rows[i];
      if (r.done || !this.stale[r.ref]) continue;
      var seen = this.ghosts[r.ref] || { at: null, tries: 0 };
      if (seen.tries >= GHOST_TRIES) continue;
      if (seen.at == null || now - seen.at > GHOST_RETRY_MS) {
        this.ghosts[r.ref] = { at: now, tries: seen.tries + 1 };
        cancel.push(r.ref);
      }
    }

    // What holds a place without being on its way. A finished entry the page
    // has not taken keeps it (a form until it is submitted); with one place
    // LiveView replaces that entry with the next file. One that will not leave,
    // however often cancelled, stops counting.
    this.lingering = this.unborn.length;
    this.untaken = 0;
    for (i = 0; i < rows.length; i++) {
      var left = rows[i];
      if (left.done) {
        if (this.limit > 1) { this.lingering += 1; this.untaken += 1; }
        continue;
      }
      if (!this.stale[left.ref]) continue;
      var tried = this.ghosts[left.ref];
      if (!tried || tried.tries < GHOST_TRIES || now - tried.at <= GHOST_RETRY_MS) this.lingering += 1;
    }

    this._sample(now);
    // Once each, however many reasons there were.
    return cancel.filter(function(ref, at) { return cancel.indexOf(ref) === at; });
  };

  // The connection is back: what was handed over but never showed up as an
  // entry was most likely dropped by the dead socket. Send it again, as if
  // it had not been sent, and without counting it as an attempt. That includes
  // a file judged "not_accepted" that was fed shortly before the page noticed
  // the drop (a half-open socket looks alive for a while). An older verdict
  // stands: LiveView refuses some files for good (an empty one, say) and that
  // is not the drop's doing.
  UploadQueue.prototype.requeueUnseen = function() {
    var since = this.offlineSince;
    this.offlineSince = null;
    // An entry still to show up is waited for afresh on the new connection.
    this.unborn.forEach(function(u) { u.at = null; });
    for (var i = 0; i < this.items.length; i++) {
      var it = this.items[i];
      it.rejoined = true;
      if (it.seen) continue;
      var lost = it.state === "failed" && it.error === "not_accepted" &&
        since != null && it.fedAt != null && it.fedAt >= since - DROP_LOOKBACK_MS;
      if (it.state !== "uploading" && !lost) continue;
      it.state = "queued";
      it.error = null;
      it.attempts = Math.max(0, it.attempts - 1);
      it.ref = null;
      it.started = false;
      it.bytes = 0;
      it.base = 0;
    }
    // What was measured before the drop says nothing about the link now.
    this.samples = [];
    this.doneBytes = 0;
    this.tune = freshTune(this.cap);
  };

  // The connection is back, and with it a new LiveView process: it knows
  // nothing of the entries the old one held. A file that was on its way (or
  // stopped in place, resumable) has lost its entry; it goes back in the line
  // to be handed over again, no failure and no attempt used up. Returns the
  // refs of the lost entries, for the caller to stop their transfers. A
  // resumable file carries on from the offset the server kept, because the
  // fresh File it is sent as has the same name, size and date, so it is the
  // same upload there.
  UploadQueue.prototype.requeueSeen = function() {
    var refs = [];
    for (var i = 0; i < this.items.length; i++) {
      var it = this.items[i];
      var sending = it.state === "uploading" && it.seen;
      if (!sending && !(it.soft && it.seen)) continue;
      if (it.ref) refs.push(it.ref);
      if (sending) {
        it.state = "queued";
        it.attempts = Math.max(0, it.attempts - 1);
      }
      it.soft = false;
      it.seen = false;
      it.started = false;
      it.ref = null;
      it.bytes = 0;
      it.base = 0;
    }
    return refs;
  };

  // The file to give LiveView for an item that `next` just returned. LiveView
  // stamps the File objects it has handled. One that is sent again (a retry,
  // a resume, a re-send after a reconnect) is given as a fresh object over the
  // same bytes, so it cannot be mistaken for the transfer that was stopped.
  UploadQueue.prototype.fileToFeed = function(item) {
    if (item.feeds > 1 && typeof File === "function") {
      var f = item.file;
      item.file = new File([f], f.name, { type: f.type, lastModified: f.lastModified });
    }
    return item.file;
  };

  // A file that has not moved: sent again by itself, then reported.
  UploadQueue.prototype._stalled = function(item) {
    if (item.ref) this.stale[item.ref] = true;
    item.ref = null;
    item.seen = false;
    item.started = false;
    item.bytes = 0;
    if (item.attempts <= AUTO_RETRIES) {
      item.state = "queued";
    } else {
      item.state = "failed";
      item.error = "stalled";
    }
  };

  UploadQueue.prototype._finish = function(item) {
    // Its entry is over with, and stays so when the item is cleared away.
    if (item.ref) this.stale[item.ref] = true;
    item.state = "done";
    item.bytes = item.size;
    this.doneBytes += Math.max(0, item.size - item.base);
  };

  // Bytes moved so far, over every file in the batch: finished ones in full,
  // sending ones as far as they have got.
  UploadQueue.prototype.movedBytes = function() {
    var b = this.doneBytes;
    for (var i = 0; i < this.items.length; i++) {
      // What the server already had when a resumed file began is not speed.
      if (this.items[i].state === "uploading") b += Math.max(0, this.items[i].bytes - this.items[i].base);
    }
    return b;
  };

  UploadQueue.prototype._sample = function(now) {
    var last = this.samples[this.samples.length - 1];
    var bytes = this.movedBytes();
    if (last && last.t === now) { last.bytes = bytes; return; }
    this.samples.push({ t: now, bytes: bytes });
    var cutoff = now - 3 * SPEED_WINDOW_MS;
    while (this.samples.length > 2 && this.samples[1].t < cutoff) this.samples.shift();
  };

  // Bytes per second over the trailing window. The window ends at `now`, so a
  // stall decays toward zero instead of holding its last good figure.
  UploadQueue.prototype.speed = function(now, windowMs) {
    windowMs = windowMs || SPEED_WINDOW_MS;
    var s = this.samples;
    if (s.length < 2) return 0;
    var latest = s[s.length - 1];
    var cutoff = now - windowMs;
    var base = latest;
    for (var i = s.length - 2; i >= 0; i--) {
      base = s[i];
      if (s[i].t < cutoff) break;
    }
    if (base === latest) return 0;
    var seconds = (now - base.t) / 1000;
    return seconds > 0 ? Math.max(0, (latest.bytes - base.bytes) / seconds) : 0;
  };

  // Decide how many transfers to run: probe with one, then add one at a time
  // while the total speed keeps rising by TUNE_GAIN, and settle where adding
  // another stopped helping.
  UploadQueue.prototype.autoTune = function(now) {
    // Nothing moves while the connection is down: not a speed to learn from.
    if (this.offline) return;
    var t = this.tune;
    var waiting = this.count("queued") + this.count("uploading");

    // Nothing sending: restart the measurement from this level next time.
    if (this.count("uploading") === 0) { t.windowStart = null; return; }
    if (t.phase === "hold" && t.settledAt == null) t.settledAt = now;

    if (t.phase === "probe") {
      var elapsed = now - (t.probeStart == null ? now : t.probeStart);
      var moved = this.movedBytes();
      var probeFileDone = this.doneBytes > 0;
      if (probeFileDone || (elapsed >= PROBE_MIN_MS && moved >= PROBE_MIN_BYTES) || elapsed >= PROBE_MAX_MS) {
        t.level[1] = this.speed(now, Math.max(1000, Math.min(elapsed, SPEED_WINDOW_MS)));
        t.phase = "ramp";
        t.windowStart = now;
        t.windowAt = this.movedBytes();
        this._grow(now);
      }
      return;
    }

    if (t.phase === "ramp") {
      if (t.windowStart == null) { t.windowStart = now; t.windowAt = this.movedBytes(); return; }
      if (now - t.windowStart < TUNE_WINDOW_MS) return;

      var rate = (this.movedBytes() - t.windowAt) / ((now - t.windowStart) / 1000);
      t.level[t.target] = rate;
      var prev = t.level[t.target - 1];
      t.windowStart = now;
      t.windowAt = this.movedBytes();

      if (prev != null && prev > 0 && rate < prev * TUNE_GAIN) {
        // The extra transfer did not pay for itself.
        t.target = Math.max(1, t.target - 1);
        this._settle(now);
      } else if (t.target >= this.cap || waiting <= t.target) {
        this._settle(now);
      } else {
        this._grow(now);
      }
      return;
    }

    // hold: look again now and then.
    if (t.phase === "hold" && this.cap > 1 && waiting > t.target && now - t.settledAt >= RETUNE_MS) {
      t.phase = "ramp";
      t.level[t.target] = this.speed(now, TUNE_WINDOW_MS);
      t.windowStart = now;
      t.windowAt = this.movedBytes();
      this._grow(now);
    }
  };

  UploadQueue.prototype._grow = function(now) {
    var t = this.tune;
    if (t.target >= this.cap) { this._settle(now); return; }
    t.target += 1;
    t.windowStart = now;
    t.windowAt = this.movedBytes();
  };

  UploadQueue.prototype._settle = function(now) {
    this.tune.phase = "hold";
    this.tune.settledAt = now;
  };

  // --- Controls. Each returns the entry ref to cancel on the server, if one
  // --- is in flight, else null.

  UploadQueue.prototype.pause = function(id) {
    var it = this.get(id);
    if (!it) return null;
    if (it.state === "queued") { it.state = "paused"; return null; }
    if (it.state === "uploading") { return this._stop(it, "paused"); }
    return null;
  };

  UploadQueue.prototype.resume = function(id) {
    var it = this.get(id);
    if (it && it.state === "paused") this._unsoft(it, "queued");
    return null;
  };

  UploadQueue.prototype.skip = function(id) {
    var it = this.get(id);
    if (!it || !ACTIVE[it.state]) return null;
    return this._stop(it, "skipped");
  };

  UploadQueue.prototype.restore = function(id) {
    var it = this.get(id);
    if (it && it.state === "skipped") this._unsoft(it, "queued");
    return null;
  };

  UploadQueue.prototype.cancel = function(id) {
    var it = this.get(id);
    if (!it || !(ACTIVE[it.state] || it.state === "skipped" || it.state === "failed")) return null;
    return this._stop(it, "cancelled");
  };

  // Whether a file with this key is in the queue and not over: waiting,
  // sending, paused or skipped.
  UploadQueue.prototype.holds = function(key) {
    for (var i = 0; i < this.items.length; i++) {
      var it = this.items[i];
      if (it.key === key && (ACTIVE[it.state] || it.state === "skipped")) return true;
    }
    return false;
  };

  UploadQueue.prototype.retry = function(id) {
    var it = this.get(id);
    if (it && it.state === "failed") { it.state = "queued"; it.error = null; it.errorText = null; it.bytes = 0; it.base = 0; it.seen = false; it.started = false; it.ref = null; it.attempts = 0; }
    return null;
  };

  // Moves a waiting file to the front of the line.
  UploadQueue.prototype.prioritize = function(id) {
    var it = this.get(id);
    if (!it || (it.state !== "queued" && it.state !== "paused")) return null;
    if (it.soft) { this._unsoft(it, "queued"); return null; }
    it.state = "queued";
    var from = this.items.indexOf(it);
    this.items.splice(from, 1);
    var at = 0;
    while (at < this.items.length && this.items[at].state !== "queued") at++;
    this.items.splice(at, 0, it);
    return null;
  };

  // A file that kept its place while stopped goes on from it; any other
  // goes back in the line.
  UploadQueue.prototype._unsoft = function(it, otherwise) {
    if (it.soft) {
      it.soft = false;
      it.state = "uploading";
      it.progressAt = null;
    } else {
      it.state = otherwise;
    }
  };

  UploadQueue.prototype._stop = function(it, state) {
    // Resumable: a pause or a skip stops the transfer where it is and keeps
    // the entry, so it can go on from there. Cancelling lets go of it.
    if (this.resumable && it.state === "uploading" && it.ref && (state === "paused" || state === "skipped")) {
      it.soft = true;
      it.state = state;
      return null;
    }
    var ref = (it.state === "uploading" || it.soft) ? it.ref : null;
    if (ref) this.stale[ref] = true;
    else if (it.state === "uploading") this.unborn.push({ key: it.key, at: it.fedAt });
    it.soft = false;
    it.base = 0;
    it.state = state;
    it.bytes = 0;
    it.seen = false;
    it.started = false;
    it.ref = null;
    return ref;
  };

  // Hold everything (files already sending carry on); resume lets the queue
  // run again.
  UploadQueue.prototype.pauseAll = function() { this.paused = true; };
  UploadQueue.prototype.resumeAll = function() { this.paused = false; };

  UploadQueue.prototype.cancelAll = function() {
    var refs = [];
    for (var i = 0; i < this.items.length; i++) {
      var it = this.items[i];
      if (ACTIVE[it.state] || it.state === "skipped") {
        var ref = this._stop(it, "cancelled");
        if (ref) refs.push(ref);
      }
    }
    this.paused = false;
    return refs;
  };

  UploadQueue.prototype.retryFailed = function() {
    for (var i = 0; i < this.items.length; i++) this.retry(this.items[i].id);
  };

  // What happened since the last call, for the page to hear about: each file
  // that finished or failed (once each; a retry that fails again is news
  // again) and, when the last thing in flight ends, the batch.
  UploadQueue.prototype.takeNotices = function() {
    var out = { files: [], batch: null };
    var live = false;
    var done = 0, failed = 0, cancelled = 0, skipped = 0, bytes = 0;

    for (var i = 0; i < this.items.length; i++) {
      var it = this.items[i];
      if (it.state === "queued" || it.state === "uploading" || it.state === "paused") live = true;
      if (it.state === "done") { done++; bytes += it.size; }
      if (it.state === "failed") failed++;
      if (it.state === "cancelled") cancelled++;
      if (it.state === "skipped") skipped++;

      if (it.state === "done" || it.state === "failed") {
        if (it.notified !== it.state) {
          it.notified = it.state;
          out.files.push({ type: it.state, name: it.name, size: it.size, key: it.key, error: it.error || null });
        }
      } else {
        it.notified = null;
      }
    }

    if (this.wasLive && !live) {
      out.batch = { done: done, failed: failed, cancelled: cancelled, skipped: skipped, total: this.items.length, bytes: bytes };
    }
    this.wasLive = live;
    return out;
  };

  // Closes the panel's list once nothing is waiting on the user: everything
  // left (done, cancelled, failed) goes. Files still queued, sending, paused
  // or skipped stay.
  UploadQueue.prototype.dismiss = function() {
    this.items = this.items.filter(function(it) {
      return it.state === "queued" || it.state === "uploading" || it.state === "paused" || it.state === "skipped";
    });
    if (!this.items.length) this.reset();
  };

  // Drops what is over and done with from the list.
  UploadQueue.prototype.clearFinished = function() {
    this.items = this.items.filter(function(it) {
      return it.state !== "done" && it.state !== "cancelled";
    });
    if (!this.items.length) this.reset();
  };

  UploadQueue.prototype.reset = function() {
    this.samples = [];
    this.ghosts = {};
    this.stale = {};
    this.doneBytes = 0;
    this.paused = false;
    this.tune = freshTune(this.cap);
  };

  // Anything still to do or in progress.
  UploadQueue.prototype.busy = function() {
    for (var i = 0; i < this.items.length; i++) {
      var s = this.items[i].state;
      if (s === "queued" || s === "uploading") return true;
    }
    return false;
  };

  UploadQueue.prototype.stats = function(now) {
    var total = 0;
    var remaining = 0;
    var counts = { queued: 0, uploading: 0, paused: 0, skipped: 0, done: 0, failed: 0, cancelled: 0 };
    for (var i = 0; i < this.items.length; i++) {
      var it = this.items[i];
      counts[it.state]++;
      if (it.state !== "cancelled" && it.state !== "skipped") {
        total += it.size;
        remaining += it.size - (it.state === "done" ? it.size : it.bytes);
      }
    }
    var speed = this.speed(now);
    return {
      counts: counts,
      total: this.items.length,
      active: counts.uploading,
      target: this.tune.target,
      cap: this.cap,
      phase: this.tune.phase,
      speed: speed,
      bytesTotal: total,
      bytesLeft: remaining,
      eta: speed > 1000 ? remaining / speed * 1000 : null,
      paused: this.paused
    };
  };

  // The files that have not made it: waiting, sending, stopped, skipped or
  // failed. What the page remembers across a reload.
  function unfinishedOf(items) {
    var out = [];
    for (var i = 0; i < items.length; i++) {
      var it = items[i];
      if (it.state === "queued" || it.state === "uploading" || it.state === "paused" || it.state === "skipped" || it.state === "failed") {
        out.push({ key: it.key, name: it.name, size: it.size });
      }
    }
    return out;
  }

  // Remembered files plus the ones in hand, each once.
  function mergeUnfinished(remembered, items) {
    var seen = {};
    return remembered.concat(unfinishedOf(items)).filter(function(f) {
      if (seen[f.key]) return false;
      seen[f.key] = true;
      return true;
    });
  }

  // A bubbling drop that carries no files. DataTransfer cannot be made in
  // every browser; a plain Event then stands in (no dataTransfer at all).
  function emptyDrop() {
    try {
      return new DragEvent("drop", { bubbles: true, dataTransfer: new DataTransfer() });
    } catch (_e) {
      return new Event("drop", { bubbles: true });
    }
  }

  // Remembered files, less the ones that have just been picked again.
  function withoutPicked(remembered, files) {
    var picked = {};
    for (var i = 0; i < files.length; i++) picked[fileKey(files[i])] = true;
    return remembered.filter(function(f) { return !picked[f.key]; });
  }

  // Whether the panel is open. A new batch opens it; one that ends cleanly
  // shrinks it to a one-line confirmation; one that ends with failures stays
  // open, since something needs the user.
  function panelAfter(counts, wasLive, collapsed) {
    var live = counts.uploading + counts.queued + counts.paused > 0;
    if (live && !wasLive) collapsed = false;
    else if (!live && wasLive) collapsed = counts.failed === 0;
    return { live: live, collapsed: collapsed };
  }

  // --------------------------------------------------------------------------
  // Formatting
  // --------------------------------------------------------------------------
  function formatBytes(n) {
    if (!isFinite(n) || n < 0) n = 0;
    if (n < 1000) return Math.round(n) + " B";
    var units = ["KB", "MB", "GB", "TB"];
    var v = n;
    for (var i = 0; i < units.length; i++) {
      v = v / 1000;
      if (v < 1000 || i === units.length - 1) return (v >= 100 ? String(Math.round(v)) : v.toFixed(1)) + " " + units[i];
    }
  }

  function formatDuration(ms) {
    var s = Math.max(0, Math.round(ms / 1000));
    if (s < 60) return s + "s";
    var m = Math.floor(s / 60);
    if (m < 60) return m + "m " + (s % 60) + "s";
    return Math.floor(m / 60) + "h " + (m % 60) + "m";
  }

  function fill(template, vars) {
    return String(template).replace(/%\{(\w+)\}/g, function(_, k) {
      return vars[k] == null ? "" : vars[k];
    });
  }

  // --------------------------------------------------------------------------
  // Resumable transfer. For an upload whose server side names `external:
  // ResumableUpload.external()`, LiveView hands each entry here instead of
  // opening its own channel. A file goes in chunks; the server keeps what it
  // has and says where it ends, so a pause, a dropped connection or a page
  // that was reloaded carries on from that point and not from the start.
  // The manager steers a job by entry ref (pause / resume / discard); a job
  // reports through LiveView's own `entry.progress`, so the server side and
  // the manager read it as any other upload.
  // --------------------------------------------------------------------------
  var CHUNK_RETRY_MS = [1000, 2000, 4000, 8000, 15000, 30000];
  var CHUNK_TIMEOUT_MS = 120000;
  var jobs = {};
  var asked = {};
  // Paused before LiveView asked for the entry: its job starts paused.
  var waitingPaused = {};

  function sleep(ms) { return new Promise(function(resolve) { setTimeout(resolve, ms); }); }

  function hex(buffer) {
    var bytes = new Uint8Array(buffer);
    var out = "";
    for (var i = 0; i < bytes.length; i++) out += (bytes[i] < 16 ? "0" : "") + bytes[i].toString(16);
    return out;
  }

  function ChunkJob(entry) {
    this.entry = entry;
    this.meta = entry.meta || {};
    this.file = entry.file;
    this.size = entry.file.size;
    this.chunk = Math.max(64 * 1024, parseInt(this.meta.chunk_size, 10) || 2 * 1024 * 1024);
    this.offset = 0;
    this.start = 0;
    this.inflight = 0;
    this.synced = false;
    this.sentEmpty = false;
    this.paused = false;
    this.stopped = false;
    this.muted = false;
    this.failures = 0;
    this.status = "starting";
    this.xhr = null;
    this.waiters = [];
    jobs[entry.ref] = this;
    asked[entry.ref] = true;
    if (waitingPaused[entry.ref]) {
      delete waitingPaused[entry.ref];
      this.pause();
    }
  }

  // One request. Resolves {status, offset}; rejects {aborted} / {network}.
  ChunkJob.prototype.request = function(method, headers, body) {
    var self = this;
    return new Promise(function(resolve, reject) {
      var xhr = new XMLHttpRequest();
      self.xhr = xhr;
      xhr.open(method, self.meta.url, true);
      xhr.timeout = CHUNK_TIMEOUT_MS;
      xhr.setRequestHeader("x-upload-token", self.meta.token);
      Object.keys(headers || {}).forEach(function(k) { xhr.setRequestHeader(k, headers[k]); });
      if (xhr.upload && body) {
        xhr.upload.onprogress = function(e) {
          if (e.lengthComputable) { self.inflight = e.loaded; self.report(); }
        };
      }
      xhr.onload = function() {
        self.xhr = null;
        var off = parseInt(xhr.getResponseHeader("upload-offset"), 10);
        resolve({ status: xhr.status, offset: isFinite(off) ? off : null });
      };
      xhr.onerror = xhr.ontimeout = function() { self.xhr = null; reject({ network: true }); };
      xhr.onabort = function() { self.xhr = null; reject({ aborted: true }); };
      xhr.send(body || null);
    });
  };

  ChunkJob.prototype.sync = function() {
    var self = this;
    return this.request("GET").then(function(r) {
      if (r.status === 401 || r.status === 403) throw { fatal: "unauthorized" };
      if (r.status !== 200 || r.offset == null) throw { network: true };
      self.offset = Math.min(r.offset, self.size);
      if (!self.synced && self.start === 0) self.start = self.offset;
      self.synced = true;
      self.inflight = 0;
    });
  };

  ChunkJob.prototype.send = function() {
    var self = this;
    var from = this.offset;
    var blob = this.file.slice(from, Math.min(from + this.chunk, this.size));
    var headers = { "upload-offset": String(from), "content-type": "application/octet-stream" };
    var sum = (window.crypto && window.crypto.subtle && blob.arrayBuffer)
      ? blob.arrayBuffer().then(function(buf) { return window.crypto.subtle.digest("SHA-256", buf); }).then(hex)
      : Promise.resolve(null);

    return sum.then(function(h) {
      if (h) headers["x-chunk-sha256"] = h;
      if (self.paused || self.stopped || self.cancelledByLiveView()) throw { aborted: true };
      self.inflight = 0;
      return self.request("PATCH", headers, blob);
    }).then(function(r) {
      self.inflight = 0;
      if (r.status === 200 || r.status === 409) {
        if (r.offset == null) throw { network: true };
        self.offset = Math.min(r.offset, self.size);
        if (self.size === 0) self.sentEmpty = true;
        return;
      }
      if (r.status === 401 || r.status === 403) throw { fatal: "unauthorized" };
      if (r.status === 413) throw { fatal: "too_large" };
      // A checksum that did not match, or a server having a bad moment.
      throw { network: true };
    });
  };

  ChunkJob.prototype.report = function() {
    if (!this.size || this.muted || this.stopped || this.cancelledByLiveView()) return;
    var sent = Math.min(this.size, this.offset + this.inflight);
    // 100 is the server's to hear, once the last chunk is acknowledged.
    this.entry.progress(Math.min(99, Math.floor(sent / this.size * 100)));
  };

  // Blocks while paused.
  ChunkJob.prototype.gate = function() {
    var self = this;
    if (!this.paused || this.stopped) return Promise.resolve();
    this.status = "paused";
    return new Promise(function(resolve) {
      self.waiters.push(resolve);
      self.watchCancel();
    });
  };

  // LiveView 1.1.x does not call back on a cancel (see cancelledByLiveView), so
  // a paused job, which sends nothing and so never asks, looks every second.
  ChunkJob.prototype.watchCancel = function() {
    var self = this;
    if (this.watching || typeof this.entry.onCancel === "function") return;
    this.watching = true;
    (function look() {
      if (self.stopped || !self.waiters.length) { self.watching = false; return; }
      if (self.cancelledByLiveView()) { self.watching = false; self.stop(); return; }
      setTimeout(look, 1000);
    })();
  };

  ChunkJob.prototype.wake = function() {
    var w = this.waiters;
    this.waiters = [];
    w.forEach(function(fn) { fn(); });
  };

  ChunkJob.prototype.pause = function() {
    this.paused = true;
    this.status = "paused";
    // The chunk on its way is dropped (the server writes a chunk only whole)
    // and sent again, from the offset the server confirms, on resume.
    if (this.xhr) this.xhr.abort();
  };

  ChunkJob.prototype.resume = function() {
    this.paused = false;
    this.synced = false;
    this.wake();
  };

  ChunkJob.prototype.stop = function() {
    this.stopped = true;
    if (this.xhr) this.xhr.abort();
    this.wake();
    if (jobs[this.entry.ref] === this) delete jobs[this.entry.ref];
  };

  // Given up on for good: the server's partial file goes too.
  ChunkJob.prototype.discard = function() {
    var req = new XMLHttpRequest();
    var token = this.meta.token;
    var url = this.meta.url;
    this.stop();
    try {
      req.open("DELETE", url, true);
      req.setRequestHeader("x-upload-token", token);
      req.send();
    } catch (_e) { /* the sweep will get it */ }
  };

  ChunkJob.prototype.backoff = function() {
    var delay = CHUNK_RETRY_MS[Math.min(this.failures, CHUNK_RETRY_MS.length) - 1];
    // Offline is not a failure to count: wait for the network to come back.
    if (typeof navigator !== "undefined" && navigator.onLine === false) {
      return new Promise(function(resolve) {
        var done = function() { window.removeEventListener("online", done); resolve(); };
        window.addEventListener("online", done);
        setTimeout(done, 30000);
      });
    }
    return sleep(delay);
  };

  // LiveView 1.2.10+ calls back when it cancels an entry (`cancel_upload`, or
  // its view going away on a navigation). 1.1.x has no `onCancel`, so there the
  // job asks before every request instead: `isCancelled()` for `cancel_upload`,
  // and the view's `destroyed` flag for a navigation, because 1.1 destroys a
  // view without cancelling its uploads (1.2.10 added both together).
  ChunkJob.prototype.cancelledByLiveView = function() {
    var entry = this.entry;
    if (typeof entry.onCancel === "function") return false;
    if (typeof entry.isCancelled === "function" && entry.isCancelled() === true) return true;
    return !!(entry.view && entry.view.destroyed === true);
  };

  ChunkJob.prototype.run = async function() {
    var self = this;
    if (typeof this.entry.onCancel === "function") {
      this.entry.onCancel(function() { self.stop(); });
    }
    var finished = false;

    while (!this.stopped) {
      await this.gate();
      if (this.cancelledByLiveView()) this.stop();
      if (this.stopped) break;
      try {
        if (!this.synced) {
          this.status = "starting";
          await this.sync();
          if (this.stopped || this.cancelledByLiveView()) return this.stop();
          this.report();
        }
        if (this.offset >= this.size && (this.size > 0 || this.sentEmpty)) { finished = true; break; }
        this.status = "sending";
        await this.send();
        this.failures = 0;
        this.report();
      } catch (err) {
        if (this.stopped || this.cancelledByLiveView()) return this.stop();
        if (err && err.aborted) { this.synced = false; continue; }
        if (err && err.fatal) { this.fail(err.fatal); return; }
        this.synced = false;
        if (typeof navigator === "undefined" || navigator.onLine !== false) this.failures += 1;
        if (this.failures > CHUNK_RETRY_MS.length) { this.fail("network"); return; }
        this.status = "retrying";
        await this.backoff();
      }
    }

    if (finished && !this.muted && !this.stopped && !this.cancelledByLiveView()) this.entry.progress(100);
    this.stop();
  };

  ChunkJob.prototype.fail = function(reason) {
    var entry = this.entry;
    this.stop();
    if (!this.muted) entry.error(reason);
  };

  function chunkedUploader(entries) {
    entries.forEach(function(entry) { new ChunkJob(entry).run(); });
  }

  // The manager's handle on the jobs, by entry ref.
  var chunked = {
    pause: function(ref) { if (jobs[ref]) jobs[ref].pause(); else waitingPaused[ref] = true; },
    resume: function(ref) { delete waitingPaused[ref]; if (jobs[ref]) jobs[ref].resume(); },
    discard: function(ref) { delete waitingPaused[ref]; if (jobs[ref]) jobs[ref].discard(); },
    // Let go of the transfer but leave the partial file on the server.
    stop: function(ref) { delete waitingPaused[ref]; if (jobs[ref]) jobs[ref].stop(); },
    forget: function(ref) { delete waitingPaused[ref]; delete asked[ref]; },
    asked: function(ref) { return asked[ref] === true; },
    mute: function(ref) { if (jobs[ref]) jobs[ref].muted = true; },
    info: function(ref) {
      var j = jobs[ref];
      return j ? { status: j.status, start: j.start } : null;
    },
    // For a page that does not render the manager component but wants the
    // uploader: `PhoenixKitUploadManager.chunked.register(liveSocket)`.
    register: function(liveSocket) {
      if (liveSocket && liveSocket.uploaders && !liveSocket.uploaders.PkChunked) {
        liveSocket.uploaders.PkChunked = chunkedUploader;
      }
    }
  };

  // --------------------------------------------------------------------------
  // The hook: the page side of it.
  // --------------------------------------------------------------------------
  var UploadManagerHook = {
    mounted: function() {
      var self = this;
      var d = this.el.dataset;
      this.uploadName = d.uploadName || "";
      this.entriesId = d.entries;
      this.cancelEvent = d.cancelEvent || "pk_upload_cancel";
      this.cancelTarget = d.cancelTarget || null;
      try { this.labels = JSON.parse(d.labels || "{}"); } catch (_e) { this.labels = {}; }
      this.resumable = d.resumable === "true";
      this.queue = new UploadQueue({ cap: d.max, limit: d.maxEntries, resumable: this.resumable, asked: chunked.asked });
      if (this.resumable) chunked.register(this.liveSocket || window.liveSocket);
      this.rowTemplate = this.el.querySelector('[data-role="row"]');
      this.list = this.el.querySelector('[data-role="list"]');
      this.rowEls = {};
      this.collapsed = false;
      this.wasLive = false;
      this.notifyEvent = d.notifyEvent || null;
      this.notifyTarget = d.notifyTarget || null;

      // Which files did not finish, kept in this browser across a reload.
      this.remember = d.remember !== "false";
      this.rememberKey = "pk-um:" + window.location.pathname + "|" + this.uploadName + "|" + (d.rememberScope || "");
      this.saved = null;
      this.leftovers = this._loadLeftovers();

      // Files are caught where they arrive, on the element that holds the
      // upload's input: the component's own wrapper ("self", the default, for
      // a manager that renders the drop zone), the element the component sits
      // in ("parent", for a page with an input of its own), or whatever a CSS
      // selector names.
      var wrapper = this.el.parentElement;
      var scope = d.scope === "parent"
        ? wrapper && wrapper.parentElement
        : (!d.scope || d.scope === "self" ? wrapper : document.querySelector(d.scope));
      this.scope = scope || wrapper || document;

      this.onPick = function(e) { self._onPick(e); };
      this.scope.addEventListener("input", this.onPick, true);
      this.scope.addEventListener("change", this.onPick, true);

      // A drop on this upload's drop zone. Taken on the way back up (not on
      // the way down), so a hook nearer the zone that takes the files first
      // (PkUploadEdit) still gets them.
      this.onDrop = function(e) { self._onDrop(e); };
      this.scope.addEventListener("drop", this.onDrop);

      this.onClick = function(e) { self._onClick(e); };
      this.el.addEventListener("click", this.onClick);

      this.onUnload = function(e) {
        if (self.queue.busy()) { e.preventDefault(); e.returnValue = ""; return ""; }
      };
      window.addEventListener("beforeunload", this.onUnload);

      var entries = document.getElementById(this.entriesId);
      if (entries && typeof MutationObserver === "function") {
        this.observer = new MutationObserver(function() { self.sync(); });
        this.observer.observe(entries, { childList: true, subtree: true, attributes: true });
      }

      this.timer = setInterval(function() { if (self.queue.items.length) self.sync(); }, TICK_MS);
      this.render();
    },

    // The socket is down: files picked now wait, and the time does not count
    // against the ones already handed over.
    disconnected: function() {
      if (!this.queue.offline) this.queue.offlineSince = Date.now();
      this.queue.offline = true;
      // The rejoined LiveView knows none of these entries, and a report from a
      // transfer still running takes the new process down. It sends on, unheard.
      if (this.resumable) this.queue.items.forEach(function(it) { if (it.ref) chunked.mute(it.ref); });
    },

    reconnected: function() {
      var lost = this.queue.requeueSeen();
      if (this.resumable) lost.forEach(function(ref) { chunked.stop(ref); });
      this.queue.offline = false;
      this.queue.requeueUnseen();
      this.sync();
    },

    // LiveView rebinding or a re-mount of the page under this hook: nothing
    // to do, the queue lives in this object.
    updated: function() {},

    destroyed: function() {
      clearInterval(this.timer);
      if (this.observer) this.observer.disconnect();
      if (this.queue) {
        this.queue.items.forEach(function(it) { if (it.ref) chunked.forget(it.ref); });
        Object.keys(this.queue.stale || {}).forEach(function(ref) { chunked.forget(ref); });
      }
      this.scope.removeEventListener("input", this.onPick, true);
      this.scope.removeEventListener("change", this.onPick, true);
      this.scope.removeEventListener("drop", this.onDrop);
      this.el.removeEventListener("click", this.onClick);
      window.removeEventListener("beforeunload", this.onUnload);
    },

    // The upload's ref is new each time the LiveView process is: after a
    // reconnect the input and this element both carry the new one, so it is
    // read when needed, not kept from mounting.
    _ref: function() {
      return this.el.dataset.uploadRef;
    },

    _input: function() {
      return document.querySelector('input[type="file"][data-phx-upload-ref="' + this._ref() + '"]');
    },

    // Files arriving at LiveView's input (a click on the picker, a drop that
    // injected them) are taken here and handed over later, a few at a time.
    // What this hook hands over itself is flagged and passes.
    _onPick: function(e) {
      var input = e.target;
      if (!input || input.tagName !== "INPUT" || input.type !== "file") return;
      if (input.getAttribute("data-phx-upload-ref") !== this._ref()) return;
      if (e.__pkUploadManagerFeed) return;

      var files = input.files ? Array.prototype.slice.call(input.files) : [];
      // An input with no files is left to LiveView: it is where LiveView
      // keeps files it was handed past the input (`this.upload()` from a hook
      // into a `multiple` input), and taking the event would lose them. The
      // `change` a chooser fires after `input` passes too, once the input is
      // cleared; LiveView skips entries it already has.
      if (!files.length) return;
      // The `change` a chooser fires after `input` finds a single-file input
      // holding the very files this hook has just fed back (LiveView empties a
      // `multiple` one, not this): they are queued already, and LiveView skips
      // the twin of its feed. A new pick of the same file is new File objects.
      var fed = this.fed;
      if (fed && files.every(function(f) { return fed.has(f); })) return;
      e.stopImmediatePropagation();
      try { input.value = ""; } catch (_e) { /* a read-only input is not ours to clear */ }

      // Files handed back by the stash (UploadResume) after a lost transfer:
      // one this queue still holds is on its way already, and sending it
      // twice would be the same upload twice.
      if (e.__pkUploadResume) {
        var queue = this.queue;
        files = files.filter(function(f) { return !queue.holds(fileKey(f)); });
        if (!files.length) return;
      }

      this._take(files, input.getAttribute("data-pk-upload-tag"));
    },

    // A drop on the drop zone of this upload. LiveView keeps the files of a
    // drop on a `multiple` input to itself and leaves the input empty, so the
    // `input` event that follows carried nothing `_onPick` could take, and
    // the drop was lost. The drop is stopped before LiveView tracks it and
    // its files are put in the input, the way a pick puts them there, so
    // they take the pick's path (UploadResume's stash included). A drop
    // anywhere else, or on a disabled input, is not this manager's.
    _onDrop: function(e) {
      var target = e.target;
      if (target && target.nodeType !== 1) target = target.parentElement;
      var zone = target && target.closest && target.closest("[phx-drop-target],[data-phx-drop-target]");
      if (!zone) return;
      var ref = zone.getAttribute("phx-drop-target") || zone.getAttribute("data-phx-drop-target");
      if (ref !== this._ref()) return;
      var input = this._input();
      if (!input || input.disabled) return;
      var files = e.dataTransfer && e.dataTransfer.files;
      if (!files || !files.length) return;
      e.preventDefault();
      e.stopImmediatePropagation();
      // LiveView ends a drag on its window drop: it forgets the zone's drag
      // depth and takes off the highlight it added. A drop with no files
      // lets it do that and nothing else (it tracks no files from it), and
      // a drop listener on the way up that reads its files finds none.
      zone.dispatchEvent(emptyDrop());
      input.files = files;
      input.dispatchEvent(new Event("input", { bubbles: true }));
    },

    _take: function(files, tag) {
      this.leftovers = withoutPicked(this.leftovers, files);
      // A page can mark its file input (`data-pk-upload-tag`) with what was
      // in force when the files were picked (a type filter, say). They are
      // handed over later, so each takes the mark along and the server reads
      // it as `client_meta`.
      this.queue.add(files).forEach(function(it) { it.tag = tag; });
      this.sync();
    },

    _loadLeftovers: function() {
      if (!this.remember) return [];
      try {
        var saved = JSON.parse(window.localStorage.getItem(this.rememberKey) || "null");
        // The server drops a partial file after a day; so does this.
        if (saved && saved.at && Date.now() - saved.at < 24 * 3600 * 1000 && Array.isArray(saved.files)) return saved.files;
      } catch (_e) { /* storage refused or unreadable: remember nothing */ }
      return [];
    },

    _saveLeftovers: function() {
      if (!this.remember) return;
      var files = mergeUnfinished(this.leftovers, this.queue.items);
      var json = JSON.stringify(files);
      if (json === this.saved) return;
      this.saved = json;
      try {
        if (files.length) window.localStorage.setItem(this.rememberKey, JSON.stringify({ at: Date.now(), files: files }));
        else window.localStorage.removeItem(this.rememberKey);
      } catch (_e) { /* a full or blocked storage is not worth a failed upload */ }
    },

    // What the page can listen for: DOM events from the panel, and one event
    // to the LiveView when a batch ends.
    _emit: function(name, detail) {
      try {
        this.el.dispatchEvent(new CustomEvent("pk-upload:" + name, { bubbles: true, detail: detail }));
      } catch (_e) { /* no CustomEvent: nobody is listening */ }
    },

    // Held while the view is down: the batch notice is a pushEvent, which a
    // dead channel rejects. The queue keeps what is owed, and `reconnected`
    // announces it (or not, if the file that ended the batch is back in line).
    _announce: function() {
      if (this.queue.offline) return;
      var notices = this.queue.takeNotices();
      for (var i = 0; i < notices.files.length; i++) {
        var n = notices.files[i];
        this._emit(n.type === "done" ? "file-done" : "file-failed", n);
      }
      if (notices.batch) {
        this._emit("batch-complete", notices.batch);
        if (this.notifyEvent) {
          if (this.notifyTarget) this.pushEventTo(this.notifyTarget, this.notifyEvent, notices.batch);
          else this.pushEvent(this.notifyEvent, notices.batch);
        }
      }
    },

    _rows: function() {
      var host = document.getElementById(this.entriesId);
      if (!host) return [];
      var out = [];
      var nodes = host.querySelectorAll("[data-pk-upload-entry]");
      for (var i = 0; i < nodes.length; i++) {
        var d = nodes[i].dataset;
        out.push({
          ref: d.ref,
          uuid: d.uuid || "",
          key: d.key,
          size: parseInt(d.size, 10) || 0,
          progress: parseInt(d.progress, 10) || 0,
          done: d.done === "true",
          error: d.error || "",
          errorText: d.errorMessage || ""
        });
      }
      return out;
    },

    sync: function() {
      var now = Date.now();
      if (this.resumable) {
        // A resumed file starts where the server had it: that is not speed.
        this.queue.items.forEach(function(it) {
          var inf = it.state === "uploading" && it.ref ? chunked.info(it.ref) : null;
          if (inf && it.size > 0) it.base = Math.min(it.size, inf.start);
        });
      }
      var cancels = this.queue.observe(this._rows(), now);
      for (var i = 0; i < cancels.length; i++) {
        // An entry on its way out may not have its job yet (one stopped before
        // it showed up): the job starts paused, and sends and reports nothing.
        if (this.resumable && !this.queue.offline) chunked.pause(cancels[i]);
        this._cancelEntry(cancels[i]);
      }

      this.queue.autoTune(now);
      var given = this.queue.release();
      for (var g = 0; g < given.length; g++) {
        // The bytes the server has stay: it is sent on from them if added back.
        chunked.stop(given[g]);
        this._cancelEntry(given[g]);
      }
      var feed = this.queue.next(now);
      if (feed.length) this._feed(feed);

      this._announce();
      this._saveLeftovers();
      this.render(now);
    },

    _feed: function(items) {
      var input = this._input();
      if (!input || typeof DataTransfer === "undefined") {
        items.forEach(function(it) { it.state = "failed"; it.error = "no_input"; });
        return;
      }
      var dt = new DataTransfer();
      var queue = this.queue;
      items.forEach(function(it) { dt.items.add(queue.fileToFeed(it)); });
      input.files = dt.files;
      // LiveView asks `file.meta()` of the files it reads off the input.
      var handed = Array.prototype.slice.call(input.files);
      items.forEach(function(it, i) {
        var tag = it.tag;
        if (tag && handed[i]) handed[i].meta = function() { return { pk_type: tag }; };
      });
      // Keep identity only. A finished upload may be the last pick on this page.
      this.fed = new WeakSet(Array.prototype.slice.call(input.files));
      var ev = new Event("input", { bubbles: true });
      ev.__pkUploadManagerFeed = true;
      input.dispatchEvent(ev);
    },

    _cancelEntry: function(ref) {
      // The entry is gone with the old LiveView process; there is no one to tell.
      if (!ref || this.queue.offline) return;
      var payload = { ref: ref, name: this.uploadName };
      if (this.cancelTarget) this.pushEventTo(this.cancelTarget, this.cancelEvent, payload);
      else this.pushEvent(this.cancelEvent, payload);
    },

    _onClick: function(e) {
      var btn = e.target && e.target.closest ? e.target.closest("[data-act]") : null;
      if (!btn || !this.el.contains(btn)) return;
      var act = btn.dataset.act;
      var li = btn.closest("[data-item]");
      var id = li ? parseInt(li.dataset.item, 10) : null;
      var q = this.queue;
      var ref = null;
      var item = id != null ? q.get(id) : null;
      var wasSoft = !!(item && item.soft);
      var itemRef = item ? item.ref : null;

      switch (act) {
        case "pause": ref = q.pause(id); break;
        case "resume": q.resume(id); break;
        case "skip": ref = q.skip(id); break;
        case "restore": q.restore(id); break;
        case "cancel":
          ref = q.cancel(id);
          if (ref) chunked.discard(ref);
          if (item && item.state === "cancelled") this._emit("cancelled", { keys: [item.key] });
          break;
        case "retry": q.retry(id); break;
        case "prioritize": q.prioritize(id); break;
        case "pause-all": q.pauseAll(); break;
        case "resume-all": q.resumeAll(); break;
        case "cancel-all":
          // Stopping what is on its way is not undone by a click.
          if (q.count("uploading") && typeof window.confirm === "function" && !window.confirm(this._t("confirm_cancel_all"))) return;
          var stopping = q.items.filter(function(it) { return ACTIVE[it.state] || it.state === "skipped"; })
            .map(function(it) { return it.key; });
          q.cancelAll().forEach(function(r) { chunked.discard(r); this._cancelEntry(r); }, this);
          if (stopping.length) this._emit("cancelled", { keys: stopping });
          break;
        case "retry-failed": q.retryFailed(); break;
        case "clear": q.clearFinished(); break;
        case "dismiss": q.dismiss(); this.leftovers = []; break;
        case "pick-unfinished": { var input = this._input(); if (input) input.click(); break; }
        case "collapse": this.collapsed = !this.collapsed; break;
        default: return;
      }
      if (ref) this._cancelEntry(ref);

      // Resumable: a transfer stopped or started again in place is told.
      if (this.resumable && item && itemRef) {
        if (item.soft && !wasSoft) chunked.pause(itemRef);
        else if (!item.soft && wasSoft && item.state === "uploading") chunked.resume(itemRef);
      }
      e.preventDefault();
      this.sync();
    },

    _t: function(key, vars) {
      return fill(this.labels[key] || key, vars || {});
    },

    // --- Drawing. Text only goes in through textContent: file names are
    // --- whatever the user's disk holds.
    render: function(now) {
      now = now || Date.now();
      var q = this.queue;
      var s = q.stats(now);
      var el = this.el;

      // An emptied queue leaves no rows behind, whichever way it emptied and
      // whether the panel is open or shrunk: the returns below skip the row pass.
      if (!q.items.length) this._syncRowStates();

      var remembered = this.leftovers.length > 0;
      if (!q.items.length && !remembered) { el.hidden = true; return; }
      el.hidden = false;

      var show = function(role, on) {
        var n = el.querySelector('[data-role="' + role + '"]');
        if (n) n.hidden = !on;
      };
      var unfinished = el.querySelector('[data-role="unfinished"]');
      if (unfinished) {
        unfinished.hidden = !remembered;
        if (remembered) {
          var names = this.leftovers.slice(0, 3).map(function(f) { return f.name; }).join(", ");
          var text = this.leftovers.length > 3
            ? this._t("unfinished_more", { names: names, count: this.leftovers.length - 3 })
            : names;
          var note = this._t("unfinished", { names: text });
          var tn = unfinished.querySelector('[data-role="unfinished-text"]');
          if (tn && tn.textContent !== note) tn.textContent = note;
        }
      }

      // Nothing in hand, only files remembered from before: the notice alone.
      if (!q.items.length) {
        var title = el.querySelector('[data-role="summary"]');
        if (title) title.textContent = this._t("unfinished_title");
        var d = el.querySelector('[data-role="detail"]');
        if (d) d.textContent = "";
        show("total-wrap", false);
        show("controls", false);
        this.list.hidden = true;
        this._show("dismiss", true);
        return;
      }
      show("total-wrap", true);

      var setText = function(role, text) {
        var n = el.querySelector('[data-role="' + role + '"]');
        if (n && n.textContent !== text) n.textContent = text;
      };

      var panel = panelAfter(s.counts, this.wasLive, this.collapsed);
      this.collapsed = panel.collapsed;
      this.wasLive = panel.live;

      var finished = s.counts.done;
      var live = s.counts.uploading + s.counts.queued + s.counts.paused;
      var head;
      if (live) head = this._t("summary_active", { done: finished, total: s.total });
      else if (finished && s.total === finished) head = this._t("summary_all_done", { count: finished });
      else head = this._t("summary_finished", { done: finished, total: s.total });
      setText("summary", head);

      var detail = [];
      if (s.counts.uploading) {
        detail.push(this._t("at_once", { count: s.counts.uploading }));
        detail.push(formatBytes(s.speed) + "/s");
        if (s.eta != null && s.counts.uploading + s.counts.queued > 0) detail.push(this._t("eta", { time: formatDuration(s.eta) }));
      }
      if (s.phase === "probe" && s.counts.uploading) detail.push(this._t("measuring"));
      else if (s.cap > 1 && s.counts.uploading) detail.push(this._t("auto", { max: s.cap }));
      if (s.paused) detail.push(this._t("paused_all"));
      if (s.counts.failed) detail.push(this._t("failed_count", { count: s.counts.failed }));
      setText("detail", detail.join(" · "));

      this._show("pause-all", !s.paused && (s.counts.queued || s.counts.uploading));
      this._show("resume-all", s.paused);
      this._show("cancel-all", live || s.counts.skipped);
      this._show("retry-failed", s.counts.failed > 0);
      this._show("clear", !live && (s.counts.done || s.counts.cancelled));
      this._show("dismiss", !live && !s.counts.skipped);
      var controls = el.querySelector('[data-role="controls"]');
      if (controls) controls.hidden = this.collapsed;

      var bar = el.querySelector('[data-role="total"]');
      if (bar) {
        bar.max = Math.max(1, s.bytesTotal);
        bar.value = s.bytesTotal - s.bytesLeft;
      }

      this.list.hidden = this.collapsed;
      var toggle = el.querySelector('[data-act="collapse"]');
      if (toggle) toggle.setAttribute("aria-expanded", this.collapsed ? "false" : "true");

      // Rows are drawn in full only while the list is open. Shrunk, each row
      // still carries its file's current state: a host form that asks whether
      // files are still in flight (the panel's li[data-state="queued"],
      // li[data-state="uploading"], the states busy() counts) must not be
      // answered by a row frozen at the moment the panel shrank.
      if (this.collapsed) this._syncRowStates();
      else this._renderRows();
    },

    _show: function(act, on) {
      var n = this.el.querySelector('[data-act="' + act + '"]');
      if (n) n.hidden = !on;
    },

    // A small picture of an image, or the file's extension for anything else,
    // so a row can be told apart without reading its name. Pictures are
    // decoded at thumbnail size, a couple at a time: a hundred full-size
    // decodes at once would stall the page.
    _thumb: function(it, box) {
      var ext = (it.name.lastIndexOf(".") > 0 ? it.name.slice(it.name.lastIndexOf(".") + 1) : "").slice(0, 4);
      box.textContent = ext;
      var file = it.file;
      if (!file || !/^image\/(png|jpe?g|gif|webp|bmp|avif)$/i.test(file.type || "") || typeof createImageBitmap !== "function") return;
      var q = this.thumbQueue || (this.thumbQueue = { waiting: [], running: 0 });
      q.waiting.push(function(done) {
        createImageBitmap(file, { resizeWidth: 80, resizeQuality: "low" }).then(function(bmp) {
          var c = document.createElement("canvas");
          c.width = bmp.width; c.height = bmp.height;
          c.className = "size-full object-cover";
          c.getContext("2d").drawImage(bmp, 0, 0);
          if (bmp.close) bmp.close();
          if (box.isConnected !== false) { box.textContent = ""; box.appendChild(c); }
        }).catch(function() { /* keep the extension */ }).then(done);
      });
      var pump = function() {
        while (q.running < 2 && q.waiting.length) {
          q.running += 1;
          q.waiting.shift()(function() { q.running -= 1; pump(); });
        }
      };
      pump();
    },

    _newRow: function(it) {
      var li = this.rowTemplate.content.firstElementChild.cloneNode(true);
      li.dataset.item = String(it.id);
      li.querySelector('[data-role="name"]').textContent = it.name;
      li.querySelector('[data-role="name"]').title = it.name;
      this._thumb(it, li.querySelector('[data-role="thumb"]'));
      this.rowEls[it.id] = li;
      return li;
    },

    // The shrunk panel's light pass: every file has a row and every row its
    // file's state; order, text and buttons wait until the list is opened.
    // Also run when the queue is empty, to drop the last rows.
    _syncRowStates: function() {
      var self = this;
      var seen = {};
      this.queue.items.forEach(function(it) {
        seen[it.id] = true;
        var li = self.rowEls[it.id];
        if (!li) { li = self._newRow(it); self.list.appendChild(li); }
        if (li.dataset.state !== it.state) li.dataset.state = it.state;
      });
      Object.keys(this.rowEls).forEach(function(id) {
        if (!seen[id]) { self.rowEls[id].remove(); delete self.rowEls[id]; }
      });
    },

    _renderRows: function() {
      var self = this;
      var seen = {};
      var anchor = null;

      // What needs attention or is moving goes first; what is over goes last.
      var rank = { failed: 0, uploading: 1, paused: 2, queued: 3, skipped: 4, done: 5, cancelled: 6 };
      var ordered = this.queue.items
        .map(function(it, at) { return { it: it, at: at }; })
        .sort(function(a, b) { return (rank[a.it.state] - rank[b.it.state]) || (a.at - b.at); })
        .map(function(x) { return x.it; });

      var wait = this.queue.waitKey();

      ordered.forEach(function(it) {
        seen[it.id] = true;
        var li = self.rowEls[it.id] || self._newRow(it);
        // Keep the list in queue order.
        var want = anchor ? anchor.nextSibling : self.list.firstChild;
        if (li !== want) self.list.insertBefore(li, want);
        anchor = li;

        li.dataset.state = it.state;
        var pct = it.size > 0 ? Math.min(100, Math.round(it.bytes / it.size * 100)) : (it.state === "done" ? 100 : 0);

        var status;
        switch (it.state) {
          case "queued": status = self._t(wait); break;
          case "uploading": {
            var inf = self.resumable && it.ref ? chunked.info(it.ref) : null;
            status = inf && inf.status === "retrying" ? self._t("st_reconnecting") : pct + "% · " + formatBytes(it.size);
            break;
          }
          case "paused": status = self._t("st_paused") + (it.soft && pct > 0 ? " · " + pct + "%" : ""); break;
          case "skipped": status = self._t("st_skipped") + (it.soft && pct > 0 ? " · " + pct + "%" : ""); break;
          case "done": status = self._t("st_done") + " · " + formatBytes(it.size); break;
          case "cancelled": status = self._t("st_cancelled"); break;
          case "failed": status = it.errorText || (self._t("err_" + it.error) !== "err_" + it.error ? self._t("err_" + it.error) : (it.error || self._t("st_failed"))); break;
        }
        var st = li.querySelector('[data-role="status"]');
        // Why a file failed is a sentence: wrapped, not cut off on a phone.
        st.classList.toggle("truncate", it.state !== "failed");
        if (st.textContent !== status) st.textContent = status;
        // The row is narrow: the longer wait can be read on hover.
        var why = wait !== "st_queued" && it.state === "queued" ? status : "";
        if (st.title !== why) st.title = why;

        var prog = li.querySelector('[data-role="progress"]');
        prog.hidden = !(it.state === "uploading" || it.state === "done" || (it.soft && pct > 0));
        prog.value = pct;

        var allowed = {
          prioritize: it.state === "queued" || it.state === "paused",
          pause: it.state === "queued" || it.state === "uploading",
          resume: it.state === "paused",
          skip: it.state === "queued" || it.state === "paused" || it.state === "uploading",
          restore: it.state === "skipped",
          retry: it.state === "failed",
          cancel: it.state === "queued" || it.state === "paused" || it.state === "uploading" || it.state === "skipped" || it.state === "failed"
        };
        Object.keys(allowed).forEach(function(act) {
          var b = li.querySelector('[data-act="' + act + '"]');
          if (b) b.hidden = !allowed[act];
        });
      });

      Object.keys(this.rowEls).forEach(function(id) {
        if (!seen[id]) { self.rowEls[id].remove(); delete self.rowEls[id]; }
      });
    }
  };

  window.PhoenixKitUploadManager = {
    UploadQueue: UploadQueue,
    fileKey: fileKey,
    formatBytes: formatBytes,
    formatDuration: formatDuration,
    panelAfter: panelAfter,
    unfinishedOf: unfinishedOf,
    mergeUnfinished: mergeUnfinished,
    withoutPicked: withoutPicked,
    ChunkJob: ChunkJob,
    chunked: chunked,
    hook: UploadManagerHook
  };

  window.PhoenixKitHooks = window.PhoenixKitHooks || {};
  window.PhoenixKitHooks.UploadManager = UploadManagerHook;
})();
