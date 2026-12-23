[
  # Mix functions are only available during Mix compilation context
  {"lib/mix/tasks/phoenix_kit.gen.migration.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.media.reorganize.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.create_owner.ex", :unknown_function},
  # Mix.env/0 read at runtime (absent from a release, guarded by function_exported?)
  {"lib/phoenix_kit/users/setup.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.storage.backfill_capture_dates.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.cdn.check_origin.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.doctor.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.repair_uuid.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.release_check.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.install.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.update.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.gen.admin.page.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.gen.user.dashboard.ex", :unknown_function},
  # Conditional compilation pattern match in update.ex (Code.ensure_loaded?)
  {"lib/mix/tasks/phoenix_kit.update.ex", :pattern_match, 1},
  {"lib/mix/tasks/phoenix_kit.modernize_layouts.ex", :unknown_function},
  {"lib/phoenix_kit/install/common.ex", "Function Mix.Project.config/0 does not exist."},
  {"lib/phoenix_kit/install/migration_strategy.ex", :unknown_function},
  {"lib/phoenix_kit/install/missing_igniter.ex", :unknown_function},
  {"lib/phoenix_kit/install/js_integration.ex", :unknown_function},
  {"lib/phoenix_kit/install/asset_rebuild.ex", :unknown_function},
  {"lib/phoenix_kit/install/viewer_libraries.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.status.ex", :unknown_function},
  {"lib/phoenix_kit/migrations/postgres.ex", :unknown_function},
  # Dev-only warning checks Mix.env/0 at runtime, guarded by function_exported?/3
  {"lib/phoenix_kit_web/components/core/language_switcher.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.cleanup_orphaned_files.ex", :unknown_function},
  {"lib/mix/tasks/compile.phoenix_kit_css_sources.ex", :unknown_function},
  {"lib/mix/tasks/compile.phoenix_kit_js_sources.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.consolidate_wrappers.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.repair.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.integrations.rotate_key.ex", :unknown_function},
  # The CLI tasks and the patch ledger run only under Mix (Mix.shell/0, Mix.raise/1,
  # Mix.Task.run/2), like the install and update tasks above.
  {"lib/mix/tasks/phoenix_kit.settings.ex", :unknown_function},
  {"lib/mix/tasks/phoenix_kit.modules.ex", :unknown_function},
  {"lib/phoenix_kit/cli/boot.ex", :unknown_function},
  {"lib/phoenix_kit/install/install_defaults.ex", :unknown_function},
  {"lib/phoenix_kit/install/oban_config.ex", :unknown_function},
  {"lib/phoenix_kit/install/patch_ledger.ex", :unknown_function},
  # The install/update touched-files summary prints through Mix.shell/0; only that one call.
  {"lib/phoenix_kit/install/touched_files.ex", "Function Mix.shell/0 does not exist."},
  # unknown/1 ends in halt_with_error/1 (Mix.raise), which Dialyzer cannot see.
  {"lib/mix/tasks/phoenix_kit.settings.ex", :no_return},

  # Mix.Task behaviour callbacks (expected in Mix tasks)
  # Note: Mix.Task behaviour info is not available to Dialyzer (compile-time only)
  # Adding @impl Mix.Task does not fix this warning
  {"lib/mix/tasks/phoenix_kit.doctor.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.post_install.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.repair_uuid.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.release_check.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.gen.migration.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.media.reorganize.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.create_owner.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.settings.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.modules.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.storage.backfill_capture_dates.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.cdn.check_origin.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.install.ex", :callback_info_missing, 2},
  {"lib/mix/tasks/phoenix_kit.update.ex", :callback_info_missing, 3},
  {"lib/mix/tasks/phoenix_kit.gen.admin.page.ex", :callback_info_missing},
  {"lib/mix/tasks/phoenix_kit.gen.user.dashboard.ex", :callback_info_missing},
  {"lib/mix/tasks/phoenix_kit.modernize_layouts.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.assets.rebuild.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.status.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.cleanup_orphaned_files.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/compile.phoenix_kit_css_sources.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/compile.phoenix_kit_js_sources.ex", :callback_info_missing, 1},
  {"lib/mix/tasks/phoenix_kit.consolidate_wrappers.ex", :callback_info_missing},
  {"lib/mix/tasks/phoenix_kit.repair.ex", :callback_info_missing},
  {"lib/mix/tasks/phoenix_kit.integrations.rotate_key.ex", :callback_info_missing, 1},

  # Publishing module (extracted) — dynamic dispatch through publishing_module() helper
  # Phoenix.LiveView.JS is @opaque-ish (`ops: internal()`); JS.dispatch/3 with a
  # `detail:` map widens the success typing, so the documented JS.t() contract of
  # PhotoGallery.open/2,3 reads as violated. Same shape as audio_recorder's start/2.
  ~r/lib\/phoenix_kit_web\/components\/core\/photo_gallery\.ex:.*contract_with_opaque/,
  # Ecto.Multi opaque type false positives (code works correctly)
  ~r/lib\/phoenix_kit\/users\/auth\.ex:.*call_without_opaque/,

  # QrLogin.location_for/1 uses the textbook Task.Supervisor.async_nolink +
  # `Task.yield(task, t) || Task.shutdown(task, :brutal_kill)` idiom. Dialyzer
  # widens the opaque Task.t()'s :pid/:ref fields and flags Task.yield's 1st
  # arg — a false positive (same class as the auth.ex entry above); the code
  # is correct and well-covered.
  ~r/lib\/phoenix_kit\/users\/qr_login\.ex:.*call_without_opaque/,

  # Mentions.Users.pingable?/1 pipes a User through Scope.for_user/1 into
  # Scope.can_access_admin_area?/1. Scope carries an opaque MapSet in
  # :cached_permissions, so dialyzer widens it across the pipe and flags the
  # call — the same false positive as the auth.ex and qr_login.ex entries
  # above. The code is correct and covered.
  ~r/lib\/phoenix_kit\/mentions\/users\.ex:.*call_without_opaque/,

  # Same pipe: Render.reason/3 asks whether a notification's recipient (a
  # User, in the delivery worker) can open My Settings —
  # `Scope.for_user/1 |> Scope.can_access_admin_area?/1` — to pick where the
  # "why you got this" link goes. The opaque MapSet in :cached_permissions is
  # widened across the pipe; the same false positive as mentions/users.ex.
  ~r/lib\/phoenix_kit\/notifications\/render\.ex:.*call_without_opaque/,

  # Connections module (extracted to phoenix_kit_user_connections) — conditional calls via Code.ensure_loaded?
  {"lib/phoenix_kit_web/live/users/user_details.ex", :unknown_function},

  # Legal module (extracted to phoenix_kit_legal) — conditional component calls
  {"lib/phoenix_kit_web/components/layout_wrapper.ex", :unknown_function},
  {"lib/phoenix_kit_web/components/layouts/root.html.heex", :unknown_function},
  {"lib/phoenix_kit_web/components/layouts/dashboard.html.heex", :unknown_function},

  # Dashboard tab system - keyword list spec inference false positives
  # Functions accept keyword() but Dialyzer infers broader types from pattern matching
  ~r/lib\/phoenix_kit\/dashboard\/tab\.ex:.*invalid_contract/,
  ~r/lib\/phoenix_kit\/dashboard\/dashboard\.ex:.*invalid_contract/,

  # Dashboard context selector - user-provided display_name callback might return nil
  # Dialyzer infers binary() type from usage but callback contract allows nil
  ~r/lib\/phoenix_kit\/dashboard\/context_selector\.ex:.*pattern_match/,

  # Dashboard context selector - MapSet opaque type false positives
  # Dialyzer can't properly track MapSet opaque types through recursive functions
  ~r/lib\/phoenix_kit\/dashboard\/context_selector\.ex:.*call_without_opaque/,

  # Scope struct contains MapSet.t() which is opaque - Dialyzer can't reconcile
  # opaque types inside struct type definitions with their constructed values
  {"lib/phoenix_kit/users/auth/scope.ex", :contract_with_opaque},
  # Same reason for anything else whose spec names Scope.t(): the struct carries
  # an opaque MapSet field, so declaring it in a contract is flagged.
  {"lib/phoenix_kit/test/fixtures.ex", :contract_with_opaque},
  # `Phoenix.LiveView.JS.t()` carries an opaque `ops` field: the commands that take and
  # return one (`open/1`, `close/1`, `toggle/1`) are flagged for their specs.
  {"lib/phoenix_kit_web/components/admin_dock.ex", :contract_with_opaque},
  {"lib/phoenix_kit_web/components/core/audio_recorder.ex", :contract_with_opaque},
  # `Keys.actor/3` returns an `Actor`, which carries the owner's `Scope.t()` (`:scope`).
  # Only that spec: another contract in the file still reports.
  ~r{^lib/phoenix_kit/api/keys\.ex:\d+(:\d+)?:contract_with_opaque The @spec for actor has},
  # Callers of Scope.admin?/1 inherit the opaque mismatch from Scope.for_user/1
  {"lib/modules/maintenance/web/plugs/maintenance_mode.ex", :call_without_opaque},
  # Same inheritance: the storage API controllers build a scope from the
  # authenticated User with Scope.for_user/1 and pass it straight to
  # Scope.system_role?/1 to gate the upload owner-override and the file-info
  # read. Named precisely because the distinction is the point: both call sites
  # deliberately use `system_role?/1` (Owner/Admin only) and NOT
  # `can_access_admin_area?/1`, which is true for any holder of a single module
  # permission and would let one read every other user's file metadata and
  # signed variant URLs. Both controllers' own docs say so; this file should not
  # be the one place that reads as though the weaker check is in use.
  {"lib/phoenix_kit_web/controllers/upload_controller.ex", :call_without_opaque},
  {"lib/phoenix_kit_web/controllers/file_controller.ex", :call_without_opaque},
  # Same inheritance: the role switch's redirect asks the freshly built scope
  # (`conn_scope/1` -> `Scope.for_user/1`) whether `return_to` is still
  # reachable (`reachable_return_to?/3`: the admin gate decision, the view
  # permission check, `can_access_admin_area?/1`).
  {"lib/phoenix_kit_web/users/session.ex", :call_without_opaque},
  # Same inheritance: the invite-only gate's User clause has no scope to work
  # from, so it builds one with Scope.for_user/1 and passes it straight to
  # Scope.holds_all_enabled_permissions?/1.
  {"lib/phoenix_kit/users/referrals.ex", :call_without_opaque},
  # Same inheritance: SessionRef.scope_for_session/2 builds the session's scope with
  # Scope.for_user/1 and asks the invite-only gate about it (Referrals.access_satisfied?/1).
  ~r{^lib/phoenix_kit/users/auth/session_ref\.ex:\d+(:\d+)?:call_without_opaque .* in (referral_satisfied|access_satisfied\?)\.},
  # Same inheritance: the API key code builds the owner's scope with
  # Scope.for_user/2, asks Scope.can?/2 about the permission of each tool and
  # turns Scope.accessible_modules/1 into a list.
  # The three API entries below are regexes on file, warning and the called function
  # (not file-wide, so a new opaque misuse in these files still shows; not by line,
  # which shifts).
  ~r{^lib/phoenix_kit/api/keys\.ex:\d+(:\d+)?:call_without_opaque .* in to_list\.},
  # Same class: Access.fresh_scope/1 re-checks a person's rights from the database on
  # every event of the Settings -> API pages (Scope.for_user/2, Scope.can?/2).
  ~r{^lib/phoenix_kit/api/access\.ex:\d+(:\d+)?:call_without_opaque .* in can\?\.},
  # Same class: a personal key's (and an OAuth grant's hidden key's) owner check builds
  # the owner's scope with Scope.for_user/2 and asks Scope.can?/2 for
  # `api_personal_keys` or `api`.
  ~r{^lib/phoenix_kit/api/keys\.ex:\d+(:\d+)?:call_without_opaque .* in holds_personal_right\?\.},
  # Same class: the OAuth consent page re-reads the person's rights (Scope.for_user/2,
  # narrow: false) and asks Scope.can?/2 before it shows or accepts a consent.
  ~r{^lib/phoenix_kit_web/oauth/consent_controller\.ex:\d+(:\d+)?:call_without_opaque .* in can\?\.},
  # Same class: the approval queue builds a scope for each person who may decide an
  # approval with Scope.for_user/2 and asks Scope.can?/2 and Scope.owner?/1 about it.
  ~r{^lib/phoenix_kit/api/approvals\.ex:\d+(:\d+)?:call_without_opaque .* in decider\?\.},
  # Same class: these consume Scope.accessible_modules/1, whose result is a
  # MapSet built either from the struct field or MapSet.new(all_module_keys())
  # (the "*" superadmin branch). Dialyzer can't prove opaqueness through that
  # union where the value flows into MapSet.subset?/member?. Runtime-correct.
  {"lib/phoenix_kit_web/live/users/permissions_matrix.ex", :call_without_opaque},
  {"lib/phoenix_kit_web/live/users/roles.ex", :call_without_opaque},

  # doctor.ex display_check - `if detail` on binary() type: Dialyzer sees binary is always
  # truthy so the nil/false branch of `if` can never succeed; this is intentional nil-guard
  {"lib/mix/tasks/phoenix_kit.doctor.ex", :guard_fail},
  # release_check.ex shares doctor's `if detail` display helper — same false positive
  {"lib/mix/tasks/phoenix_kit.release_check.ex", :guard_fail},
  # doctor.ex MapSet.member? - Dialyzer infers old MapSet internal structure from SQL rows
  # This is a false positive: MapSet.new/1 correctly produces an opaque MapSet at runtime
  {"lib/mix/tasks/phoenix_kit.doctor.ex", :call_without_opaque},

  # Entity form - defensive catch-all clauses for mb_to_bytes and parse_accept_list
  # Dialyzer proves previous clauses cover all actual call-site types but
  # catch-alls are kept intentionally for safety with dynamic form params

  # tab_callback_context/1 has a :user_dashboard_tabs clause for future use
  # but compile_module_admin_routes only passes :admin_tabs and :settings_tabs currently
  {"lib/phoenix_kit_web/integration.ex", :pattern_match},

  # External optional modules guarded by Code.ensure_loaded? at runtime
  {"lib/modules/sitemap/sources/publishing.ex", :unknown_function},
  {"lib/phoenix_kit/dashboard/registry.ex", :unknown_function},

  # Integrations: Dialyzer infers boolean branches in cond/case are unreachable
  # when provider auth_type covers all spec'd atoms. False positive — defensive code.
  {"lib/phoenix_kit/integrations/integrations.ex", :pattern_match},

  # Extracted module references — conditionally loaded via Code.ensure_loaded?
  # These modules live in separate packages (phoenix_kit_ecommerce, phoenix_kit_billing)
  {"lib/phoenix_kit_web/integration.ex", :unknown_function},
  {"lib/phoenix_kit/utils/country_data.ex", :unknown_function},
  {"lib/phoenix_kit_web/users/auth.ex", :unknown_function},
  {"lib/modules/sitemap/sources/shop.ex", :unknown_function},
  {"lib/phoenix_kit/users/auth.ex", :unknown_function},

  # PhoenixKitComments — optional sibling package; runtime-guarded via
  # `Code.ensure_loaded?/1` (preview loader + linked-comment cleanup +
  # the media viewer's master-comment creation, guarded by
  # `comments_installed?/0`) or only mounted when the package is
  # installed (composer).
  {"lib/phoenix_kit/annotations/annotations.ex", :unknown_function},
  {"lib/phoenix_kit_web/components/annotation_composer.ex", :unknown_function},
  {"lib/phoenix_kit_web/components/media_canvas_viewer.ex", :unknown_function},

  # Integrations — URI authority is opaque, cond guard false positive
  {"lib/phoenix_kit_web/live/settings/integration_form.ex", :opaque_guard},

  # `Settings.modify_setting_with_module/4` starts its transaction with
  # `Ecto.Multi.run(Ecto.Multi.new(), ...)`: dialyzer sees the fresh multi's
  # `MapSet` through its opaque `names` field and flags the call. A regex on the
  # called function, not file-wide, so another opaque misuse in settings.ex shows.
  ~r{^lib/phoenix_kit/settings/settings\.ex:\d+(:\d+)?:call_without_opaque .* in run\.},
  # `Task.Supervisor.async_nolink/2` hands back a `%Task{}` whose fields
  # dialyzer knows structurally, and `Task.yield/2` declares `Task.t()`
  # opaque — so the call is flagged for peeking into the opacity it never
  # actually inspects. Not a runtime bug: the struct is passed straight
  # back to the module that owns it. Surfaced here by the dep upgrades in
  # 867bc5b2, which rebuilt the PLT.
  {"lib/phoenix_kit/users/qr_login.ex", :call_without_opaque},
  # `MDEx.safe_html/2`'s typespec declares `escape: [atom()]`, but the
  # implementation reads `escape` as a KEYWORD list —
  # `opt(options, [:escape, :content], true)` — and MDEx's own doctests pass
  # `escape: [content: false]`. The spec contradicts the code it documents,
  # so dialyzer concludes the call can never return.
  #
  # Passing the keyword form is required, not cosmetic: with content
  # escaping left on, the sanitizer returns `&lt;p&gt;Hello&lt;/p&gt;` and
  # every piece of rich text in the app renders as literal markup.
  # Re-check on the next MDEx upgrade; drop this entry once the spec is
  # corrected upstream.
  {"lib/phoenix_kit/utils/html_sanitizer.ex", :no_return}
]
