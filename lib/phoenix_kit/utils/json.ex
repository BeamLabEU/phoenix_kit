defmodule PhoenixKit.Utils.Json do
  @moduledoc """
  What Elixir's built-in `JSON` module (1.18+) doesn't provide: indented
  output, an encode that answers instead of raising, and output that is safe
  inside an inline `<script>`.

  PhoenixKit's own code uses the built-in `JSON` module directly for plain
  encode/decode, never Jason.
  """

  @doc """
  Encodes `term`, or answers `{:error, exception}` when it holds something JSON
  cannot carry: a string that is not valid UTF-8, or a value (a tuple, a pid, a
  struct) without a `JSON.Encoder` implementation.
  """
  @spec encode(term()) :: {:ok, String.t()} | {:error, Exception.t()}
  def encode(term) do
    {:ok, JSON.encode!(term)}
  rescue
    error in [ErlangError, Protocol.UndefinedError] -> {:error, error}
  end

  @doc """
  Encodes `term` for an inline `<script>`: no `<`, `>`, `&` or `/` is left
  unescaped, so no string in it can close the tag. U+2028 and U+2029 are
  escaped too. The result is still JSON for the same value.
  """
  @spec encode_html_safe!(term()) :: String.t()
  def encode_html_safe!(term) do
    # In encoded JSON these characters occur only inside strings.
    term
    |> JSON.encode!()
    |> String.replace(["<", ">", "&", "/", "\u2028", "\u2029"], &escape_html/1)
  end

  defp escape_html("<"), do: "\\u003C"
  defp escape_html(">"), do: "\\u003E"
  defp escape_html("&"), do: "\\u0026"
  defp escape_html("/"), do: "\\/"
  defp escape_html("\u2028"), do: "\\u2028"
  defp escape_html("\u2029"), do: "\\u2029"

  @doc """
  Encodes `term` as indented, human-readable JSON (2-space indent).

  ## Examples

      iex> PhoenixKit.Utils.Json.encode_pretty!(%{"a" => 1})
      ~s({\\n  "a": 1\\n})
  """
  @spec encode_pretty!(term()) :: String.t()
  def encode_pretty!(term) do
    term
    |> pretty(0)
    |> IO.iodata_to_binary()
  end

  # A date, a decimal or any other struct is what its encoder says it is.
  defp pretty(struct, _indent) when is_struct(struct), do: JSON.encode!(struct)

  defp pretty(map, _indent) when is_map(map) and map_size(map) == 0, do: "{}"

  defp pretty(map, indent) when is_map(map) do
    inner_indent = indent + 2

    entries =
      map
      |> Enum.map(fn {key, value} ->
        [indent_of(inner_indent), JSON.encode!(to_string(key)), ": ", pretty(value, inner_indent)]
      end)
      |> Enum.intersperse(",\n")

    ["{\n", entries, "\n", indent_of(indent), "}"]
  end

  defp pretty([], _indent), do: "[]"

  defp pretty(list, indent) when is_list(list) do
    inner_indent = indent + 2

    entries =
      list
      |> Enum.map(fn value -> [indent_of(inner_indent), pretty(value, inner_indent)] end)
      |> Enum.intersperse(",\n")

    ["[\n", entries, "\n", indent_of(indent), "]"]
  end

  defp pretty(value, _indent), do: JSON.encode!(value)

  defp indent_of(n), do: String.duplicate(" ", n)
end
