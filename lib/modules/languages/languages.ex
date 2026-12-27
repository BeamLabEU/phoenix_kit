defmodule PhoenixKit.Modules.Languages do
  @moduledoc """
  Languages management for PhoenixKit - complete language configuration in a single module.

  Languages is **core and always on**; it is not a toggleable feature module (it
  has no card on the Modules page and is not in `PhoenixKit.ModuleRegistry`). What an
  admin switches on or off, at **Admin → Settings → Languages**, is *multi-language
  support for the site*: `enabled?/0`. Off, the site serves its configured fallback locale only
  (`enabled_locale_codes/0`), `get_languages/0` and `get_enabled_languages/0` are
  empty, and no menu or switcher offers a language. On, the configured languages are
  routed and offered. The `languages` permission key is a core section key, so the
  settings page stays reachable while the switch is off.

  It handles language configuration, settings, and language data through JSON settings.

  ## Language Structure

  Each language has the following structure:
  - `code`: Language code (e.g., "en-US", "es-ES", "fr-FR")
  - `name`: Full language name (e.g., "English (United States)", "Spanish (Spain)", "French (France)")
  - `is_default`: Boolean indicating if this is the default language
  - `is_enabled`: Boolean indicating if this language is active

  ## Core Functions

  ### Languages Management
  - `enabled?/0` - Whether multi-language support is switched on for the site
  - `enable_system/0` - Switch it on, with default English
  - `disable_system/0` - Switch it off (the configured languages are kept)
  - `get_config/0` - Get complete configuration

  ### Language Management
  - `get_languages/0` - Get all configured languages
  - `get_enabled_languages/0` - Get only enabled languages
  - `get_default_language/0` - Get the default language
  - `get_language/1` - Get a specific language by code
  - `get_language_codes/0` - Get list of all language codes
  - `get_enabled_language_codes/0` - Get list of enabled language codes
  - `valid_language?/1` - Check if a language code exists
  - `language_enabled?/1` - Check if a language is enabled
  - `add_language/1` - Add a new language to the system
  - `update_language/2` - Update an existing language
  - `remove_language/1` - Remove a language from the system
  - `set_default_language/1` - Set a new default language
  - `enable_language/1` - Enable a specific language
  - `disable_language/1` - Disable a specific language

  ## Usage Examples

      # Check if languages are enabled
      if PhoenixKit.Modules.Languages.enabled?() do
        # Languages are active
      end

      # Enable languages (creates default English language)
      {:ok, config} = PhoenixKit.Modules.Languages.enable_system()

      # Add a new language
      {:ok, config} = PhoenixKit.Modules.Languages.add_language("es")

      # Get all languages
      languages = PhoenixKit.Modules.Languages.get_languages()
      # => [%Language{code: "en-US", name: "English (United States)", is_default: true, is_enabled: true}, ...]

      # Get only enabled languages (most common use case)
      enabled_languages = PhoenixKit.Modules.Languages.get_enabled_languages()
      # => [%Language{code: "en-US", name: "English (United States)", ...}, ...]

      # Get a specific language by code
      spanish = PhoenixKit.Modules.Languages.get_language("es-ES")
      # => %{code: "es-ES", name: "Spanish (Spain)", is_enabled: true}

      # Get just the language codes
      codes = PhoenixKit.Modules.Languages.get_enabled_language_codes()
      # => ["en-US", "es-ES", "fr-FR"]

      # Check if a language is valid and enabled
      if PhoenixKit.Modules.Languages.language_enabled?("es-ES") do
        # Use Spanish language
      end

  ## JSON Storage Format

  Languages are stored in the `languages_config` setting as JSON.
  The array order determines the display order:

      {
        "languages": [
          {
            "code": "en-US",
            "name": "English (United States)",
            "is_default": true,
            "is_enabled": true
          },
          {
            "code": "es-ES",
            "name": "Spanish (Spain)",
            "is_default": false,
            "is_enabled": true
          }
        ]
      }
  """

  require Logger

  alias PhoenixKit.Config
  alias PhoenixKit.Modules.Languages.DialectMapper
  alias PhoenixKit.Modules.Languages.Language
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.Setting

  @config_key "languages_config"
  @default_language_no_prefix_key "default_language_no_prefix"
  @enabled_key "languages_enabled"
  @always_show_region_key "languages_always_show_region"
  @module_name "languages"

  # Available languages are sourced from BeamLabCountries.Languages

  # Default configuration when system is first enabled
  @default_config %{
    "languages" => [
      %{
        "code" => "en-US",
        "name" => "English (United States)",
        "is_default" => true,
        "is_enabled" => true
      }
    ]
  }

  # Default languages for permanent display in admin
  @default_languages [
    %Language{code: "en-US", name: "English (United States)", is_default: true, is_enabled: true},
    %Language{code: "es-ES", name: "Spanish (Spain)", is_default: false, is_enabled: true},
    %Language{code: "fr-FR", name: "French (France)", is_default: false, is_enabled: true},
    %Language{code: "de-DE", name: "German (Germany)", is_default: false, is_enabled: true},
    %Language{code: "ja", name: "Japanese", is_default: false, is_enabled: true},
    %Language{code: "pt-BR", name: "Portuguese (Brazil)", is_default: false, is_enabled: true},
    %Language{code: "it", name: "Italian", is_default: false, is_enabled: true},
    %Language{code: "ko", name: "Korean", is_default: false, is_enabled: true},
    %Language{code: "ru", name: "Russian", is_default: false, is_enabled: true},
    %Language{code: "nl", name: "Dutch", is_default: false, is_enabled: true},
    %Language{code: "zh", name: "Chinese", is_default: false, is_enabled: true},
    %Language{code: "ar", name: "Arabic", is_default: false, is_enabled: true},
    %Language{code: "et", name: "Estonian", is_default: false, is_enabled: true}
  ]

  ## --- System Management Functions ---

  @doc """
  Normalizes language settings by merging any languages from the legacy
  `admin_languages` setting into the unified `languages_config`.

  This is a one-time migration function that:
  1. Reads the old `admin_languages` JSON array of codes
  2. Ensures the Languages module is enabled if admin languages existed
  3. Adds any admin-only languages to the unified config
  4. Clears the old `admin_languages` setting to prevent re-processing

  Idempotent — if `admin_languages` doesn't exist or is empty, this is a no-op.

  ## Examples

      iex> PhoenixKit.Modules.Languages.normalize_language_settings()
      :ok
  """
  def normalize_language_settings do
    case Settings.get_setting("admin_languages") do
      nil ->
        :ok

      "[]" ->
        :ok

      admin_json when is_binary(admin_json) ->
        case JSON.decode(admin_json) do
          {:ok, codes} when is_list(codes) and codes != [] ->
            merge_admin_languages(codes)

          {:ok, _} ->
            :ok

          {:error, decode_error} ->
            Logger.warning(
              "[PhoenixKit Languages] Invalid JSON in legacy admin_languages setting: #{inspect(decode_error)}"
            )

            :ok
        end

      _ ->
        :ok
    end
  rescue
    error ->
      Logger.warning(
        "[PhoenixKit Languages] Could not normalize legacy admin_languages setting: #{inspect(error)}"
      )

      :ok
  end

  defp merge_admin_languages(admin_codes) do
    # Ensure the system is enabled so we can add languages
    unless enabled?() do
      case enable_system() do
        {:ok, _} ->
          Logger.info("[PhoenixKit Languages] Enabled Languages module for legacy migration")

        {:error, reason} ->
          Logger.warning(
            "[PhoenixKit Languages] Failed to enable Languages module during migration: #{inspect(reason)}"
          )

          # Cannot proceed without the module enabled
          throw(:enable_failed)
      end
    end

    current_codes = get_language_codes()

    # Add any admin-only languages that aren't already in the config
    results =
      for code <- admin_codes, code not in current_codes do
        case add_language(code) do
          {:ok, _} ->
            Logger.info(
              "[PhoenixKit Languages] Migrated admin language #{code} to unified config"
            )

            {:ok, code}

          {:error, reason} ->
            Logger.warning(
              "[PhoenixKit Languages] Failed to migrate admin language #{code}: #{inspect(reason)}"
            )

            {:error, code}
        end
      end

    added_count = Enum.count(results, &match?({:ok, _}, &1))
    failed_count = Enum.count(results, &match?({:error, _}, &1))

    if added_count > 0 or failed_count > 0 do
      Logger.info(
        "[PhoenixKit Languages] Migration complete: #{added_count} added, #{failed_count} failed"
      )
    end

    # Clear the legacy setting so this doesn't run again
    case Settings.update_setting("admin_languages", "[]") do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "[PhoenixKit Languages] Failed to clear legacy admin_languages setting: #{inspect(reason)}"
        )
    end

    :ok
  catch
    :enable_failed -> :ok
  end

  @doc """
  Backfills the `default_language_no_prefix` setting from the legacy
  `publishing_default_language_no_prefix` key the first time this runs
  on an install that predates the site-wide setting. Idempotent — once
  the new key is set, subsequent calls are no-ops.

  Called once at startup by `PhoenixKit.Supervisor`, next to
  `normalize_language_settings/0`. (Languages is core, not a registered module,
  so `PhoenixKit.ModuleRegistry.run_all_legacy_migrations/0` no longer reaches it.)
  """
  @spec migrate_legacy() :: :ok | {:ok, map()}
  def migrate_legacy do
    new_key = @default_language_no_prefix_key
    legacy_key = "publishing_default_language_no_prefix"

    case Settings.get_setting(new_key) do
      nil ->
        case Settings.get_setting(legacy_key) do
          nil ->
            {:ok, %{default_language_no_prefix: :not_migrated}}

          legacy_value when is_binary(legacy_value) ->
            # Settings serialize booleans as the strings "true"/"false";
            # rewrite the same shape under the new key so
            # `get_boolean_setting/2` parses it identically.
            {:ok, _} = Settings.update_setting(new_key, legacy_value)

            {:ok, %{default_language_no_prefix: :migrated_from_legacy, value: legacy_value}}
        end

      _existing ->
        {:ok, %{default_language_no_prefix: :already_set}}
    end
  end

  @doc """
  Whether multi-language support is switched on for the site (the switch on
  Admin → Settings → Languages).

  Returns true if it is on, false otherwise.

  ## Examples

      iex> PhoenixKit.Modules.Languages.enabled?()
      false
  """
  def enabled? do
    Settings.get_boolean_setting(@enabled_key, false)
  end

  @doc """
  Switches multi-language support on and creates the default configuration.

  Creates the initial configuration with the site's own language as the default
  (the language `config :phoenix_kit, default_locale` names, English unless set).
  If a previous configuration exists, it is restored instead of reset — a
  primary language chosen while the switch was off included. The first time
  the configuration is created it also turns `default_language_no_prefix` on
  (unless that was saved before), so a site that served clean URLs keeps them.
  Updates both the enabled flag and the JSON configuration.

  Returns `{:ok, config}` on success, `{:error, reason}` on failure.

  ## Examples

      iex> PhoenixKit.Modules.Languages.enable_system()
      {:ok, %{"languages" => [%{"code" => "en-US", ...}]}}
  """
  def enable_system(opts \\ []) do
    # Enable the system
    case Settings.update_boolean_setting_with_module(
           @enabled_key,
           true,
           @module_name,
           history_opts(opts)
         ) do
      {:ok, _setting} ->
        # A previous configuration is kept; with none, the first one is
        # written. Read under the setting's row lock, as every other language
        # change is, so a change committed meanwhile is not written over.
        # The function runs in this process, once per attempt; the attempt
        # that committed is the last one, and says whether it wrote the first
        # configuration.
        first_key = {__MODULE__, :first_config, make_ref()}

        result =
          first_config_write(opts, fn
            nil ->
              Process.put(first_key, true)
              first_enable_config()

            stored ->
              Process.put(first_key, false)
              stored
          end)

        if Process.delete(first_key) == true and match?({:ok, _}, result),
          do: seed_prefixless_primary()

        result

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  # Writes the configuration `fun` returns from the stored one, under the row
  # lock. Two first writes racing on a missing row: the second one's insert
  # hits the unique key, and is tried once more against the row the first one
  # wrote.
  defp first_config_write(opts, fun, retried? \\ false) do
    case Settings.modify_json_setting_with_module(
           @config_key,
           @module_name,
           fun,
           history_opts(opts)
         ) do
      {:ok, %Setting{value_json: config}} ->
        {:ok, config}

      {:error, %Ecto.Changeset{errors: errors}} = error ->
        if Keyword.has_key?(errors, :key) and not retried?,
          do: first_config_write(opts, fun, true),
          else: error

      {:error, reason} ->
        {:error, reason}
    end
  end

  # A first switch-on starts from the language the site already runs in.
  defp first_enable_config do
    case get_predefined_language(Config.default_locale()) do
      %Language{} = language -> single_language_config(language)
      nil -> @default_config
    end
  end

  defp single_language_config(%Language{code: code, name: name}) do
    %{
      "languages" => [
        %{"code" => code, "name" => name, "is_default" => true, "is_enabled" => true}
      ]
    }
  end

  # Called whenever the language configuration is created from nothing — a
  # first switch-on, or a single-language site picking its language. Such a
  # site has only ever served clean URLs (no locale segment while the switch
  # is off), so its primary language stays prefixless once it goes
  # multilingual. A `default_language_no_prefix` value an admin saved, either
  # way, is left alone; so is a site that was multilingual before (it already
  # has a configuration, and URLs in the shape the setting gave it).
  defp seed_prefixless_primary do
    if is_nil(Settings.get_setting(@default_language_no_prefix_key)) do
      set_default_language_no_prefix(true)
    end
  end

  @doc """
  Switches multi-language support off. The configured languages are kept, so
  switching it on again restores them.

  Returns `{:ok, setting}` on success, `{:error, changeset}` on failure.

  ## Examples

      iex> PhoenixKit.Modules.Languages.disable_system()
      {:ok, %Setting{}}
  """
  def disable_system(opts \\ []) do
    Settings.update_boolean_setting_with_module(
      @enabled_key,
      false,
      @module_name,
      history_opts(opts)
    )
  end

  @doc """
  Gets the complete language module configuration.

  Returns a map with module status and language configuration.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_config()
      %{
        enabled: true,
        languages: [%{"code" => "en-US", "name" => "English (United States)", ...}],
        language_count: 1,
        enabled_count: 1,
        default_language: %{"code" => "en-US", "name" => "English (United States)", ...}
      }
  """
  def get_config do
    enabled = enabled?()
    languages = get_languages()
    enabled_languages = Enum.filter(languages, & &1.is_enabled)
    default_language = Enum.find(languages, & &1.is_default)

    %{
      enabled: enabled,
      languages: languages,
      language_count: length(languages),
      enabled_count: length(enabled_languages),
      default_language: default_language
    }
  end

  ## --- Language Management Functions ---

  @doc """
  Gets all configured languages from the JSON setting.

  Returns a list of language maps, or empty list if not configured.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_languages()
      [%{"code" => "en-US", "name" => "English (United States)", "is_default" => true, ...}]

      # When system is disabled:
      iex> PhoenixKit.Modules.Languages.get_languages()
      []
  """
  def get_languages do
    if enabled?() do
      case Settings.get_json_setting_cached(@config_key, nil) do
        %{"languages" => languages} when is_list(languages) ->
          Enum.map(languages, &Language.from_json_map/1)

        _ ->
          []
      end
    else
      []
    end
  end

  @doc """
  Gets only enabled languages, sorted by position.

  Returns a list of enabled language maps.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_enabled_languages()
      [%{"code" => "en-US", "name" => "English (United States)", ...}]
  """
  def get_enabled_languages do
    get_languages()
    |> Enum.filter(& &1.is_enabled)
    |> Enum.sort_by(& &1.position)
  end

  @doc """
  Gets enabled languages grouped by continent.

  Filters `get_languages_grouped_by_continent/0` to only include languages
  that are currently enabled. Languages may appear under multiple continents
  (same as the admin settings page). Returns `[{continent, [language_maps]}]`.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_enabled_languages_by_continent()
      [{"Asia", [%{code: "ja", name: "Japanese", ...}]}, {"Europe", [%{code: "de-DE", ...}]}, ...]
  """
  def get_enabled_languages_by_continent do
    enabled_codes = MapSet.new(get_enabled_languages(), & &1.code)

    get_languages_grouped_by_continent()
    |> Enum.map(fn {continent, countries} ->
      langs = collect_enabled_langs(countries, enabled_codes)
      {continent, langs}
    end)
    |> Enum.reject(fn {_, langs} -> langs == [] end)
    |> Enum.sort_by(fn {continent, _} -> continent end)
  end

  defp collect_enabled_langs(countries, enabled_codes) do
    countries
    |> Enum.flat_map(fn {_country, _flag, country_langs} ->
      Enum.filter(country_langs, &(lang_code(&1) in enabled_codes))
    end)
    |> Enum.uniq_by(&lang_code/1)
  end

  defp lang_code(lang) when is_struct(lang), do: lang.code
  defp lang_code(lang) when is_map(lang), do: lang[:code]

  @doc """
  Gets the default language.

  Returns the language map marked as default, or nil if none found.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_default_language()
      %{"code" => "en-US", "name" => "English (United States)", "is_default" => true, ...}

      # When system is disabled:
      iex> PhoenixKit.Modules.Languages.get_default_language()
      nil
  """
  def get_default_language do
    if enabled?() do
      default_language_in(get_languages())
    else
      nil
    end
  end

  defp default_language_in(languages) do
    request_override =
      case request_default_language() do
        nil -> nil
        code -> find_request_override(languages, code)
      end

    request_override || Enum.find(languages, & &1.is_default)
  end

  @doc """
  The site's primary language code (`"uk"`, `"en-US"`), whether or not
  multi-language support is on — the language of a single-language site.

  Resolution, first hit wins:

    1. while the switch is on, `get_default_language/0` (the request-scoped
       override, then the configured default);
    2. the default language stored in `languages_config` — kept while the
       switch is off, and what `set_primary_language/1` writes;
    3. the runtime `config :phoenix_kit, default_locale` (default `"en-US"`).

  Steps 1-2 are `configured_primary_language_code/0`. Unlike `get_default_language/0` it never returns nil, so callers do not
  invent their own fallback (they used to hardcode `"en"`).
  """
  @spec primary_language_code() :: String.t()
  def primary_language_code do
    configured_primary_language_code() || Config.default_locale()
  end

  @doc """
  The primary language an admin (or the install) actually configured, or nil
  when none is: `primary_language_code/0` without its last fallback, the
  runtime `default_locale`.

  For a caller that treats "configured" and "assumed" differently — the content
  language of a site with nothing configured is the BASE of `default_locale`
  (`"en"`, as it always was), where a configured `en-US` stays `en-US`.
  """
  @spec configured_primary_language_code() :: String.t() | nil
  def configured_primary_language_code do
    code_or_stored_default(get_default_language())
  end

  defp code_or_stored_default(%{code: code}) when is_binary(code), do: code
  defp code_or_stored_default(_), do: stored_default_code()

  defp stored_default_code do
    case Settings.get_json_setting_cached(@config_key, nil) do
      %{"languages" => languages} when is_list(languages) ->
        Enum.find_value(languages, fn
          %{"is_default" => true, "code" => code} when is_binary(code) -> code
          _ -> nil
        end)

      _ ->
        nil
    end
  end

  @doc """
  Makes `code` the primary language, whether or not multi-language support is
  on. Adds it to the configuration first when it is not there yet.

  With nothing configured, the configuration becomes just this language — a
  single-language site picking its language does not inherit the English
  default that a first switch-on would otherwise start from.
  """
  @spec set_primary_language(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def set_primary_language(code, opts \\ []) when is_binary(code) do
    case Settings.get_json_setting(@config_key, nil) do
      %{"languages" => languages} when is_list(languages) ->
        set_configured_primary(code, opts)

      _ ->
        case get_predefined_language(code) do
          nil ->
            {:error, "Language not found in available languages"}

          %Language{} = language ->
            first_primary_language(language, code, opts)
        end
    end
  end

  # Under the row lock: a configuration written meanwhile takes the configured
  # path directly (which also runs under the row lock, never re-reading the
  # possibly stale ETS `:not_found` entry).
  defp first_primary_language(language, code, opts) do
    config = single_language_config(language)

    case first_config_write(opts, fn
           %{"languages" => languages} when is_list(languages) -> {:error, :configured}
           _ -> config
         end) do
      {:ok, config} ->
        seed_prefixless_primary()
        {:ok, config}

      {:error, :configured} ->
        set_configured_primary(code, opts)

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Atomically ensures `code` is in the stored language list and sets it as the
  # default and enabled language in one locked transaction (avoiding a race
  # between `add_language/2` and `update_language/3`).
  defp set_configured_primary(code, opts) do
    change_config(opts, fn current_config ->
      languages = Map.get(current_config, "languages", [])

      case Enum.find_index(languages, &(&1["code"] == code)) do
        nil ->
          case get_predefined_language(code) do
            nil ->
              {:error, "Language not found in available languages"}

            %Language{} = language ->
              demoted = Enum.map(languages, &Map.put(&1, "is_default", false))

              added = %{
                "code" => language.code,
                "name" => language.name,
                "is_default" => true,
                "is_enabled" => true
              }

              {:ok, Map.put(current_config, "languages", demoted ++ [added])}
          end

        index ->
          do_update_language_at_index(current_config, languages, index, %{
            "is_default" => true,
            "is_enabled" => true
          })
      end
    end)
  end

  @doc """
  Whether the site is single-language: multi-language support is off.

  A single-language site emits no locale segment in any URL, and a locale
  segment in a request is redirected away (see `PhoenixKit.Utils.Routes.path/2`
  and `PhoenixKitWeb.Users.Auth.validate_and_set_locale/2`).
  """
  @spec single_language?() :: boolean()
  def single_language?, do: not enabled?()

  @doc """
  Boot- and mix-task-safe `single_language?/0`, for URL emission.

  Answers `false` (multilingual — today's URL shapes) during a mix task and
  when the read raises or exits, the same failure policy as
  `prefixless_primary_safe?/0`: a prefixed URL still routes on a site of
  either kind.
  """
  @spec single_language_safe?() :: boolean()
  def single_language_safe? do
    if mix_task_context?(), do: false, else: single_language?()
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  # Only an enabled language can be a request-scoped default; the override
  # code and the configured code may each be a full locale ("fr-FR") or a
  # base URL code ("fr") — match on the base either way.
  #
  # Exact code matches are tried first, on purpose: `Enum.find/2` returns
  # the first predicate match in *list* order, not the most specific one,
  # so with two enabled dialects sharing a base (e.g. "fr-FR" and "fr-CA"
  # both enabled) a single base-matching pass could return whichever
  # dialect happens to sort first — silently ignoring an exact override
  # like "fr-CA" in favor of "fr-FR". Falling back to a base-code pass
  # only when no exact match exists keeps an exact override authoritative.
  defp find_request_override(languages, code) do
    Enum.find(languages, &(&1.is_enabled and &1.code == code)) ||
      Enum.find(
        languages,
        &(&1.is_enabled and
            DialectMapper.extract_base(&1.code) == DialectMapper.extract_base(code))
      )
  end

  @request_default_language_key :phoenix_kit_request_default_language

  @doc """
  Sets a request/process-scoped default-language override, for multi-domain
  hosts where each domain has its own canonical language.

  While set, `get_default_language/0` prefers the named language (when it is
  enabled) over the site-wide `is_default` flag, which every URL generator
  and content-language lookup in the workspace already delegates to.

  Process-scoped: set it per conn (a Plug) and per LiveView socket (an
  `on_mount` hook, wired via `config :phoenix_kit, :extra_live_session_on_mount`
  — see `PhoenixKitWeb.Integration.build_live_surface/5`). Spawned tasks and
  Oban jobs do NOT inherit it. Pass `nil` (or `""`, treated the same) to
  clear/no-op.

  ⚠️ **Plug placement matters.** `PhoenixKitWeb.Users.Auth.validate_and_set_locale/2`
  (the `:phoenix_kit_locale_validation` pipeline plug) already calls
  `get_default_language/0` — via `Routes.get_default_admin_locale/0` — to pick
  the Gettext locale AND decide locale-prefix redirects for the very first
  (dead-render) response, and it runs BEFORE any `on_mount` hook, extra or
  built-in, for that same request/process. A host conn-level plug that sets
  this override must therefore run inside the host's OWN `:browser` pipeline
  (i.e. before `phoenix_kit_routes()`'s `pipe_through`), not appended after
  it — otherwise the dead-render renders in the site-wide default language
  while the on_mount-set override only takes effect for content resolved
  after mount, producing a visibly mixed-language initial page.
  """
  @spec put_request_default_language(String.t() | nil) :: :ok
  def put_request_default_language(nil) do
    Process.delete(@request_default_language_key)
    :ok
  end

  # Empty string is treated as "no override", matching the fallback
  # behavior for an unknown/disabled code. Without this clause,
  # `DialectMapper.extract_base("")` defaults to `"en"` (its documented
  # behavior for parsing possibly-blank Gettext locales elsewhere), which
  # would make an accidentally-blank override silently match any enabled
  # English dialect instead of falling back to the configured default —
  # a likely trap for a host plug that does e.g.
  # `Map.get(domain_map, host, "")` before calling this.
  def put_request_default_language(""), do: put_request_default_language(nil)

  def put_request_default_language(code) when is_binary(code) do
    Process.put(@request_default_language_key, code)
    :ok
  end

  @request_locale_key :phoenix_kit_request_locale

  @doc """
  Records the full dialect the current request or LiveView navigation
  resolved to (`"en-GB"`), on this process.

  The Gettext locale cannot stand in for it: core ships catalogues under
  bare base codes, so `"en-GB"` and `"en-US"` both put `"en"` there — and
  anything that stores or reads per-language CONTENT by that value mixes two
  co-enabled dialects up. Set next to the Gettext locale
  (`PhoenixKitWeb.Users.Auth.put_gettext_locale/1`), so it is present
  wherever that is, LiveComponents included.
  """
  @spec put_request_locale(String.t()) :: :ok
  def put_request_locale(dialect) when is_binary(dialect) do
    Process.put(@request_locale_key, dialect)
    :ok
  end

  @doc "The dialect `put_request_locale/1` recorded on this process, if any."
  @spec request_locale() :: String.t() | nil
  def request_locale, do: Process.get(@request_locale_key)

  @doc """
  Returns the request/process-scoped default-language override, if any.
  """
  @spec request_default_language() :: String.t() | nil
  def request_default_language, do: Process.get(@request_default_language_key)

  @doc """
  Returns true when public + admin URLs should omit the locale segment
  for the primary language.

  Site-wide setting (key `default_language_no_prefix`). When `true`,
  every URL generator that honors it — `Routes.path/1`,
  `Routes.admin_path/2`, the sitemap, publishing's HTML builders, the
  publishing canonical-redirect controller, and the publishing
  `RouterDispatch` rewriter — emits the primary language as the
  prefixless shape (`/admin/users`, `/blog/post`). When `false`, all
  generators emit the prefixed shape (`/en/admin/users`,
  `/en/blog/post`).

  Default: `false` (matches the historical publishing default and
  keeps existing installs' indexed URLs stable on upgrade). The
  setting can be migrated from the legacy
  `publishing_default_language_no_prefix` key — see `migrate_legacy/0`.
  """
  @spec default_language_no_prefix?() :: boolean()
  def default_language_no_prefix? do
    Settings.get_boolean_setting(@default_language_no_prefix_key, false)
  end

  @doc """
  Persists the `default_language_no_prefix` setting. Returns
  `{:ok, setting}` on success or `{:error, changeset}` on failure.
  """
  @spec set_default_language_no_prefix(boolean(), keyword()) ::
          {:ok, PhoenixKit.Settings.Setting.t()} | {:error, Ecto.Changeset.t()}
  def set_default_language_no_prefix(value, opts \\ []) when is_boolean(value) do
    Settings.update_boolean_setting(@default_language_no_prefix_key, value, history_opts(opts))
  end

  @doc """
  Returns the storage key used for the no-prefix setting. Exposed for
  the legacy-key migration in `PhoenixKit.Migration`; callers should
  prefer `default_language_no_prefix?/0`.
  """
  @spec default_language_no_prefix_key() :: String.t()
  def default_language_no_prefix_key, do: @default_language_no_prefix_key

  @doc """
  Boot- and mix-task-safe wrapper around `default_language_no_prefix?/0`.

  URL-emission call sites (`PhoenixKit.Utils.Routes`,
  `PhoenixKitWeb.Users.Auth`) need the setting before the application
  is fully up — during `mix phoenix_kit.install`, during host-app
  routing macros that execute at compile time, or when the Settings
  table simply doesn't exist yet. This wrapper:

    * Returns `false` during mix-task context (detected via the same
      sentinel `Routes.path/1` uses) so admin URL emission stays
      sensible without DB.
    * Rescues any other exception (DB unreachable, schema mismatch,
      cache miss) to `false` — the safer default since prefixed URLs
      resolve under both setting states.

  Use `default_language_no_prefix?/0` from runtime contexts where the
  DB is guaranteed reachable. Use this from boot/middleware contexts.
  """
  @spec prefixless_primary_safe?() :: boolean()
  def prefixless_primary_safe? do
    if mix_task_context?() do
      false
    else
      default_language_no_prefix?()
    end
  rescue
    _ -> false
  catch
    # A connection-pool failure EXITS rather than raising, so `rescue` alone
    # leaves this "safe" wrapper unsafe. The settings read is ETS-cached, so
    # the pool is only reached on a cache miss — which is why it surfaced as a
    # rare flake rather than a consistent failure.
    :exit, _ -> false
  end

  # Mirrors `PhoenixKit.Utils.Routes.mix_task_context?/0` — the
  # settings-cache-status sentinel is the same regardless of caller.
  defp mix_task_context? do
    case Process.get(:phoenix_kit_config_status) do
      nil -> false
      _ -> true
    end
  end

  @doc """
  Gets a specific language by its code.

  Returns the language map if found, or nil if not found.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_language("es-ES")
      %{"code" => "es-ES", "name" => "Spanish (Spain)", "is_enabled" => true}

      iex> PhoenixKit.Modules.Languages.get_language("invalid")
      nil
  """
  def get_language(code) when is_binary(code) do
    if enabled?() do
      get_languages()
      |> Enum.find(&(&1.code == code))
    else
      nil
    end
  end

  @doc """
  Gets a list of all language codes.

  Returns a list of language code strings.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_language_codes()
      ["en-US", "es-ES", "fr-FR"]
  """
  def get_language_codes do
    get_languages()
    |> Enum.map(& &1.code)
  end

  @doc """
  Gets a list of enabled language codes, sorted by position.

  Returns a list of enabled language code strings.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_enabled_language_codes()
      ["en-US", "es-ES"]
  """
  def get_enabled_language_codes do
    get_enabled_languages()
    |> Enum.map(& &1.code)
  end

  ## --- Display names ---

  @doc """
  The name to show a person for a language: `"English"` while it is the only
  enabled variant of its language, `"English (United States)"` once another
  variant of it (`en-GB`) is enabled too, so the two can be told apart.

  Every menu, switcher and label that shows an enabled language goes through
  this function (or `native_display_name/2`). A language's own code, its URL
  segment, `hreflang` and stored values never change. The list of every
  available language an admin picks from keeps the full name (`lang.name`).

  `lang_or_code` is a `%Language{}`, a map with `:code`/`"code"` and
  `:name`/`"name"` (`:native`/`"native"`), or a code. A code is looked up among
  the configured languages, then the predefined ones. A language whose code has
  no region (`"fr"`, `"ja"`) keeps its name as it is.

  The variants are counted among the enabled languages (a cached settings
  read, no query); with the multi-language switch off there are none, so the
  site's one language shows without its region. The `languages_always_show_region`
  setting (`always_show_region?/0`, Settings → Languages) turns the collapsing off.

  Options:

    * `:native` — the language's name in itself (`"Deutsch"`, `"Deutsch (Österreich)"`)
      instead of its English one; `native_display_name/2` is the shorthand
    * `:alongside` — other languages shown in the same list. Their variants
      count too, so a list holding `en-US` and `en-GB` keeps both regions even
      when only one of them is enabled
    * `:always_show_region` — overrides the setting

  ## Examples

      # en-US is the only English enabled
      iex> PhoenixKit.Modules.Languages.display_name("en-US")
      "English"

      # en-US and en-GB enabled
      iex> PhoenixKit.Modules.Languages.display_name("en-US")
      "English (United States)"
  """
  @spec display_name(Language.t() | map() | String.t() | nil, keyword()) :: String.t() | nil
  def display_name(lang_or_code, opts \\ [])

  def display_name(nil, _opts), do: nil

  def display_name(code, opts) when is_binary(code) do
    display_name(language_for_display(code), opts)
  end

  def display_name(lang, opts) when is_map(lang) do
    code = lang_field(lang, :code)
    full = full_display_name(lang, code, Keyword.get(opts, :native, false))

    if is_binary(code) and is_binary(full) and collapse_region?(code, opts) do
      strip_region(full)
    else
      full
    end
  end

  @doc """
  The name a language calls itself, by the rule of `display_name/2`:
  `"Deutsch"` while `de-DE` is the only German enabled,
  `"Deutsch (Deutschland)"` beside `de-AT`. Falls back to the English name
  when the language has no known native one. Takes the options of
  `display_name/2`.
  """
  @spec native_display_name(Language.t() | map() | String.t() | nil, keyword()) ::
          String.t() | nil
  def native_display_name(lang_or_code, opts \\ []),
    do: display_name(lang_or_code, Keyword.put(opts, :native, true))

  @doc """
  Whether language names always carry their region (the
  `languages_always_show_region` setting, default `false`). Off, the region is
  shown only when two variants of a language are enabled. A cached read.
  """
  @spec always_show_region?() :: boolean()
  def always_show_region? do
    Settings.get_boolean_setting(@always_show_region_key, false)
  end

  @doc """
  Saves the `languages_always_show_region` setting.
  """
  @spec set_always_show_region(boolean(), keyword()) ::
          {:ok, PhoenixKit.Settings.Setting.t()} | {:error, Ecto.Changeset.t()}
  def set_always_show_region(value, opts \\ []) when is_boolean(value) do
    Settings.update_boolean_setting(@always_show_region_key, value, history_opts(opts))
  end

  @doc "The storage key of `always_show_region?/0`."
  @spec always_show_region_key() :: String.t()
  def always_show_region_key, do: @always_show_region_key

  # The configured entry when there is one (it holds the name the site chose),
  # else the predefined one, else a bare code.
  defp language_for_display(code) do
    Enum.find(get_languages(), &(&1.code == code)) || get_predefined_language(code) ||
      %{code: code}
  end

  defp full_display_name(lang, code, native?) do
    predefined = if is_binary(code), do: get_available_language_by_code(code)
    name = lang_field(lang, :name) || (predefined && predefined.name) || code

    if native? do
      lang_field(lang, :native) || (predefined && predefined.native) || name
    else
      name
    end
  end

  defp collapse_region?(code, opts) do
    always? = Keyword.get_lazy(opts, :always_show_region, &always_show_region?/0)
    base = DialectMapper.extract_base(code)

    cond do
      always? -> false
      # No region in the code: its name has none to drop.
      String.downcase(code) == base -> false
      true -> variants_of(base, [code | List.wrap(Keyword.get(opts, :alongside, []))]) <= 1
    end
  end

  # How many distinct codes share `base`: the enabled ones, the language itself
  # and those listed alongside it.
  defp variants_of(base, alongside) do
    (get_enabled_languages() ++ alongside)
    |> Enum.map(&display_code/1)
    |> Enum.filter(&(is_binary(&1) and DialectMapper.extract_base(&1) == base))
    |> Enum.uniq()
    |> length()
  end

  defp display_code(code) when is_binary(code), do: code
  defp display_code(lang) when is_map(lang), do: lang_field(lang, :code)
  defp display_code(_), do: nil

  # "English (United States)" -> "English", "Deutsch (Österreich)" -> "Deutsch";
  # full-width brackets too. A name that is all bracket keeps itself.
  defp strip_region(name) do
    case name |> String.split(["(", "（"], parts: 2) |> hd() |> String.trim() do
      "" -> name
      short -> short
    end
  end

  defp lang_field(lang, key) when is_struct(lang), do: Map.get(lang, key)
  defp lang_field(lang, key), do: Map.get(lang, key) || Map.get(lang, Atom.to_string(key))

  @doc """
  Gets enabled language codes for locale-based routing.

  Returns a list of enabled language codes that can be used in URL routing.
  Falls back to the primary language (`primary_language_code/0`) when
  multi-language support is off.

  ## Examples

      iex> PhoenixKit.Modules.Languages.enabled_locale_codes()
      ["en-US", "es-ES", "fr-FR"]

      # When system is disabled:
      iex> PhoenixKit.Modules.Languages.enabled_locale_codes()
      ["en-US"]
  """
  def enabled_locale_codes do
    # Return enabled language codes from the frontend language module only
    # Admin navbar languages are managed separately in settings
    if enabled?() do
      codes = get_enabled_language_codes()
      # Ensure we always have at least the primary language as a fallback
      if Enum.empty?(codes), do: [primary_language_code()], else: codes
    else
      [primary_language_code()]
    end
  end

  @doc """
  The locale segment a URL carries for `locale`.

  URLs carry base codes (`/en/`). A full dialect appears in a URL only when it
  is an enabled dialect that does not own its base's URLs — a sibling such as
  `en-GB` next to an `en-US` that `/en/` already serves — and then as its
  lowercase full code (`"en-gb"`), the shape publishing's sibling URLs use.
  Every other dialect (its base's only or primary enabled dialect, or one that
  is not enabled) maps to its base code. A code without a region is returned
  unchanged.

  A dialect owns its base's URLs when `/<base>/` resolves to it everywhere:
  in core (the base's default dialect when enabled, otherwise the first
  enabled one alphabetically — `PhoenixKitWeb.Users.Auth`'s active-dialect
  rule) and in content (the primary language when it has this base,
  otherwise the base's first enabled dialect by position). Where the two
  disagree no dialect owns the base, and each keeps its own full-code URL.

  ## Examples

      # en-US is the only enabled English dialect
      iex> PhoenixKit.Modules.Languages.url_locale_segment("en-US")
      "en"

      # en-US (primary) and en-GB are both enabled
      iex> PhoenixKit.Modules.Languages.url_locale_segment("en-GB")
      "en-gb"
  """
  @spec url_locale_segment(String.t()) :: String.t()
  def url_locale_segment(locale) when is_binary(locale) do
    case resolve_url_locale(locale) do
      {:base, base} -> base
      {:sibling, dialect} -> String.downcase(dialect)
    end
  end

  @doc """
  The rule behind `url_locale_segment/1`, with the matched dialect kept in
  its stored case: `{:sibling, "en-GB"}` for an enabled sibling dialect that
  its lowercase full code addresses, otherwise `{:base, base}` — the base
  code for a full dialect, the locale itself for a code without a region.

  Reads the languages setting once per call.
  """
  @spec resolve_url_locale(String.t()) :: {:base, String.t()} | {:sibling, String.t()}
  def resolve_url_locale(locale) when is_binary(locale) do
    if String.contains?(locale, "-") do
      base = DialectMapper.extract_base(locale)
      down = String.downcase(locale)
      languages = get_languages()

      of_base =
        languages
        |> Enum.filter(&(&1.is_enabled and DialectMapper.extract_base(&1.code) == base))
        |> Enum.sort_by(& &1.position)
        |> Enum.map(& &1.code)

      case Enum.find(of_base, &(String.downcase(&1) == down)) do
        nil ->
          {:base, base}

        dialect ->
          primary = code_or_stored_default(default_language_in(languages))

          if owns_base_urls?(dialect, base, of_base, primary),
            do: {:base, base},
            else: {:sibling, dialect}
      end
    else
      {:base, locale}
    end
  end

  # `of_base` is the base's enabled codes in position order; `primary` is
  # `configured_primary_language_code/0`, read from the same languages list.
  defp owns_base_urls?(dialect, base, of_base, primary) do
    default = DialectMapper.resolve_dialect(base)
    core_owner = if default in of_base, do: default, else: of_base |> Enum.sort() |> hd()

    # A bare `en` next to `en-US` is not counted here; publishing counts it as a sibling.
    dialects = Enum.filter(of_base, &String.contains?(&1, "-"))
    content_owner = if primary in dialects, do: primary, else: List.first(dialects)

    dialect == core_owner and dialect == content_owner
  end

  @doc """
  Gets the legacy language preview list.

  Returns the configured languages if the module is enabled.
  Otherwise, returns the hardcoded preview defaults. The admin Languages page
  now uses `get_languages/0`; this helper retains its behavior for existing callers.

  ⚠️ **Not a list to offer a visitor.** With the module off, the defaults are
  languages the site does not serve (`enabled_locale_codes/0` is just the default
  locale), so a switcher built from them links to routes that do not exist. A menu
  or switcher takes `get_enabled_languages/0`, which is empty while the module is off.

  ## Examples

      # When enabled (any number of languages)
      iex> PhoenixKit.Modules.Languages.get_display_languages()
      [%{"code" => "en-US", "name" => "English (United States)", ...}]

      # When disabled
      iex> PhoenixKit.Modules.Languages.get_display_languages()
      [%{"code" => "en-US", ...}, %{"code" => "es-ES", ...}, ...]  # Preview defaults
  """
  def get_display_languages do
    if enabled?() do
      # Show configured languages when enabled (even if just 1)
      get_languages()
    else
      # Show default languages when disabled
      @default_languages
    end
  end

  @doc """
  Checks if currently in configured mode (showing user-configured languages vs defaults).

  Returns true if the module is enabled and has 2+ configured languages.
  Returns false if showing the default top 10 languages.

  ## Examples

      iex> PhoenixKit.Modules.Languages.in_configured_mode?()
      true  # When enabled with 2+ languages

      iex> PhoenixKit.Modules.Languages.in_configured_mode?()
      false  # When disabled or only 1 language
  """
  def in_configured_mode? do
    enabled?() and length(get_languages()) >= 2
  end

  @doc """
  Checks if a language code is valid (exists in configuration).

  Returns true if the language exists, false otherwise.

  ## Examples

      iex> PhoenixKit.Modules.Languages.valid_language?("es-ES")
      true

      iex> PhoenixKit.Modules.Languages.valid_language?("invalid")
      false
  """
  def valid_language?(code) when is_binary(code) do
    not is_nil(get_language(code))
  end

  @doc """
  Checks if a language is enabled.

  Returns true if the language exists and is enabled, false otherwise.

  ## Examples

      iex> PhoenixKit.Modules.Languages.language_enabled?("es-ES")
      true

      iex> PhoenixKit.Modules.Languages.language_enabled?("disabled_lang")
      false
  """
  def language_enabled?(code) when is_binary(code) do
    enabled?() &&
      case get_language(code) do
        %Language{is_enabled: true} -> true
        _ -> false
      end
  end

  @doc """
  Gets the default popular languages for admin panel display.

  Returns a list of the most commonly used language codes that should
  be available in the admin panel language selector.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_default_language_codes()
      ["en-US", "es-ES", "fr-FR", "de-DE", "pt-BR", "it", "nl", "ru", "ja", "ko", "zh", "ar", "et"]
  """
  def get_default_language_codes do
    @default_languages
    |> Enum.map(& &1.code)
  end

  @doc """
  Gets all available predefined languages.

  Returns the complete list of languages that can be added to the system.
  This list is used to populate dropdown selections.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_available_languages()
      [%{code: "en-US", name: "English (United States)", native: "English (US)", flag: "🇺🇸"}, ...]
  """
  # Cache key for memoized language data (static, never changes at runtime)
  @available_languages_cache_key :phoenix_kit_available_languages_cache
  @available_languages_map_cache_key :phoenix_kit_available_languages_map_cache

  def get_available_languages do
    # Use cached version if available (static data, never changes at runtime)
    case :persistent_term.get(@available_languages_cache_key, :not_cached) do
      :not_cached ->
        languages = build_available_languages()
        :persistent_term.put(@available_languages_cache_key, languages)
        languages

      cached ->
        cached
    end
  end

  @doc """
  Gets a language by code with O(1) lookup from cached map.
  Returns nil if not found.
  """
  def get_available_language_by_code(code) do
    map = get_available_languages_map()
    Map.get(map, code)
  end

  # Returns a map of code => language for O(1) lookups
  defp get_available_languages_map do
    case :persistent_term.get(@available_languages_map_cache_key, :not_cached) do
      :not_cached ->
        languages = get_available_languages()
        map = Map.new(languages, fn lang -> {lang.code, lang} end)
        :persistent_term.put(@available_languages_map_cache_key, map)
        map

      cached ->
        cached
    end
  end

  # Builds the language list (called once, then cached)
  defp build_available_languages do
    BeamLabCountries.Languages.all_locales()
    |> Enum.map(fn locale ->
      %Language{
        code: locale.code,
        name: locale.name,
        native: locale.native_name,
        flag: locale.flag,
        countries: BeamLabCountries.Languages.country_names_for_language(locale.base_code)
      }
    end)
  end

  @doc """
  Gets available languages for selection (excludes already added languages).

  Returns languages that can be added to the system, filtered to exclude
  languages that have already been configured.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_available_languages_for_selection()
      [%{code: "es-ES", name: "Spanish (Spain)", native: "Español (España)", flag: "🇪🇸"}, ...]
  """
  def get_available_languages_for_selection do
    all_languages = get_available_languages()

    if enabled?() do
      current_codes = get_languages() |> Enum.map(& &1.code)

      all_languages
      |> Enum.reject(fn lang -> lang.code in current_codes end)
    else
      all_languages
    end
  end

  @doc """
  Gets a predefined language by code.

  Returns the language definition from the available languages list.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_predefined_language("es-ES")
      %{code: "es-ES", name: "Spanish (Spain)", native: "Español (España)", flag: "🇪🇸"}

      iex> PhoenixKit.Modules.Languages.get_predefined_language("invalid")
      nil
  """
  def get_predefined_language(code) when is_binary(code) do
    case BeamLabCountries.Languages.get_locale(code) do
      nil ->
        nil

      locale ->
        %Language{
          code: locale.code,
          name: locale.name,
          native: locale.native_name,
          flag: locale.flag,
          countries: BeamLabCountries.Languages.country_names_for_language(locale.base_code)
        }
    end
  end

  @doc """
  Gets all available languages grouped by continent, then by country.

  Returns a list of {continent, countries} tuples where countries is a list of
  {country, flag, languages} tuples. Sorted alphabetically by continent and country.
  Only shows languages that are actually used in each country based on the
  `language_locales` field from BeamLabCountries.

  ## Examples

      iex> PhoenixKit.Modules.Languages.get_languages_grouped_by_continent()
      [
        {"Africa", [{"South Africa", "🇿🇦", [%{code: "en-ZA", ...}]}, ...]},
        {"Asia", [{"China", "🇨🇳", [%{code: "zh-CN", ...}]}, ...]},
        {"Europe", [{"Germany", "🇩🇪", [%{code: "de-DE", ...}]}, ...]},
        ...
      ]
  """
  def get_languages_grouped_by_continent do
    get_available_languages()
    |> Enum.flat_map(fn lang ->
      base_map = normalize_language_map(lang)

      # Create one entry per country for this language
      Enum.map(lang.countries, fn country ->
        Map.put(base_map, :country, country)
      end)
    end)
    |> Enum.group_by(& &1.country)
    |> Enum.map(fn {country, languages} ->
      # Get country data from BeamLabCountries
      country_data = BeamLabCountries.get_by(:name, country)
      continent = if country_data, do: country_data.continent, else: "Other"
      country_flag = if country_data, do: country_data.flag, else: "🌐"

      # Filter languages based on language_locales if available
      filtered_languages = filter_languages_by_locale(languages, country_data)

      {continent, country, country_flag, Enum.sort_by(filtered_languages, & &1.name)}
    end)
    |> Enum.reject(fn {_, _, _, langs} -> langs == [] end)
    |> Enum.group_by(fn {continent, _, _, _} -> continent end)
    |> Enum.sort_by(fn {continent, _} -> continent end)
    |> Enum.map(fn {continent, countries} ->
      sorted_countries =
        countries
        |> Enum.map(fn {_, country, flag, langs} -> {country, flag, langs} end)
        |> Enum.sort_by(fn {country, _, _} -> country end)

      {continent, sorted_countries}
    end)
  end

  defp normalize_language_map(%Language{} = lang), do: Map.from_struct(lang)
  defp normalize_language_map(lang) when is_map(lang), do: lang

  # Filter languages based on country's languages_official and language_locales
  # - languages_official: determines WHICH languages to show (e.g., ["fr"] for France)
  # - language_locales: determines which SPECIFIC LOCALE to use (e.g., %{en: "en-GB"})
  defp filter_languages_by_locale(languages, nil), do: languages

  defp filter_languages_by_locale(languages, country_data) do
    languages_spoken = country_data.languages_official || []
    language_locales = country_data.language_locales || %{}

    if languages_spoken == [] do
      languages
    else
      languages_spoken
      |> Enum.map(&find_language_for_code(languages, &1, language_locales))
      |> Enum.reject(&is_nil/1)
    end
  end

  # Find the appropriate language for a given code, using specific locale if available
  defp find_language_for_code(languages, lang_code, language_locales) do
    locale_code = Map.get(language_locales, String.to_atom(lang_code), lang_code)
    Enum.find(languages, fn lang -> lang.code == locale_code end)
  end

  @doc """
  Adds a predefined language to the module by language code.

  Takes a language code and adds the corresponding predefined language
  to the module configuration. Only languages from the predefined list
  can be added.

  ## Examples

      iex> PhoenixKit.Modules.Languages.add_language("es-ES")
      {:ok, updated_config}

      iex> PhoenixKit.Modules.Languages.add_language("en-US")  # if already exists
      {:error, "Language already exists"}

      iex> PhoenixKit.Modules.Languages.add_language("invalid")
      {:error, "Language not found in available languages"}
  """
  def add_language(code, opts \\ []) when is_binary(code) do
    # Check if language exists in predefined list
    case get_predefined_language(code) do
      nil ->
        {:error, "Language not found in available languages"}

      predefined_lang ->
        change_config(opts, &add_predefined_language(&1, code, predefined_lang))
    end
  end

  defp add_predefined_language(current_config, code, predefined_lang) do
    current_languages = Map.get(current_config, "languages", [])

    # Check if language code already exists
    if Enum.any?(current_languages, &(&1["code"] == code)) do
      {:error, "Language already exists"}
    else
      # Create new language from predefined data
      new_language = %{
        "code" => predefined_lang.code,
        "name" => predefined_lang.name,
        "is_default" => false,
        "is_enabled" => true
      }

      # Add new language to the end of the list
      final_languages = current_languages ++ [new_language]
      {:ok, Map.put(current_config, "languages", final_languages)}
    end
  end

  @doc """
  Updates an existing language in the system.

  Takes a language code and map of attributes to update.

  ## Examples

      iex> PhoenixKit.Modules.Languages.update_language("es-ES", %{name: "Español"})
      {:ok, updated_config}

      iex> PhoenixKit.Modules.Languages.update_language("nonexistent", %{name: "Test"})
      {:error, "Language not found"}
  """
  def update_language(code, attrs, opts \\ []) when is_binary(code) and is_map(attrs) do
    change_config(opts, fn current_config ->
      current_languages = Map.get(current_config, "languages", [])

      case Enum.find_index(current_languages, &(&1["code"] == code)) do
        nil ->
          {:error, "Language not found"}

        index ->
          do_update_language_at_index(current_config, current_languages, index, attrs)
      end
    end)
  end

  @doc """
  Removes a language from the system.

  Cannot remove the default language or the last remaining language.

  ## Examples

      iex> PhoenixKit.Modules.Languages.remove_language("es-ES")
      {:ok, updated_config}

      iex> PhoenixKit.Modules.Languages.remove_language("en-US")  # if it's default
      {:error, "Cannot remove default language"}
  """
  def remove_language(code, opts \\ []) when is_binary(code) do
    change_config(opts, &remove_from_config(&1, code))
  end

  defp remove_from_config(current_config, code) do
    current_languages = Map.get(current_config, "languages", [])

    language_to_remove = Enum.find(current_languages, &(&1["code"] == code))

    cond do
      is_nil(language_to_remove) ->
        {:error, "Language not found"}

      language_to_remove["is_default"] ->
        {:error, "Cannot remove default language"}

      length(current_languages) <= 1 ->
        {:error, "Cannot remove the last language"}

      true ->
        updated_languages = Enum.reject(current_languages, &(&1["code"] == code))
        {:ok, Map.put(current_config, "languages", updated_languages)}
    end
  end

  @doc """
  Sets a new default language.

  Removes default status from all other languages and sets the specified language as default.

  ## Examples

      iex> PhoenixKit.Modules.Languages.set_default_language("es-ES")
      {:ok, updated_config}

      iex> PhoenixKit.Modules.Languages.set_default_language("nonexistent")
      {:error, "Language not found"}
  """
  def set_default_language(code, opts \\ []) when is_binary(code) do
    update_language(code, %{"is_default" => true}, opts)
  end

  @doc """
  Enables a specific language.

  ## Examples

      iex> PhoenixKit.Modules.Languages.enable_language("es-ES")
      {:ok, updated_config}
  """
  def enable_language(code, opts \\ []) when is_binary(code) do
    update_language(code, %{"is_enabled" => true}, opts)
  end

  @doc """
  Disables a specific language.

  Cannot disable the default language.

  ## Examples

      iex> PhoenixKit.Modules.Languages.disable_language("es-ES")
      {:ok, updated_config}

      iex> PhoenixKit.Modules.Languages.disable_language("en-US")  # if it's default
      {:error, "Cannot disable default language"}
  """
  def disable_language(code, opts \\ []) when is_binary(code) do
    change_config(opts, fn current_config ->
      current_languages = Map.get(current_config, "languages", [])

      case Enum.find_index(current_languages, &(&1["code"] == code)) do
        nil ->
          {:error, "Language not found"}

        index ->
          if Enum.at(current_languages, index)["is_default"] do
            {:error, "Cannot disable default language"}
          else
            do_update_language_at_index(current_config, current_languages, index, %{
              "is_enabled" => false
            })
          end
      end
    end)
  end

  @doc """
  Moves a language up one position in the array.

  Moves the language one index earlier in the languages array. Cannot move the first language up.

  ## Examples

      iex> PhoenixKit.Modules.Languages.move_language_up("es-ES")
      {:ok, updated_config}

      iex> PhoenixKit.Modules.Languages.move_language_up("en-US")  # if first in array
      {:error, "Language is already at the top"}
  """
  def move_language_up(code, opts \\ []) when is_binary(code) do
    change_config(opts, &move_up_in_config(&1, code))
  end

  defp move_up_in_config(current_config, code) do
    current_languages = Map.get(current_config, "languages", [])

    # Find the index of the language to move
    current_index = Enum.find_index(current_languages, &(&1["code"] == code))

    if current_index do
      if current_index == 0 do
        {:error, "Language is already at the top"}
      else
        # Swap with the previous element in the array
        updated_languages =
          current_languages
          |> List.update_at(current_index, fn _ ->
            Enum.at(current_languages, current_index - 1)
          end)
          |> List.update_at(current_index - 1, fn _ ->
            Enum.at(current_languages, current_index)
          end)

        {:ok, Map.put(current_config, "languages", updated_languages)}
      end
    else
      {:error, "Language not found"}
    end
  end

  @doc """
  Moves a language down one position in the array.

  Moves the language one index later in the languages array. Cannot move the last language down.

  ## Examples

      iex> PhoenixKit.Modules.Languages.move_language_down("en-US")
      {:ok, updated_config}

      iex> PhoenixKit.Modules.Languages.move_language_down("es-ES")  # if last in array
      {:error, "Language is already at the bottom"}
  """
  def move_language_down(code, opts \\ []) when is_binary(code) do
    change_config(opts, &move_down_in_config(&1, code))
  end

  defp move_down_in_config(current_config, code) do
    current_languages = Map.get(current_config, "languages", [])

    # Find the index of the language to move
    current_index = Enum.find_index(current_languages, &(&1["code"] == code))

    if current_index do
      max_index = length(current_languages) - 1

      if current_index == max_index do
        {:error, "Language is already at the bottom"}
      else
        # Swap with the next element in the array
        updated_languages =
          current_languages
          |> List.update_at(current_index, fn _ ->
            Enum.at(current_languages, current_index + 1)
          end)
          |> List.update_at(current_index + 1, fn _ ->
            Enum.at(current_languages, current_index)
          end)

        {:ok, Map.put(current_config, "languages", updated_languages)}
      end
    else
      {:error, "Language not found"}
    end
  end

  @doc """
  Reorders languages to match the given list of codes.

  Languages not in `ordered_codes` keep their current position at the end.
  """
  def reorder_languages(ordered_codes, opts \\ []) when is_list(ordered_codes) do
    change_config(opts, &reorder_config(&1, ordered_codes))
  end

  defp reorder_config(current_config, ordered_codes) do
    current_languages = Map.get(current_config, "languages", [])

    lang_by_code = Map.new(current_languages, &{&1["code"], &1})
    ordered_set = MapSet.new(ordered_codes)

    ordered =
      ordered_codes
      |> Enum.uniq()
      |> Enum.map(&Map.get(lang_by_code, &1))
      |> Enum.reject(&is_nil/1)

    remaining = Enum.reject(current_languages, &MapSet.member?(ordered_set, &1["code"]))

    updated_languages = ordered ++ remaining
    {:ok, Map.put(current_config, "languages", updated_languages)}
  end

  ## --- Private Helper Functions ---

  # Update a language at a specific index with proper default handling
  defp do_update_language_at_index(current_config, current_languages, index, attrs) do
    # Update the language
    current_language = Enum.at(current_languages, index)
    updated_language = Map.merge(current_language, stringify_keys(attrs))

    # If setting as default, remove default from other languages
    updated_languages =
      if updated_language["is_default"] do
        update_languages_with_new_default(current_languages, index, updated_language)
      else
        List.replace_at(current_languages, index, updated_language)
      end

    {:ok, Map.put(current_config, "languages", updated_languages)}
  end

  # Every change to the language list reads the stored configuration under the
  # setting's row lock and writes it in the same transaction
  # (`Settings.modify_json_setting_with_module/4`), so two admins changing
  # languages at the same moment never lose one of the changes. `fun` gets the
  # configuration and returns `{:ok, config}` or `{:error, reason}`. `opts`
  # carries the actor for the settings history (`:actor_uuid`, `:source`).
  defp change_config(opts, fun) do
    result =
      Settings.modify_json_setting_with_module(
        @config_key,
        @module_name,
        fn stored ->
          case fun.(config_or_default(stored)) do
            {:ok, config} -> config
            {:error, reason} -> {:error, reason}
          end
        end,
        history_opts(opts)
      )

    case result do
      {:ok, %Setting{value_json: config}} -> {:ok, config}
      {:error, reason} -> {:error, reason}
    end
  end

  defp config_or_default(%{} = stored), do: stored
  defp config_or_default(_), do: @default_config

  defp history_opts(opts), do: Keyword.take(opts, [:actor_uuid, :source])

  # Update languages list when setting a new default language
  defp update_languages_with_new_default(current_languages, index, updated_language) do
    current_languages
    |> List.replace_at(index, updated_language)
    |> Enum.with_index()
    |> Enum.map(fn {lang, idx} ->
      if idx != index, do: Map.put(lang, "is_default", false), else: lang
    end)
  end

  # Convert atom keys to string keys for JSON storage
  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      {key, value} -> {key, value}
    end)
  end
end
