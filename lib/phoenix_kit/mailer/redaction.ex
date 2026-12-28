defmodule PhoenixKit.Mailer.Redaction do
  @moduledoc false
  # What a delivery error loses before it reaches a log or a page: addresses are
  # masked, and credentials are replaced by `[FILTERED]`.
  #
  # An error term is whatever an adapter, an HTTP client or a relay answered.
  # Credentials are recognised two ways: by the shape of the term (the value of
  # a refused header, the value under a credential's name in a pair or a map)
  # and, inside a text, by the usual ways one is written. This is a safety net,
  # not a guarantee: a secret in an unforeseen shape passes through.

  alias PhoenixKit.API.Auth
  alias PhoenixKit.Mailer

  @filtered "[FILTERED]"
  @unredactable "(reason withheld: it could not be redacted)"

  # On top of `Auth.credential_name?/1`, which also refuses a name in a URL and
  # so is kept narrow. Anchored at the end of the name: `incomplete_credentials`
  # and `token_count` are not credentials.
  @secret_name ~r/(?:password|passwd|[_-]pass|\Apass|pwd|secret|(?:secret|access|private|api)[_-]?key|authorization|signature|cookie|token|userinfo)\z/

  # ASCII patterns with no `u` flag, so they also read a binary that is not
  # UTF-8. Blanks are listed, not `\s`, which in that mode may match a byte in
  # the middle of a character.
  @url_userinfo ~r{://[^/?# \t\r\n"'<>]*@}
  # A scheme word followed by something that does not read as an English word.
  @auth_scheme ~r"\b((?i:bearer|basic)[ \t]+)(?=[A-Za-z0-9._~+/=-]*(?:[0-9+/=._~-]|[a-z][A-Z]))[A-Za-z0-9._~+/=-]{8,}"
  @named_value ~r/((?:password|passwd|(?<![a-z])pass|(?<![a-z])pwd|secret(?:[-_]?(?:access[-_]?)?key)?|api[-_]?key|access[-_]?key|private[-_]?key|authorization|signature|token)(?:\\?["'])?[ \t]*(?:=>|:|=)[ \t]*)(?:(?i:bearer|basic|token)[ \t]+)?(?:\\"[^"\\]*(?:\\")?|"(?:[^"\\]++|\\.)*+"?|'[^']*'?|(?!\[FILTERED\])[^ \t\r\n"',;&]+)/i
  @known_keys ~r/\b(?:AKIA|ASIA)[0-9A-Z]{16}\b|\b(?:xkeysib|xsmtpsib)-[A-Za-z0-9_-]{8,}|\bSG\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}|\bkey-[0-9a-f]{32}\b|\beyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]+/

  @doc "The term with addresses masked and credentials hidden. Never raises."
  @spec term(term()) :: term()
  def term(value) do
    walk(value)
  rescue
    _ -> @unredactable
  end

  @doc "One text with credentials hidden and addresses masked."
  @spec text(binary()) :: binary()
  def text(value) when is_binary(value) do
    # Credentials first: the address pattern would otherwise take
    # `password@host` out of a URL and keep the password's first character.
    value
    |> replace(@url_userinfo, "://#{@filtered}@")
    |> replace(@auth_scheme, "\\1#{@filtered}")
    |> replace(@named_value, "\\1#{@filtered}")
    |> replace(@known_keys, @filtered)
    |> mask_addresses()
  end

  defp replace(value, pattern, replacement), do: Regex.replace(pattern, value, replacement)

  # In Unicode mode when the text is valid UTF-8, so a local part such as
  # `josé` is matched whole; a binary that is not UTF-8 is read byte-wise.
  defp mask_addresses(value) do
    pattern =
      if String.valid?(value),
        do: ~r/[\w.!\#$%&'*+\/=?^`{|}~-]+@[^\s<>"(),;:\[\]\\]+/u,
        else: ~r/[\w.!\#$%&'*+\/=?^`{|}~-]+@[^\s<>"(),;:\[\]\\]+/

    Regex.replace(pattern, value, fn address -> Mailer.mask_address(address) end)
  end

  # The term is walked by shape: an exception struct (what Finch, Mint and Req
  # adapters return), a tuple of small integers, an improper list (valid
  # iodata) and a binary that is not UTF-8 are all ordinary error reasons.
  # Redaction comes before `inspect`, which would cut a string short and could
  # leave a part of a long secret or address unrecognisable.
  defp walk(value) when is_binary(value), do: text(value)

  defp walk([_ | _] = list) do
    if printable_charlist?(list),
      do: list |> List.to_string() |> text(),
      else: walk_cons(list)
  end

  # Mint quotes the whole value of a header it refuses, whatever the header is.
  defp walk({:invalid_header_value, name, _value}),
    do: {:invalid_header_value, walk(name), @filtered}

  # A header, a keyword entry.
  defp walk({name, value}), do: {walk(name), walk_named(name, value)}

  defp walk(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&walk/1) |> List.to_tuple()

  defp walk(%URI{userinfo: userinfo} = uri) when is_binary(userinfo),
    do: walk_struct(Map.merge(uri, %{userinfo: @filtered, authority: nil}))

  defp walk(%_{} = struct), do: walk_struct(struct)
  defp walk(map) when is_map(map), do: walk_map(map)
  defp walk(other), do: other

  # A struct is not enumerable: its fields are redacted and put back, so the
  # log still names the exception.
  defp walk_struct(struct), do: Map.merge(struct, struct |> Map.from_struct() |> walk_map())

  defp walk_map(map),
    do: Map.new(map, fn {name, value} -> {walk(name), walk_named(name, value)} end)

  # An atom says what was wrong (`nil`, `:expired`), and an empty value is
  # worth seeing; anything else under a credential's name is hidden whole.
  defp walk_named(name, value) do
    cond do
      not secret_name?(name) -> walk(value)
      is_atom(value) or value in ["", []] -> value
      true -> @filtered
    end
  end

  defp secret_name?(name) when is_atom(name), do: secret_name?(Atom.to_string(name))

  defp secret_name?(name) when is_binary(name) do
    String.valid?(name) and
      (Auth.credential_name?(name) or Regex.match?(@secret_name, String.downcase(name)))
  end

  defp secret_name?(name) when is_list(name),
    do: printable_charlist?(name) and secret_name?(List.to_string(name))

  defp secret_name?(_name), do: false

  defp printable_charlist?([char | rest]) when char in 32..126 or char in [9, 10, 13],
    do: printable_charlist?(rest)

  defp printable_charlist?([]), do: true
  defp printable_charlist?(_not_a_charlist), do: false

  # Walks a list cell by cell, so an improper tail (`["550 " | "x@y.z"]`) is
  # redacted instead of crashing `Enum.map/2`.
  defp walk_cons([head | tail]), do: [walk(head) | walk_cons(tail)]
  defp walk_cons([]), do: []
  defp walk_cons(improper_tail), do: walk(improper_tail)
end
