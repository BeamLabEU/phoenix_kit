defmodule PhoenixKit.API.Config do
  @moduledoc """
  Settings accessors for the machine API.

  Every function reads a core setting through `PhoenixKit.Settings` and applies a
  safe default. The API is **off by default and fails closed**: a switch is on
  only when its setting reads exactly `"true"`, so a missing row, an unreadable
  database, an unexpected value or a Settings error all count as off.

  ## Two audiences, two transports

  `api_admin_enabled` (the API that needs a key; "Private API" in Settings) and
  `api_public_enabled` (the API that needs none) each open the REST address of their
  audience. `api_mcp_enabled` decides whether an open audience is also served over MCP
  (`/mcp/admin`, `/mcp/public`); by itself it opens nothing. `endpoint_enabled?/2` is the
  one answer to "does this address answer", and every transport, the body guard and the
  discovery documents ask it.

  `api_mcp_enabled` is the one switch a missing row leaves **on** (`mcp_enabled?/0`): MCP
  was served wherever an audience was on before the switch existed, and an upgrade must
  not disconnect the clients that use it. It still fails closed on everything else.

  ## Settings

  | Key | Default |
  |---|---|
  | `api_admin_enabled` | `false` |
  | `api_public_enabled` | `false` |
  | `api_mcp_enabled` | `true` while the row is missing; else on only when it reads `"true"` |
  | `api_oauth_enabled` | `false` (only counts while `api_admin_enabled` and MCP are on) |
  | `api_oauth_access_ttl_seconds` | `3600` (clamped to 300..86400) |
  | `api_oauth_authorize_per_min` | `30` (authorization requests per client network) |
  | `api_oauth_token_per_min` | `60` (token and revocation requests per client network) |
  | `api_oauth_requests_ceiling` | `1000` (authorization requests waiting for consent, all clients) |
  | `api_oauth_requests_per_network` | `20` (authorization requests waiting for consent, per client network) |
  | `api_oauth_grants_per_person` | `10` (live grants one person may hold) |
  | `api_oauth_dcr_enabled` | `false` (Dynamic Client Registration, `POST /oauth/register`; only counts while OAuth is on) |
  | `api_oauth_client_policy` | `"approval"` (`"any"`: every client at once; `"allow_list"`: only the hosts of `api_oauth_client_allow_hosts`) |
  | `api_oauth_client_allow_hosts` | `""` (newline separated hosts) |
  | `api_pw_change_revokes` | `false` (a password change ends the person's personal keys and OAuth connections) |
  | `api_oauth_cimd_per_min` | `20` (client metadata fetches per client network) |
  | `api_oauth_cimd_client_per_min` | `5` (client metadata fetches per client) |
  | `api_oauth_cimd_concurrency` | `4` (client metadata downloads that run at once) |
  | `api_oauth_cimd_clients_ceiling` | `1000` (new metadata document clients with no grant, whole install, last 24 hours) |
  | `api_oauth_register_per_hour` | `10` (registrations per client network) |
  | `api_oauth_register_per_day` | `200` (registrations, whole install) |
  | `api_disabled_tools` | `""` (newline separated tool names) |
  | `api_disabled_modules` | `""` (newline separated module keys) |
  | `api_session_write_modules` | `""` (newline separated module keys) |
  | `api_mcp_allowed_origins` | `""` (newline separated origins) |
  | `api_admin_preauth_fail_per_min` | `20` |
  | `api_admin_rate_per_min` | `600` |
  | `api_public_token_rate_per_min` | `120` |
  | `api_public_ip_rate_per_min` | `300` |
  | `api_public_new_rows_per_ip_hour` | `120` |
  | `api_public_new_rows_global_hour` | `2000` |

  List settings are stored as newline-separated strings: `PhoenixKit.Settings`
  has no list setter and a JSON setting cannot hold a bare list. Use
  `encode_list/1` when writing one and `parse_list/1` when reading one.
  """

  require Logger

  alias PhoenixKit.API.LogSafe
  alias PhoenixKit.Settings

  @type rate_limits :: %{
          preauth_fail_per_min: pos_integer(),
          admin_per_min: pos_integer(),
          public_token_per_min: pos_integer(),
          public_ip_per_min: pos_integer(),
          new_rows_ip_hour: pos_integer(),
          new_rows_global_hour: pos_integer()
        }

  @max_body_bytes 2_097_152

  @rate_defaults [
    preauth_fail_per_min: {"api_admin_preauth_fail_per_min", 20},
    admin_per_min: {"api_admin_rate_per_min", 600},
    public_token_per_min: {"api_public_token_rate_per_min", 120},
    public_ip_per_min: {"api_public_ip_rate_per_min", 300},
    new_rows_ip_hour: {"api_public_new_rows_per_ip_hour", 120},
    new_rows_global_hour: {"api_public_new_rows_global_hour", 2000}
  ]

  @doc """
  Whether the admin audience (the API that needs a key: `/api/admin/v1`, and `/mcp/admin`
  while MCP is on) is switched on. Fails closed.
  """
  @spec admin_enabled?() :: boolean()
  def admin_enabled?, do: flag("api_admin_enabled")

  @doc """
  Whether the public audience (`/api/public/v1`, and `/mcp/public` while MCP is on) is
  switched on. Fails closed.
  """
  @spec public_enabled?() :: boolean()
  def public_enabled?, do: flag("api_public_enabled")

  @doc """
  Whether the audiences that are on are also served over MCP (`api_mcp_enabled`).

  On while the setting has never been written, because MCP was served wherever an audience
  was on before this switch existed. Once written it is on only when it reads exactly
  `"true"`; any other value and a setting that cannot be read count as off. The switch opens
  nothing by itself: an MCP address answers only while its audience is on too
  (`endpoint_enabled?/2`).
  """
  @spec mcp_enabled?() :: boolean()
  def mcp_enabled? do
    case Settings.fetch_setting_cached("api_mcp_enabled") do
      {:ok, nil} -> true
      {:ok, "true"} -> true
      _off_or_unreadable -> false
    end
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  @doc """
  Whether the address of `audience` on `transport` answers: its audience is on and, for
  `:mcp`, MCP is on too. The one place the two switches are combined.
  """
  @spec endpoint_enabled?(:admin | :public, :rest | :mcp) :: boolean()
  def endpoint_enabled?(audience, :rest), do: audience_enabled?(audience)
  def endpoint_enabled?(audience, :mcp), do: audience_enabled?(audience) and mcp_enabled?()

  defp audience_enabled?(:admin), do: admin_enabled?()
  defp audience_enabled?(:public), do: public_enabled?()

  @doc """
  Whether OAuth for the admin MCP endpoint (`PhoenixKit.API.OAuth`) is switched on: the
  `api_oauth_enabled` setting reads exactly `"true"` **and** the admin MCP endpoint answers
  (the admin API and MCP are both on: OAuth exists for that endpoint only). Fails closed like
  the other switches. While it is off, no OAuth token is accepted, the `401` challenge of the
  MCP endpoint is the plain one and the OAuth paths read no body.
  """
  @spec oauth_enabled?() :: boolean()
  def oauth_enabled?, do: endpoint_enabled?(:admin, :mcp) and flag("api_oauth_enabled")

  @doc """
  Whether Dynamic Client Registration (`POST /oauth/register`, RFC 7591) is switched on: the
  `api_oauth_dcr_enabled` setting reads exactly `"true"` **and** OAuth itself is on. Off by
  default; fails closed. The switch governs new registrations only: a client registered while it
  was on keeps working after it is turned off (it can be deleted).
  """
  @spec oauth_dcr_enabled?() :: boolean()
  def oauth_dcr_enabled?, do: oauth_enabled?() and flag("api_oauth_dcr_enabled")

  @doc """
  Which clients may use the server (`api_oauth_client_policy`): `:approval` (the default, and
  what a missing or empty setting reads as: the clients of `fetch_oauth_allow_hosts/0` connect at
  once, every other one waits for an owner's approval), `:any` (any https client, its host shown
  to the person) or `:allow_list` (only the hosts of `fetch_oauth_allow_hosts/0`). A value that is
  none of these, or a setting that cannot be read, is `:allow_list`: the stricter reading.
  """
  @spec oauth_client_policy() :: :any | :allow_list | :approval
  def oauth_client_policy do
    # `fetch_setting_cached/1` tells a store that cannot be read (`:error`) from a setting that is
    # not there; `get_setting_cached/2` would answer its default for both.
    case Settings.fetch_setting_cached("api_oauth_client_policy") do
      {:ok, value} when value in [nil, "", "approval"] -> :approval
      {:ok, "any"} -> :any
      _other -> :allow_list
    end
  rescue
    _ -> :allow_list
  catch
    :exit, _ -> :allow_list
  end

  @doc """
  Whether changing a person's password ends their personal API keys and OAuth connections
  (`api_pw_change_revokes`). Off by default. A setting that cannot be read is off too: it
  does NOT fail closed like the switches that close the API, since "off" here means the password
  changes and no key or connection ends. Such a read writes one warning to the log, so the gap
  is visible.
  """
  @spec password_change_revokes?() :: boolean()
  def password_change_revokes? do
    case Settings.fetch_setting_cached("api_pw_change_revokes") do
      {:ok, "true"} -> true
      {:ok, _other} -> false
      :error -> unreadable_revokes("the store could not be read")
    end
  rescue
    error -> unreadable_revokes(LogSafe.exception_label(error))
  catch
    :exit, _reason -> unreadable_revokes("the read exited")
  end

  defp unreadable_revokes(why) do
    Logger.warning(
      "[PhoenixKit.API] api_pw_change_revokes could not be read (#{why}): " <>
        "a password change ends no key or connection until it can"
    )

    false
  end

  @doc """
  The hosts of the client allow-list (`api_oauth_client_allow_hosts`), as the person wrote them,
  or `:unreadable`.
  """
  @spec fetch_oauth_allow_hosts() :: {:ok, [String.t()]} | :unreadable
  def fetch_oauth_allow_hosts, do: fetch_list("api_oauth_client_allow_hosts")

  @doc "Client metadata fetches per minute and client network (`api_oauth_cimd_per_min`, 20)."
  @spec oauth_cimd_per_min() :: pos_integer()
  def oauth_cimd_per_min, do: int("api_oauth_cimd_per_min", 20)

  @doc "Client metadata fetches per minute and client (`api_oauth_cimd_client_per_min`, 5)."
  @spec oauth_cimd_client_per_min() :: pos_integer()
  def oauth_cimd_client_per_min, do: int("api_oauth_cimd_client_per_min", 5)

  @doc "Client metadata downloads that run at once (`api_oauth_cimd_concurrency`, 4)."
  @spec oauth_cimd_concurrency() :: pos_integer()
  def oauth_cimd_concurrency, do: int("api_oauth_cimd_concurrency", 4)

  @doc """
  How many clients named by a metadata document may be stored in a day, the whole install, that
  nobody has connected through yet (`api_oauth_cimd_clients_ceiling`, 1000).
  """
  @spec oauth_cimd_clients_ceiling() :: pos_integer()
  def oauth_cimd_clients_ceiling, do: int("api_oauth_cimd_clients_ceiling", 1000)

  @doc "Registrations per hour and client network (`api_oauth_register_per_hour`, 10)."
  @spec oauth_register_per_hour() :: pos_integer()
  def oauth_register_per_hour, do: int("api_oauth_register_per_hour", 10)

  @doc "Registrations per day, the whole install (`api_oauth_register_per_day`, 200)."
  @spec oauth_register_per_day() :: pos_integer()
  def oauth_register_per_day, do: int("api_oauth_register_per_day", 200)

  @oauth_access_ttl_default 3_600
  @oauth_access_ttl_range 300..86_400

  @doc """
  Seconds an OAuth access token lives (`api_oauth_access_ttl_seconds`): 5 minutes to 24 hours,
  one hour when the setting is missing or unreadable.
  """
  @spec oauth_access_ttl_seconds() :: pos_integer()
  def oauth_access_ttl_seconds do
    "api_oauth_access_ttl_seconds"
    |> int(@oauth_access_ttl_default)
    |> max(@oauth_access_ttl_range.first)
    |> min(@oauth_access_ttl_range.last)
  end

  @doc """
  Tool names the install has hidden (`api_disabled_tools`). For display only: a list that
  cannot be read is `[]` here, so request paths (`PhoenixKit.API.Registry`) use
  `fetch_disabled_tools/0`, which does not treat it as "nothing is hidden".
  """
  @spec disabled_tools() :: [String.t()]
  def disabled_tools do
    case fetch_disabled_tools() do
      {:ok, names} -> names
      :unreadable -> []
    end
  end

  @doc "Authorization requests per minute and client network (`api_oauth_authorize_per_min`, 30)."
  @spec oauth_authorize_per_min() :: pos_integer()
  def oauth_authorize_per_min, do: int("api_oauth_authorize_per_min", 30)

  @doc "Token and revocation requests per minute and client network (`api_oauth_token_per_min`, 60)."
  @spec oauth_token_per_min() :: pos_integer()
  def oauth_token_per_min, do: int("api_oauth_token_per_min", 60)

  @doc """
  How many authorization requests may wait for a person's consent at once, all clients
  together (`api_oauth_requests_ceiling`, 1000).
  """
  @spec oauth_requests_ceiling() :: pos_integer()
  def oauth_requests_ceiling, do: int("api_oauth_requests_ceiling", 1000)

  @doc """
  How many authorization requests of one client network may wait for a person's consent at once
  (`api_oauth_requests_per_network`, 20): the share of `oauth_requests_ceiling/0` one network can
  hold.
  """
  @spec oauth_requests_per_network() :: pos_integer()
  def oauth_requests_per_network, do: int("api_oauth_requests_per_network", 20)

  @doc """
  How many live grants (activated, or not yet activated with a code still alive) one person may
  hold (`api_oauth_grants_per_person`, 10).
  """
  @spec oauth_grants_per_person() :: pos_integer()
  def oauth_grants_per_person, do: int("api_oauth_grants_per_person", 10)

  @doc """
  Tool names the install has hidden (`api_disabled_tools`), telling a list that is empty
  from one that could not be read at all (a read that raises or exits).

  The tool registry fails closed on `:unreadable`: a tool the admin switched off must not
  come back because of a settings problem. This is the one reader of the setting.
  """
  @spec fetch_disabled_tools() :: {:ok, [String.t()]} | :unreadable
  def fetch_disabled_tools, do: fetch_list("api_disabled_tools")

  @doc """
  Module keys whose API tools the install has switched off (`api_disabled_modules`). For
  display only, like `disabled_tools/0`: a list that cannot be read is `[]` here.
  """
  @spec disabled_modules() :: [String.t()]
  def disabled_modules do
    case fetch_disabled_modules() do
      {:ok, keys} -> keys
      :unreadable -> []
    end
  end

  @doc """
  Module keys whose API tools the install has switched off (`api_disabled_modules`), telling
  an empty list from one that could not be read at all. A module that is not in the list has
  its API on, so every install starts with all of them on.

  The tool registry fails closed on `:unreadable`, as with `fetch_disabled_tools/0`. This is
  the one reader of the setting.
  """
  @spec fetch_disabled_modules() :: {:ok, [String.t()]} | :unreadable
  def fetch_disabled_modules, do: fetch_list("api_disabled_modules")

  @doc """
  Module keys whose write tools a person's live session may call
  (`api_session_write_modules`, the "Agent may act" boxes of Settings -> API). For display
  only, like `disabled_modules/0`: a list that cannot be read is `[]` here.
  """
  @spec session_write_modules() :: [String.t()]
  def session_write_modules do
    case fetch_session_write_modules() do
      {:ok, keys} -> keys
      :unreadable -> []
    end
  end

  @doc """
  Module keys whose write tools a person's live session may call
  (`api_session_write_modules`), telling an empty list from one that could not be read.

  An allow-list that fails closed: a module that is not listed has no write for a session,
  so every install starts with none, and the executor treats `:unreadable` as an empty
  list. API keys do not read it. This is the one reader of the setting.
  """
  @spec fetch_session_write_modules() :: {:ok, [String.t()]} | :unreadable
  def fetch_session_write_modules, do: fetch_list("api_session_write_modules")

  @doc "Extra origins allowed to call the MCP endpoint (`api_mcp_allowed_origins`)."
  @spec mcp_allowed_origins() :: [String.t()]
  def mcp_allowed_origins, do: list("api_mcp_allowed_origins")

  @doc """
  Reads an integer setting.

  Returns `default` when the setting is missing, is not a whole number (`"12abc"` and
  `"1.5"` are not read by their prefix), is zero or negative, or cannot be read. Every API
  integer setting is a positive limit, and a zero limit would silently refuse every
  request, so a non-positive value is treated as unset.
  """
  @spec int(String.t(), integer()) :: integer()
  def int(key, default) when is_binary(key) and is_integer(default) do
    limit(key) || default
  rescue
    _ -> default
  catch
    :exit, _ -> default
  end

  @doc """
  The optional cap on what all API keys together may spend a minute, in cost units
  (`api_total_rate_per_min`), or `nil` (the default, unset or not a positive whole
  number): no total cap. Checked in addition to each key's own bucket
  (`PhoenixKit.API.RateLimit.check_admin/3`), so keys with their own, higher limits
  can still be bounded as a whole.
  """
  @spec admin_total_per_min() :: pos_integer() | nil
  def admin_total_per_min do
    limit("api_total_rate_per_min")
  rescue
    _ -> nil
  catch
    :exit, _ -> nil
  end

  @doc "Largest request body the API accepts, in bytes (2 MB)."
  @spec max_body_bytes() :: 2_097_152
  def max_body_bytes, do: @max_body_bytes

  @doc """
  The rate-limit settings as one map.

  `*_per_min` limits count over a 60 second window and `*_hour` limits over a
  one hour window (see `PhoenixKit.API.RateLimit`).
  """
  @spec rate_limits() :: rate_limits()
  def rate_limits do
    Map.new(@rate_defaults, fn {name, {key, default}} ->
      {name, int(key, default)}
    end)
  end

  @doc """
  Splits a newline-separated setting value into a list.

  Lines are trimmed; blank lines and duplicates are dropped. `nil` is `[]`.
  """
  @spec parse_list(String.t() | nil) :: [String.t()]
  def parse_list(value) when is_binary(value) do
    value
    |> String.split(["\r\n", "\n"])
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  def parse_list(_), do: []

  @doc "Joins a list into the newline-separated form the list settings are stored in."
  @spec encode_list([String.t()]) :: String.t()
  def encode_list(items) when is_list(items), do: Enum.join(items, "\n")

  defp flag(key) do
    Settings.get_boolean_setting(key, false)
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  defp list(key) do
    case fetch_list(key) do
      {:ok, items} -> items
      :unreadable -> []
    end
  end

  # The setting as a limit: a whole number above zero, else `nil`.
  defp limit(key) do
    case key |> Settings.get_setting_cached(nil) |> whole_number() do
      value when is_integer(value) and value > 0 -> value
      _ -> nil
    end
  end

  defp whole_number(value) when is_binary(value) do
    case value |> String.trim() |> Integer.parse() do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp whole_number(_value), do: nil

  defp fetch_list(key) do
    case Settings.fetch_setting_cached(key) do
      {:ok, value} when is_binary(value) or is_nil(value) -> {:ok, parse_list(value)}
      _ -> :unreadable
    end
  rescue
    _ -> :unreadable
  catch
    :exit, _ -> :unreadable
  end
end
