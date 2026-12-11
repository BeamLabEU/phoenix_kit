# Languages

PhoenixKit's Languages feature provides multi-language support with a two-tier locale system (base codes for URLs, full dialects for translations). It provides a unified language configuration used across the whole app: the public-facing language switcher, the pre-login language dropdown on the auth pages (sign-in, registration and the rest; it can be hidden by the `auth_language_switcher_enabled` setting, Settings → Authorization → Login Page Branding), and the Language section inside the admin panel's user (avatar) menu. The admin header no longer has a separate globe switcher — admins change locale from the user avatar menu.

## Core, with one switch

Languages is **core and always on** — not a toggleable feature module. It has no card on the Modules page, is not in `PhoenixKit.ModuleRegistry`, and `languages` is a core permission key (so its settings page stays reachable). What an admin turns on or off, with the first card on **Admin → Settings → Languages**, is *multi-language support for the site* (`Languages.enabled?/0`):

| Switch | The site |
|--------|----------|
| **Off** (default) | Single-language: serves its **primary language** (`primary_language_code/0`) only, and **no URL carries a locale segment** — a request with one is redirected (302) to the clean path. `get_languages/0` and `get_enabled_languages/0` are `[]`, `enabled_locale_codes/0` is just the primary, and **no menu or switcher offers a language**. The page shows the switch and the "Primary language & URLs" card. |
| **On** | Routes and offers the configured languages. Turning it on restores the saved configuration; on first use it seeds the primary language and turns `default_language_no_prefix` on (unless that setting was ever saved), so the site keeps its clean URLs. Turning it off keeps the configured list. |

### The primary language

`Languages.primary_language_code/0` is the site's language whether the switch is on or off — use it instead of `get_default_language/0` plus a fallback of your own (that function is `nil` while the switch is off). It resolves: the request-scoped override and the configured default (switch on) → the default stored in `languages_config` (kept while off; `set_primary_language/1` writes it) → the runtime `config :phoenix_kit, default_locale` (default `"en-US"`). `Settings.get_content_language/0` and `Routes.get_default_admin_locale/0` read it.

`Languages.single_language?/0` (`single_language_safe?/0` for URL emission) is the switch-off test. Locale-routing rules for both modes: `guides/locale-routing.md`. A host's own `/:locale` pages: `PhoenixKitWeb.Plugs.HostLocale` and `PhoenixKit.I18n` (same guide, "Host locale routes").

⚠️ **A menu or switcher reads `get_enabled_languages/0`, never `get_display_languages/0`.** The latter returns hardcoded defaults while the switch is off (a legacy preview list) — languages the site does not serve, so a switcher built from it links to routes that do not exist.

## Quick Links

- **Admin Interface**: `/{prefix}/admin/settings/languages`
- **Switch on / off**: `PhoenixKit.Modules.Languages.enable_system/0` / `disable_system/0`
- **Check Status**: `PhoenixKit.Modules.Languages.enabled?/0`
- **Get Primary Language**: `PhoenixKit.Modules.Languages.get_default_language/0`
- **Get the languages the site serves**: `PhoenixKit.Modules.Languages.get_enabled_languages/0`

## Storage Details

**Important**: Language configuration is stored in the `phoenix_kit_settings` table using the `value_json` column (not `value`).

| Setting Key | Column | Description |
|-------------|--------|-------------|
| `languages_enabled` | `value` | Boolean flag (`true`/`false`) |
| `languages_config` | `value_json` | JSON with `{"languages": [...]}` structure |

### Querying Configuration

**From within the application** (recommended):

```elixir
# Get all configured languages (empty while the switch is off)
PhoenixKit.Modules.Languages.get_languages()

# Get the default/primary language
PhoenixKit.Modules.Languages.get_default_language()
# => %Language{code: "en-US", name: "English (United States)", is_default: true, is_enabled: true}

# Get the primary language code for Publishing module
PhoenixKit.Settings.get_content_language()
# => "en"

# Check if multi-language support is switched on
PhoenixKit.Modules.Languages.enabled?()
# => true
```

**Direct database query** (for debugging):

