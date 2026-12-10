defmodule PhoenixKit.Users.Auth.SessionValidity do
  @moduledoc """
  How long a session lives: the one definition every session check reads.

  A session expires after **60 days without use**, not 60 days after sign-in. A
  session token row (`phoenix_kit_users_tokens`, context `"session"`) carries two times:

    * `inserted_at` — when the person actually authenticated. It never moves. The passkey
      freshness window (`PhoenixKit.Users.Passkeys`), the age a cross-domain handoff
      inherits (`PhoenixKit.Handoff`) and the "created" date of the sessions lists read it.
    * `last_used_at` (V239) — when the session was last used. It is moved forward at most
      about once a day (`touch_due?/1`) by `PhoenixKit.Users.Auth.touch_session_tokens/1`,
      which the HTTP plugs and the LiveView mount call. Every expiry check reads it.

  A row whose `last_used_at` is NULL (written by code older than V239 during a rolling
  deploy) counts from its `inserted_at`, so nothing is ever revived by a missing value.

  There is no absolute lifetime on top of the idle window, and neither period is a
  setting: the expiry is computed when the row is read, so raising the period would bring
  back sessions that had already expired, and lowering it would sign everyone out at once.
  The remember-me cookie and the accounts mirror cookie are given the same lifetime
  (`seconds/0`) and are re-issued with it when a session is renewed over HTTP.

  The macros are for use inside `Ecto.Query` expressions; `require` this module first.
  """

  @validity_days 60
  # The refresh throttle: a row is written at most once in this many hours.
  @touch_interval_hours 24

  @doc "The idle period after which a session expires, in days."
  @spec days() :: pos_integer()
  def days, do: @validity_days

  @doc "The idle period in seconds: the lifetime of the remember-me cookie and its mirror."
  @spec seconds() :: pos_integer()
  def seconds, do: @validity_days * 86_400

  @doc "How often, at most, a session row's `last_used_at` is written, in seconds."
  @spec touch_interval_seconds() :: pos_integer()
  def touch_interval_seconds, do: @touch_interval_hours * 3600

  @doc """
  Whether a session last used at `last_used_at` (falling back to `inserted_at`) has expired
  at `now`. The same rule as `alive?/1`, for rows already in memory.
  """
  @spec expired_record?(DateTime.t() | nil, DateTime.t(), DateTime.t()) :: boolean()
  def expired_record?(last_used_at, inserted_at, now \\ DateTime.utc_now()) do
    DateTime.diff(now, last_used_at || inserted_at, :second) >= seconds()
  end

  @doc "Query expression: the time a session was last used (`last_used_at`, else `inserted_at`)."
  defmacro last_used(token) do
    quote do
      coalesce(unquote(token).last_used_at, unquote(token).inserted_at)
    end
  end

  @doc "Query expression: the session row `token` has not expired."
  defmacro alive?(token) do
    days = @validity_days

    quote do
      coalesce(unquote(token).last_used_at, unquote(token).inserted_at) >
        ago(unquote(days), "day")
    end
  end

  @doc "Query expression: the session row `token` has expired (the negation of `alive?/1`)."
  defmacro expired?(token) do
    days = @validity_days

    quote do
      coalesce(unquote(token).last_used_at, unquote(token).inserted_at) <=
        ago(unquote(days), "day")
    end
  end

  @doc """
  Query expression: when the session row `token` expires unless it is used again
  (a naive timestamp, like the column).
  """
  defmacro expires_at(token) do
    sql = "coalesce(?, ?) + interval '#{@validity_days} days'"

    quote do
      fragment(unquote(sql), unquote(token).last_used_at, unquote(token).inserted_at)
    end
  end

  @doc "Query expression: the row's `last_used_at` is old enough to be written again."
  defmacro touch_due?(token) do
    hours = @touch_interval_hours

    quote do
      coalesce(unquote(token).last_used_at, unquote(token).inserted_at) <=
        ago(unquote(hours), "hour")
    end
  end
end
