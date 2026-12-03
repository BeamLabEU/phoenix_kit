defmodule PhoenixKitWeb.Users.EmailCarry do
  @moduledoc """
  Carries a typed email address across the links between the sign-in and
  sign-up pages.

  Someone who typed their address into the login form and then picks "Magic
  link" (or the other way round, or registration ↔ magic-link registration)
  finds it already filled in. The page tracks what was typed, and each link to
  a sibling page gets it as `?email=…`, next to `return_to`; the page reached
  fills its field from that parameter.

  Only something that looks like an email address travels, and only through
  `carry/1` on the way out and `from_param/1` on the way in, which apply the
  same rule: trimmed, at most 160 characters, no control characters, one
  `@` with a dotted domain after it. A username typed into "Email or
  Username" is not carried; a value that fails the rule is dropped, never
  shown. The value is only ever rendered through HEEx, so it is escaped.

  The address is in the page's query string, not its path: `Plug.Logger`
  logs the method and the path only, so it does not reach the request log.
  It is never put into the magic-link page's own `?request=` address, which
  deliberately leaves the address out.
  """

  alias PhoenixKit.Utils.Routes

  @param "email"
  # The longest address `User.email_changeset/3` accepts.
  @max_length 160

  @doc "The query parameter the address travels in."
  @spec param() :: String.t()
  def param, do: @param

  @doc """
  The address to carry from a value typed into a form field: the trimmed
  value when it looks like an email address, `nil` otherwise.
  """
  @spec carry(term()) :: String.t() | nil
  def carry(value) when is_binary(value) do
    value = String.trim(value)
    if email?(value), do: value
  end

  def carry(_value), do: nil

  @doc """
  The carried address from a page's params (`?email=`), checked the same way
  as `carry/1`; `nil` when absent or not an email address.
  """
  @spec from_param(map()) :: String.t() | nil
  def from_param(%{@param => value}), do: carry(value)
  def from_param(_params), do: nil

  @doc """
  The path of a sibling page (`Routes.path/1`, so the locale and prefix are
  kept) with `return_to` (when local) and the carried `email` (when it is one)
  in its query.
  """
  @spec path(String.t(), String.t() | nil, String.t() | nil) :: String.t()
  def path(url_path, return_to, email) do
    query =
      [
        {"return_to", if(Routes.local_path?(return_to), do: return_to)},
        {@param, carry(email)}
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case query do
      [] -> Routes.path(url_path)
      query -> Routes.path(url_path) <> "?" <> URI.encode_query(query)
    end
  end

  defp email?(value) do
    String.length(value) <= @max_length and String.valid?(value) and
      not String.match?(value, ~r/[[:cntrl:]]/u) and
      String.match?(value, ~r/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/u)
  end
end
