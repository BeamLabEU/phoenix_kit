defmodule PhoenixKit.Dashboard.SettingsCatalog do
  @moduledoc """
  What each core settings page changes, for the Settings overview and its
  search (`/admin/settings`, `PhoenixKitWeb.Live.Settings.Overview`).

  A settings tab says what is behind it in its own `metadata`, and the overview
  reads nothing else, so a page of a module or of the host application is
  listed and found the same way as a core one:

      Tab.new!(
        id: :admin_settings_bookings,
        label: "Bookings",
        path: "bookings",
        parent: :admin_settings,
        permission: "bookings",
        gettext_backend: MyModule.Gettext,
        metadata: %{
          description: "Opening hours, slots and reminders",
          keywords: "calendar appointments",
          search: [
            %{label: "Opening hours", tab: "hours", items: ["Time zone", "Closed days"]},
            %{label: "Reminders", path: "bookings/reminders", keywords: "sms email"}
          ]
        }
      )

    * `:description` — one sentence under the section's name on the overview.
    * `:keywords` — extra words the search matches and never shows. They are
      not translated: use them for the technical names people type in any
      language ("smtp", "2fa", "s3").
    * `:search` — the groups of the page, usually its tabs. `:tab` is the id the
      page reads from `?tab=` (`PhoenixKitWeb.Live.Settings.UrlTabs`); `:path`
      is a page of its own, relative to `/admin/settings` like a tab's path. A
      group with neither opens the section. `:items` are the settings inside
      the group: a label, or `%{label:, keywords:}`.

  Every label and description is a msgid of the tab's `gettext_backend` (and
  `gettext_domain`), translated when the overview renders. The search matches
  both the translation and the msgid, so the English name finds a setting on a
  site shown in another language.

  This module holds that metadata for the tabs core declares itself
  (`PhoenixKit.Dashboard.AdminTabs`). The labels are the ones the pages show:
  each is an existing msgid of `PhoenixKitWeb.Gettext`, and
  `test/phoenix_kit/dashboard/settings_catalog_test.exs` fails when one is no
  longer on its page.
  """

  alias PhoenixKit.Dashboard.Tab

  @type item :: String.t() | %{required(:label) => String.t(), optional(:keywords) => String.t()}

  @type group :: %{
          required(:label) => String.t(),
          optional(:tab) => String.t(),
          optional(:path) => String.t(),
          optional(:keywords) => String.t(),
          optional(:items) => [item()]
        }

  @type entry :: %{
          optional(:description) => String.t(),
          optional(:keywords) => String.t(),
          optional(:search) => [group()]
        }

  @catalog %{
    admin_settings_general: %{
      description: "Configure system preferences and options",
      keywords: "site name brand",
      search: [
        %{
          label: "Site Identity",
          tab: "identity",
          keywords: "favicon brand name",
          items: [
            "Project Title",
            "Project Logo",
            "Browser Tab",
            "Default Tab Title",
            "Language & URLs",
            "Show page descriptions in the admin header"
          ]
        },
        %{
          label: "Site Address",
          tab: "address",
          keywords: "domain host url homepage",
          items: ["Site Address (URL)", "Signed-Out Landing Page"]
        },
        %{
          label: "Features",
          tab: "features",
          items: [
            "Notifications",
            "Enable user notifications",
            "Default notification link",
            %{label: "Offline mode", keywords: "offline connection outbox annotate roles"}
          ]
        },
        %{
          label: "Content Editor",
          tab: "editor",
          keywords: "markdown wysiwyg",
          items: ["Default Editor Mode", "Mentions and record links"]
        },
        %{
          label: "Date & Time",
          tab: "datetime",
          keywords: "timezone clock calendar utc",
          items: [
            "Week Start On",
            "Time Zone",
            "Date Format",
            "Time Format",
            "Default Country for Formats"
          ]
        },
        %{
          label: "Automatic cleanup",
          tab: "cleanup",
          keywords: "retention prune delete old records gdpr privacy",
          items: [
            "Delete old activity log entries",
            "Delete old notifications",
            "Delete the history of finished jobs",
            "Delete decided API approvals after 30 days"
          ]
        }
      ]
    },
    admin_settings_authorization: %{
      description: "Manage login page branding and authentication methods",
      keywords: "login sign-in signin security auth",
      search: [
        %{
          label: "Login Page Branding",
          tab: "branding",
          items: [
            "Background Image (Desktop)",
            "Background Image (Mobile)",
            "Background Color",
            "Language switcher"
          ]
        },
        %{
          label: "Authentication Methods",
          tab: "methods",
          keywords: "sso social passwordless password webauthn",
          items: [
            "Magic Link",
            "QR Code",
            %{label: "Passkeys", keywords: "webauthn fido biometric"},
            "Login Notifications",
            %{label: "OAuth Providers", keywords: "sso social"},
            "Google Sign-In",
            "GitHub Sign-In",
            "Facebook Sign-In"
          ]
        },
        %{
          label: "Sessions",
          tab: "sessions",
          items: ["Multiple Sessions", "Failed sign-ins"]
        },
        %{
          label: "Abuse protection",
          tab: "protection",
          keywords: "captcha bot spam rate limit throttle",
          items: [
            %{label: "Request limits", keywords: "rate limit throttle"},
            "Email address check",
            %{label: "Cloudflare Turnstile", keywords: "captcha"}
          ]
        }
      ]
    },
    admin_settings_organization: %{
      description: "Company information shared across Legal and Billing modules",
      keywords: "company business legal",
      search: [
        %{
          label: "Company Information",
          tab: "company",
          keywords: "address",
          items: ["Company Name", "Street Address", "Registration Number"]
        },
        %{label: "Main Countries", tab: "countries"},
        %{label: "Bank Accounts", tab: "bank", items: ["Bank Name", "IBAN", "SWIFT/BIC"]},
        %{
          label: "Tax Settings",
          tab: "tax",
          keywords: "vat",
          items: ["Enable Tax", "Default Tax Rate"]
        },
        %{label: "Site URL", tab: "site_url"}
      ]
    },
    admin_settings_users: %{
      description: "Manage user registration, defaults, and custom fields",
      keywords: "accounts members signup sign-up",
      search: [
        %{
          label: "Registration",
          tab: "registration",
          keywords: "signup sign-up invite",
          items: [
            "Anyone can register",
            "Require email confirmation before using the app",
            "Track user registration location",
            "Show username field on registration",
            "Enable organization accounts",
            "Account types on the signup page"
          ]
        },
        %{
          label: "Sessions",
          tab: "sessions",
          keywords: "remember me",
          items: ["Allow \"Keep me logged in\" (persistent sessions)"]
        },
        %{
          label: "Post-Login Redirects",
          tab: "redirects",
          items: ["After-login path", "After-registration path", "User settings path"]
        },
        %{
          label: "New User Defaults",
          tab: "defaults",
          items: ["New User Default Role", "New User Default Status"]
        },
        %{
          label: "Roles",
          tab: "roles",
          keywords: "role switcher active role",
          items: ["Switcher location", "Always-on roles"]
        },
        %{label: "Custom User Fields", tab: "fields", keywords: "profile fields"},
        %{label: "Profile Page", tab: "profile_page"},
        %{label: "Avatars", tab: "avatars", keywords: "photo picture"}
      ]
    },
    admin_settings_website_access: %{
      description:
        "Who sees this site, and what they see: a list of features you switch on one by one.",
      keywords: "password gate maintenance redirect noindex staging private lock",
      search: [
        %{label: "Password", tab: "gate", keywords: "gate lock staging"},
        %{label: "Production URL", tab: "redirect", keywords: "redirect"}
      ]
    },
    admin_settings_email_sending: %{
      description:
        "Sender identity, transport, and the default integration used to deliver outbound email",
      keywords: "mail smtp ses mailer sender",
      search: [
        %{label: "Sender Identity", tab: "identity", items: ["From name", "From email"]},
        %{label: "Branding", tab: "branding", items: ["Accent colour", "Logo"]},
        %{label: "Transport", tab: "transport", keywords: "smtp ses mailer provider"},
        %{label: "Default Integration", tab: "default_integration"},
        %{label: "Test Send", tab: "test_send"},
        %{label: "Email preview", path: "email-sending/preview", keywords: "templates"}
      ]
    },
    admin_settings_notification_messages: %{
      description: "The wording of notification emails and Telegram messages, in each language",
      keywords: "templates text copy telegram"
    },
    admin_settings_emails_bulk: %{
      description:
        "Service-wide default profile used by newsletter broadcasts. Transactional mail (auth, notifications) is routed by the Default Transactional Integration on the Emails Transactional page.",
      keywords: "newsletter broadcast send profile",
      search: [%{label: "Default Newsletter Profile"}]
    },
    admin_settings_integrations: %{
      description: "Connect external services for use across modules",
      keywords: "oauth api key token connect provider credentials",
      search: [
        %{label: "Connections", tab: "connections"},
        %{label: "Personal integrations", tab: "personal"}
      ]
    },
    admin_settings_api: %{
      description: "Access, keys and limits for the API that outside programs and AI agents use.",
      keywords: "mcp rest token bearer agent",
      search: [
        %{
          label: "Access and modules",
          tab: "access",
          items: [
            "Private API (with a key)",
            "Public API (without a key)",
            "MCP",
            "Agent may act"
          ]
        },
        %{label: "Keys and service users", tab: "keys", items: ["New key"]},
        %{label: "Approvals and limits", tab: "approvals", keywords: "rate limit"},
        %{label: "Sign-in (OAuth)", tab: "oauth"},
        %{label: "API guide", tab: "guide", keywords: "documentation docs"}
      ]
    },
    admin_settings_console: %{
      description: "Link this site to a PhoenixKit Console to see it with your other sites.",
      keywords: "phoenixkit.eu monitoring heartbeat check-in link fleet",
      search: [%{label: "Connect to a console"}]
    },
    admin_settings_languages: %{
      description: "Enable and Configure Languages",
      keywords: "locale i18n translation multilingual",
      search: [
        %{
          label: "Language Configuration",
          items: [
            "Multiple languages",
            "Primary language",
            "Primary language without prefix",
            %{label: "Always show the language region", keywords: "dialect variant country"},
            "Available Languages"
          ]
        },
        %{label: "Frontend Language Switcher", path: "languages/frontend"}
      ]
    },
    admin_settings_media: %{
      description: "Storage buckets and file processing",
      keywords: "files storage upload s3 images video",
      search: [
        %{label: "Buckets", tab: "buckets", keywords: "s3 r2 storage"},
        %{label: "Storage profiles", tab: "profiles", keywords: "backup redundancy"},
        %{
          label: "Rendition profiles",
          tab: "renditions",
          keywords: "thumbnails variants sizes"
        },
        %{label: "Libraries", tab: "libraries"},
        %{label: "Health", tab: "health"},
        %{label: "CDN", tab: "cdn"},
        %{
          label: "Configuration",
          tab: "configuration",
          items: [
            "Annotated Thumbnails",
            "Image Editing",
            "Max Upload Size (MB)",
            "Max Files Per Upload",
            "Max Concurrent Uploads",
            "Resumable uploads",
            "Keep trashed files for (days)"
          ]
        },
        %{label: "Tools", tab: "tools"},
        %{label: "History", tab: "history"},
        %{label: "External libraries", tab: "external_libraries"}
      ]
    }
  }

  @doc "The catalogue entry of a core settings tab, or an empty map."
  @spec entry(atom()) :: entry()
  def entry(tab_id) when is_atom(tab_id), do: Map.get(@catalog, tab_id, %{})

  @doc "The ids of the tabs the catalogue describes."
  @spec tab_ids() :: [atom()]
  def tab_ids, do: Map.keys(@catalog)

  @doc """
  Puts the catalogue entry of `tab` into its `metadata`. What the tab already
  says wins, so a tab that declares its own entry keeps it.
  """
  @spec put_metadata(Tab.t()) :: Tab.t()
  def put_metadata(%Tab{id: id, metadata: metadata} = tab) do
    %{tab | metadata: Map.merge(entry(id), metadata || %{})}
  end
end