```sql
-- Check if enabled
SELECT value FROM phoenix_kit_settings WHERE key = 'languages_enabled';

-- Get full configuration (note: value_json, not value)
SELECT value_json FROM phoenix_kit_settings WHERE key = 'languages_config';

```

## Language Configuration Structure

Each language in `languages_config` has this structure:

```json
{
  "languages": [
    {
      "code": "en",
      "name": "English",
      "is_default": true,
      "is_enabled": true,
      "position": 0
    },
    {
      "code": "sq",
      "name": "Albanian",
      "is_default": false,
      "is_enabled": true,
      "position": 1
    }
  ]
}
```

## Two-Tier Locale System

The module uses two types of language codes:

| Type | Example | Used For |
|------|---------|----------|
| **Base codes** | `en`, `es`, `fr` | URLs (SEO-friendly) |
| **Full dialect codes** | `en-US`, `es-ES`, `fr-FR` | Gettext translations |

### Default Dialect Mapping

| Base | Default Dialect |
|------|-----------------|
| `en` | `en-US` |
| `es` | `es-ES` |
| `pt` | `pt-BR` |
| `zh` | `zh-CN` |
| `de` | `de-DE` |
| `fr` | `fr-FR` |

### DialectMapper Functions

```elixir
alias PhoenixKit.Modules.Languages.DialectMapper

DialectMapper.extract_base("en-US")           # => "en"
DialectMapper.base_to_dialect("en")           # => "en-US"
DialectMapper.resolve_dialect("en")           # => "en-US" (URL-driven; base -> default dialect)
```

## Key API Functions

### System Management

```elixir
Languages.enable_system()    # Enable (first use: the primary language, prefixless)
Languages.disable_system()   # Disable (preserves config)
Languages.enabled?()         # Check if enabled
```

### Query Functions

```elixir
Languages.get_languages()              # All configured languages
Languages.get_enabled_languages()      # Only enabled, sorted by position
Languages.get_default_language()       # Language with is_default: true (nil while off)
Languages.primary_language_code()      # The site's language, switch on or off
Languages.single_language?()           # Switch off: no locale segment in URLs
Languages.get_display_languages()      # Configured (if enabled) or top 12 defaults
Languages.get_language("es-ES")        # Specific language by code
Languages.enabled_locale_codes()       # For URL routing
```

### Management Functions

```elixir
Languages.add_language("es-ES")           # Add from predefined list
Languages.remove_language("es-ES")        # Remove (not if default or last)
Languages.set_default_language("es-ES")   # Change default
Languages.set_primary_language("uk")      # Change default, switch on or off (adds it if missing)
Languages.enable_language("fr-FR")        # Reactivate disabled
Languages.disable_language("de-DE")       # Hide from frontend
Languages.move_language_up("es-ES")       # Reorder
Languages.move_language_down("es-ES")     # Reorder
```

## Language Struct

All public functions return `%Language{}` structs (not plain maps):

```elixir
lang = Languages.get_default_language()
lang.code       #=> "en-US"
lang.name       #=> "English (United States)"
lang.native     #=> "English (US)"
lang.flag       #=> "🇺🇸"
lang.is_default #=> true
lang.is_enabled #=> true
lang.countries  #=> ["Australia", "Canada", "United States", ...]
```

See `PhoenixKit.Modules.Languages.Language` for the full struct definition.

## Display Names

Show an enabled language with `Languages.display_name/2` (English name) or
`Languages.native_display_name/2` (its own name), never `lang.name` /
`lang.native`. While a language is the only enabled variant of its language the
region is dropped ("English", "Deutsch"); with two variants enabled (en-US and
en-GB) both keep it ("English (United States)", "English (UK)"). A code with no
region ("fr", "ja") keeps its name. The setting `languages_always_show_region`
(Settings → Languages, "Always show the language region", default off;
`always_show_region?/0`) keeps every region. Variants are counted among the
enabled languages (cached settings reads, no query); `alongside:` adds a list's
own languages to the count. `PhoenixKit.I18n` maps carry the results as
`:label` / `:native_label`. The list of every available language on the
Languages page keeps full names: there they tell the variants apart.

```elixir
Languages.display_name("en-US")         #=> "English"  (en-GB not enabled)
Languages.native_display_name("de-AT")  #=> "Deutsch (Österreich)"  (de-DE enabled too)
```

