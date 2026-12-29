defmodule PhoenixKit.Mailer.Redaction do
  @moduledoc false
  # What a delivery error loses before it reaches a log or a page: addresses are
  # masked, credentials are replaced by `[FILTERED]`, and an email or an
  # exception is reduced to its struct's name. The exceptions of the HTTP
  # clients and of the Mua adapter keep their fields: they say why it failed.
  #
  # An error term is whatever an adapter, an HTTP client or a relay answered.
  # Credentials are recognised two ways: by the shape of the term (the value of
  # a refused header, the value under a credential's name in a pair or a map)
  # and, inside a text, by the usual ways one is written. This is a safety net,
  # not a guarantee: a secret in an unforeseen shape passes through.

  alias PhoenixKit.Activity.Changes
  alias PhoenixKit.API.Auth
  alias PhoenixKit.Mailer

  # The HTTP clients' own errors say why a request failed, and the Mua
  # adapter's are how a relay refuses a message (code, reply lines, host
  # names). Any other exception can hold what it was working on, the message and
  # its sign-in link among it.
  @client_errors [
    Finch.Error,
    Finch.HTTPError,
    Finch.TransportError,
    Mint.HTTPError,
    Mint.TransportError,
    Mua.SMTPError,
    Mua.TransportError,
    Req.HTTPError,
    Req.TransportError,
    Swoosh.Adapters.Mua.MultihostError
  ]

  @filtered "[FILTERED]"
  @unredactable "(reason withheld: it could not be redacted)"

  # A longer text is cut before the patterns run: some are quadratic, and a
  # log line or a job error shows far less than this.
  @max_text 10_000
  @cut " …(cut)"
  @too_long "(withheld: too long to redact)"

  # Names that neither the activity log nor the API counts as secrets.
  @own_secret_name ~r/(?:[_-]pass|\Apass|pwd|userinfo)\z/

  # A number under one of these mentions a token without being one.
  @counter ~r/_(?:count|limit|length|ttl)\z/

  # A tag that says what is wrong with a setting, not what the setting holds.
  @error_tag ~r/\A(?:invalid|missing|bad|incomplete)_/
  @identifier ~r/\A[a-z]+(?:_[a-z]+)*\z/

  # ASCII patterns with no `u` flag, so they also read a binary that is not
  # UTF-8. Blanks are listed, not `\s`, which in that mode may match a byte in
  # the middle of a character.
  @url_userinfo ~r{://[^/?# \t\r\n"'<>]*@}
  # A scheme word followed by something that does not read as an English word.
  @auth_scheme ~r"\b((?i:bearer|basic)[ \t]+)(?=[A-Za-z0-9._~+/=-]*(?:[0-9+/=._~-]|[a-z][A-Z]))[A-Za-z0-9._~+/=-]{8,}"
  # The SMTP login exchange carries the password in base64.
  @smtp_auth ~r"\b(AUTH[ \t]++(?:PLAIN|LOGIN)[ \t]++)[A-Za-z0-9+/]{8,}+={0,2}"i

  # The error tag that names a setting: the sign-in mode that was refused.
  @setting_tag "invalid_auth"

  # A value as it is written out: a string (its quotes escaped any number of
  # times), a charlist, a binary literal or a flat list, each to its end or to
  # the end of the text.
  @written ~S"""
  (?<esc>\\++)"(?:(?!\k<esc>")(?s:.))*+(?:\k<esc>")?|(?:~c)?"(?:[^"\\]++|\\.)*+"?|'[^']*'?|<<(?:"(?:[^"\\]++|\\.)*+"|[^>"]++|>(?!>))*+(?:>>)?|\[(?!FILTERED\])(?:[^\[\]"]++|"(?:[^"\\]++|\\.)*+")*+\]?
  """
  @written String.trim_trailing(@written, "\n")

  # `name: value`, `name=value`, `"name" => value`. `nil` is not hidden.
  @named_value Regex.compile!(
                 ~S"""
                 ((?:password|passwd|passphrase|(?<![a-z])pass|(?<![a-z])pwd|secret(?:[-_]?(?:access[-_]?)?key)?|api[-_]?key|access[-_]?key|private[-_]?key|authorization|signature|cookie|session[-_]?id|credentials?|salt|totp|(?<![a-z])otp|(?<![a-z])pin|(?:signing|master|license|ssh|hmac|client|auth|session)[-_]?key|token)(?:\\*+["'])?(?:>>)?[ \t]*+(?>=>|:|=)[ \t\r\n]*+)(?:(?i:bearer|basic|token)[ \t]+)?
                 """
                 |> String.trim_trailing("\n")
                 |> Kernel.<>(
                   ("(?:" <>
                      @written <>
                      ~S"""
                      |(?!\[FILTERED\]|(?:nil|null)(?![A-Za-z0-9_]))[^ \t\r\n"',;&]+)
                      """)
                   |> String.trim_trailing("\n")
                 ),
                 "i"
               )

  # `{"name", value}`, as a header or a keyword entry is inspected.
  @pair Regex.compile!(
          ~S"""
          (\{[ \t\r\n]*+(?::(?:\\*+")?|~c\\*+"|<<\\*+"|\\*+")?([A-Za-z0-9_.-]++)(?:\\*+")?(?:>>)?[ \t\r\n]*+,[ \t\r\n]*+)
          """
          |> String.trim_trailing("\n")
          |> Kernel.<>("(" <> @written <> ")")
        )

  # Mint's refusal of a header in words, as `Exception.message/1` gives it.
  @refused_message Regex.compile!(
                     ~S"""
                     (invalid value for header (?:\([^()\r\n]*+\) )?\\*+"[^"\\]*+\\*+": )
                     """
                     |> String.trim_trailing("\n")
                     |> Kernel.<>("(?:" <> @written <> ")")
                   )

  # Mint's refusal of a header, written out: the third element is its value.
  @refused_header Regex.compile!(
                    ~S"""
                    (invalid_header_value,[ \t\r\n]*+(?:~c|<<)?\\*+"[^"\\]*+\\*+"(?:>>)?[ \t\r\n]*+,[ \t\r\n]*+)
                    """
                    |> String.trim_trailing("\n")
                    |> Kernel.<>("(?:" <> @written <> ")")
                  )

  @known_keys ~r/\b(?:AKIA|ASIA)[0-9A-Z]{16}\b|\b(?:xkeysib|xsmtpsib)-[A-Za-z0-9_-]{8,}|\bSG\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}|\bkey-[0-9a-f]{32}\b|(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]+/

  @doc "The term with addresses masked and credentials hidden. Never raises."
  @spec term(term()) :: term()
  def term(value) do
    walk(value)
  rescue
    _ -> @unredactable
  end

  @doc "One text with credentials hidden and addresses masked, cut if very long."
  @spec text(binary()) :: binary()
  def text(value) when is_binary(value) do
    {value, mark} = cap(value)

    # Credentials first: the address pattern would otherwise take
    # `password@host` out of a URL and keep the password's first character.
    value
    |> replace(@url_userinfo, "://#{@filtered}@")
    |> replace(@auth_scheme, "\\1#{@filtered}")
    |> replace(@smtp_auth, "\\1#{@filtered}")
    |> replace(@refused_header, "\\1#{@filtered}")
    |> replace(@refused_message, "\\1#{@filtered}")
    |> replace_pairs()
    |> replace(@named_value, "\\1#{@filtered}")
    |> replace(@known_keys, @filtered)
    |> mask_addresses()
    |> Kernel.<>(mark)
  end

  # Cut at the last blank before the limit: a key or an address cut in the
  # middle would not be recognised, so the piece that was cut goes whole. A
  # blank is ASCII, so the cut never splits a character.
  defp cap(value) when byte_size(value) <= @max_text, do: {value, ""}

  defp cap(value) do
    head = binary_part(value, 0, @max_text)

    case :binary.matches(head, [" ", "\t", "\r", "\n"]) do
      [] ->
        {@too_long, ""}

      blanks ->
        {at, _} = List.last(blanks)
        {binary_part(head, 0, at), @cut}
    end
  end

  defp replace(value, pattern, replacement), do: Regex.replace(pattern, value, replacement)

  # The value of a pair that is kept is read again: it may be a text that holds
  # a pair of its own.
  defp replace_pairs(value) do
    Regex.replace(@pair, value, fn _match, start, name, written ->
      cond do
        not secret_name?(name) -> start <> replace_pairs(written)
        Regex.match?(@error_tag, name) and phrase?(written) -> start <> written
        true -> start <> @filtered
      end
    end)
  end

  # A quoted string with a blank in it; a binary literal or a list of bytes
  # has blanks too, and may be the secret spelled out.
  defp phrase?(written), do: written =~ ~r/\A(?:~c)?\\*+"/ and written =~ " "

  # In Unicode mode when the text is valid UTF-8, so a local part such as
  # `josé` is matched whole; a binary that is not UTF-8 is read byte-wise. The
  # lookbehind lets a match start only where a local part starts, without
  # which a long run with no `@` after it is read again from every position.
  defp mask_addresses(value) do
    pattern =
      if String.valid?(value),
        do: ~r/(?<![\w.!\#$%&'*+\/=?^`{|}~-])[\w.!\#$%&'*+\/=?^`{|}~-]+@[^\s<>"(),;:\[\]\\]+/u,
        else: ~r/(?<![\w.!\#$%&'*+\/=?^`{|}~-])[\w.!\#$%&'*+\/=?^`{|}~-]+@[^\s<>"(),;:\[\]\\]+/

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

  # A header, a keyword entry, or an error tag with its explanation.
  defp walk({name, value}) do
    if error_tag?(name) and explanation?(value),
      do: {name, walk(value)},
      else: {walk(name), walk_named(name, value)}
  end

  defp walk(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&walk/1) |> List.to_tuple()

  defp walk(%URI{userinfo: userinfo} = uri) when is_binary(userinfo),
    do: walk_struct(Map.merge(uri, %{userinfo: @filtered, authority: nil}))

  # A message carries what it was sent to say, a sign-in link among it.
  defp walk(%Swoosh.Email{}), do: Swoosh.Email

  defp walk(%{__struct__: module, __exception__: true} = error) when module in @client_errors,
    do: walk_struct(error)

  defp walk(%{__struct__: module, __exception__: true}), do: module

  defp walk(%_{} = struct), do: walk_struct(struct)
  defp walk(map) when is_map(map), do: walk_map(map)
  defp walk(other), do: other

  # A struct is not enumerable: its fields are redacted and put back, so it
  # still reads as what it is.
  defp walk_struct(struct), do: Map.merge(struct, struct |> Map.from_struct() |> walk_map())

  defp walk_map(map),
    do: Map.new(map, fn {name, value} -> {walk(name), walk_named(name, value)} end)

  # An atom says what was wrong (`nil`, `:expired`), and an empty value is
  # worth seeing; anything else under a credential's name is hidden whole.
  defp walk_named(name, value) do
    cond do
      not secret_name?(name) -> walk(value)
      is_atom(value) or value in ["", []] -> value
      is_integer(value) and Regex.match?(@counter, name_string(name)) -> value
      true -> @filtered
    end
  end

  defp error_tag?(name), do: is_atom(name) and Regex.match?(@error_tag, Atom.to_string(name))

  # A phrase, or the names of the fields that are wrong. A single word may as
  # well be the secret itself.
  defp explanation?(value) when is_binary(value),
    do: String.valid?(value) and String.trim(value) =~ " "

  defp explanation?([_ | _] = list), do: field_names?(list)
  defp explanation?(value), do: is_atom(value)

  defp field_names?([head | tail]),
    do: field_name?(head) and field_names?(tail)

  defp field_names?(rest), do: rest == []

  defp field_name?(name) when is_binary(name),
    do: String.valid?(name) and Regex.match?(@identifier, name)

  defp field_name?(name), do: is_atom(name)

  # The activity log's and the API's own lists of names, and what they lack.
  defp secret_name?(name) do
    text = name_string(name)

    text != @setting_tag and
      (Changes.secret_field?(text) or Auth.credential_name?(text) or
         Regex.match?(@own_secret_name, String.downcase(text)))
  end

  defp name_string(name) when is_atom(name), do: Atom.to_string(name)
  defp name_string(name) when is_binary(name), do: name

  defp name_string(name) when is_list(name),
    do: if(printable_charlist?(name), do: List.to_string(name), else: "")

  defp name_string(_name), do: ""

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
