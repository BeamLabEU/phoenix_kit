/**
 * PhoenixKit Sortable Grid
 *
 * Loads SortableJS from this host's own vendored copy (through
 * phoenix_kit.js's `window.PhoenixKitLibraries`) and provides drag-and-drop
 * functionality for the sortable_grid component. Nothing is fetched from a
 * CDN.
 *
 * SETUP: Add the hook to your app.js:
 *
 *   // In assets/js/app.js, add to your Hooks object:
 *   import "../../../deps/phoenix_kit/priv/static/assets/phoenix_kit_sortable.js"
 *
 *   let Hooks = {
 *     // ... your other hooks ...
 *     SortableGrid: window.SortableGridHook
 *   }
 *
 *   let liveSocket = new LiveSocket("/live", Socket, {
 *     hooks: Hooks,
 *     // ... other options
 *   })
 *
 * That's it! The hook loads SortableJS when needed. phoenix_kit.js must be
 * on the page too (it is, in every PhoenixKit install): it knows where the
 * vendored copy is. A page that already has `window.Sortable` loads nothing.
 */
(function() {
  "use strict";

  // Prevent multiple initializations
  if (window.PhoenixKitSortable) return;
  window.PhoenixKitSortable = true;

  var sortableLoading = false;
  var waitingGrids = new Set();
  var stylesInjected = false;

  /**
   * Inject CSS styles for sortable classes
   */
  function injectStyles() {
    if (stylesInjected) return;
    stylesInjected = true;

    var style = document.createElement("style");
    var adopt = window.PhoenixKitInternals && window.PhoenixKitInternals.adoptStyle;
    if (adopt) adopt(style);
    style.textContent = [
      ".sortable-ghost { opacity: 0.5; }",
      ".sortable-chosen { outline: 2px solid oklch(var(--p)); outline-offset: 2px; }",
      ".sortable-drag { box-shadow: 0 10px 15px -3px rgba(0,0,0,0.1), 0 4px 6px -2px rgba(0,0,0,0.05); }",
      "@keyframes pk-sortable-wiggle { 0%, 100% { transform: rotate(0deg); } 25% { transform: rotate(-1.5deg); } 75% { transform: rotate(1.5deg); } }",
      ".pk-sortable-wiggle { animation: pk-sortable-wiggle 0.4s ease-in-out infinite; }",
      ".pk-sortable-wiggle:nth-child(even) { animation-delay: 0.1s; }",
      ".pk-sortable-wiggle:nth-child(3n) { animation-delay: 0.2s; }",
      "@media (prefers-reduced-motion: reduce) { .pk-sortable-wiggle { animation: none; } }"
    ].join("\n");
    document.head.appendChild(style);
  }

  function initWaitingGrids() {
    waitingGrids.forEach(function(hook) {
      // Let LiveView finish its initial DOM morph before creating the grid.
      setTimeout(function() {
        if (hook._pkSortableGone || !hook.el || hook.el.isConnected === false) return;
        try { hook.initSortable(); }
        catch (err) { console.error("[PhoenixKitSortable]", err); }
      }, 100);
    });
    waitingGrids.clear();
  }

  function loadSortableJS(hook) {
    waitingGrids.add(hook);
    if (window.Sortable) {
      initWaitingGrids();
      return;
    }

    if (sortableLoading) return;
    sortableLoading = true;

    var libs = window.PhoenixKitLibraries;
    if (!libs || typeof libs.loadVendored !== "function") {
      // Nothing on this page can load it. Drop the queue: a later mount
      // tries again, and must not replay a hook destroyed in between.
      sortableLoading = false;
      waitingGrids.clear();
      console.error("[PhoenixKitSortable] SortableJS cannot be loaded: phoenix_kit.js is not on this page");
      return;
    }
    libs.loadVendored("SortableJS", "sortable", {
      check: function() { return typeof window.Sortable === "function"; }
    }).then(function() {
      sortableLoading = false;
      initWaitingGrids();
    }, function() {
      // Keep mounted grids waiting for a later retry.
      sortableLoading = false;
    });
  }

  /**
   * LiveView Hook for sortable grids
   */
  var SortableGridHook = {
    mounted: function() {
      this._pkSortableGone = false;
      loadSortableJS(this);
    },

    updated: function() {
      // Re-init if items changed
      if (this.sortable) {
        var currentItems = this.el.querySelectorAll(".sortable-item[data-id]");
        if (currentItems.length !== this._itemCount) {
          this.sortable.destroy();
          this.initSortable();
        }
      }
    },

    destroyed: function() {
      waitingGrids.delete(this);
      this._pkSortableGone = true;
      if (this.sortable) {
        this.sortable.destroy();
        this.sortable = null;
      }
    },

    initSortable: function() {
      var self = this;
      var container = this.el;
      var eventName = container.dataset.sortableEvent || "reorder_items";
      var hideSource = container.dataset.sortableHideSource === "true";

      // Inject CSS styles for sortable classes
      injectStyles();

      this._itemCount = container.querySelectorAll(".sortable-item[data-id]").length;

      this.sortable = window.Sortable.create(container, {
        animation: 150,
        draggable: ".sortable-item",
        filter: ".sortable-ignore",
        forceFallback: true,  // Use JS-based drag instead of native HTML5 drag (avoids image drag conflicts)
        fallbackOnBody: true,  // Fixes offset in modals with CSS transforms
        ghostClass: "sortable-ghost",
        chosenClass: "sortable-chosen",
        dragClass: "sortable-drag",
        onStart: function() {
          if (hideSource) {
            // Hide the fallback clone that SortableJS places at the initial position on body
            setTimeout(function() {
              var fallback = document.querySelector("body > .sortable-fallback");
              if (fallback) fallback.style.display = "none";
            }, 0);
          }
        },
        onEnd: function(evt) {
          // Get new order of item IDs
          var items = container.querySelectorAll(".sortable-item[data-id]");
          var orderedIds = Array.from(items).map(function(el) {
            return el.dataset.id;
          });

          // Push event to LiveView
          self.pushEvent(eventName, { ordered_ids: orderedIds });
        }
      });
    }
  };

  // Export for window (hook registration)
  window.SortableGridHook = SortableGridHook;
})();