## Continent Grouping

When more than 7 languages are enabled, the language switcher automatically shows a two-step interface:

1. User selects a continent from the list
2. User selects a language within that continent

This uses the same continent data as the admin settings page (`get_languages_grouped_by_continent/0`). Languages may appear under multiple continents if spoken in countries across regions.

```elixir
# Get enabled languages organized by continent
Languages.get_enabled_languages_by_continent()
# => [{"Asia", [%{code: "ja", ...}, %{code: "ko", ...}]}, {"Europe", [%{code: "de-DE", ...}]}, ...]
```

The threshold is configurable via the `continent_threshold` attribute on the switcher component (default: 7).

## Language Switcher Components

```heex
<%!-- Dropdown (recommended) — auto-groups by continent when >7 languages --%>
<.language_switcher_dropdown current_locale={@current_locale} />

<%!-- With custom threshold --%>
<.language_switcher_dropdown current_locale={@current_locale} continent_threshold={5} />

<%!-- Button group --%>
<.language_switcher_buttons current_locale={@current_locale} />

<%!-- Inline text --%>
<.language_switcher_inline current_locale={@current_locale} />
```

## Integration with Entities Module

The Entities module uses Languages for **multi-language content storage**. When 2+ languages are enabled, all entity data automatically supports multilang.

### How It Works

1. `PhoenixKit.Utils.Multilang.enabled?/0` checks if Languages has 2+ enabled languages
2. `Multilang.primary_language/0` reads `Languages.get_default_language()`
3. `Multilang.enabled_languages/0` reads `Languages.get_enabled_language_codes()`
4. Entity data JSONB is structured by language code (e.g., `"en-US"`, `"es-ES"`)

### Programmatic Translation Setup

```elixir
# 1. Enable languages
PhoenixKit.Modules.Languages.enable_system()
PhoenixKit.Modules.Languages.add_language("es-ES")
PhoenixKit.Modules.Languages.add_language("fr-FR")

# 2. Multilang is now active — use the convenience API
alias PhoenixKitEntities.EntityData

record = EntityData.get(uuid)
EntityData.set_translation(record, "es-ES", %{"name" => "Producto"})
EntityData.set_title_translation(record, "es-ES", "Mi Producto")
```

### Primary Language Changes

When `Languages.set_default_language/1` is called, existing entity data records lazily re-key on next edit. The new primary is promoted to have all fields. See `lib/modules/entities/OVERVIEW.md` for full details.

### Key Dependency

The Entities Multilang module gracefully degrades when Languages is unavailable — it uses `Code.ensure_loaded?/1` checks and falls back to `"en-US"` as the default language.

---

## Integration with Publishing Module

The Publishing module uses Languages for:

1. **Primary Language**: `PhoenixKit.Settings.get_content_language()` returns the default language code
2. **Multi-language URLs**: `/en/blog/post` vs `/es/blog/post`
3. **Per-post primary_language**: Stored in `.phk` file metadata
4. **Language detection**: Determines if URL segment is language or blog slug

## Legacy Migration

Older versions of PhoenixKit used a separate `admin_languages` setting for the admin panel language switcher. This has been unified — both admin and public-facing switchers now use `languages_config`.

On application startup, `normalize_language_settings/0` runs automatically to merge any languages from the old `admin_languages` setting into the unified config, then clears the old setting. This is idempotent and a no-op if already migrated.

## Troubleshooting

### Languages show empty in database but work in app

The configuration is stored in `value_json` column, not `value`. Query with:

```sql
SELECT value_json FROM phoenix_kit_settings WHERE key = 'languages_config';
```

Or use the application API:

```elixir
PhoenixKit.Modules.Languages.get_languages()
```

### Switch on but no languages showing

Check if `languages_config` has the `{"languages": [...]}` structure:

```elixir
PhoenixKit.Settings.get_json_setting("languages_config", nil)
```

### Primary language returns nil

`Languages.get_default_language()` is `nil` while the switch is off — use `Languages.primary_language_code/0`, which never is. With the switch on, ensure at least one language has `"is_default": true` in the config.
