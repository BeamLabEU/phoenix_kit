defmodule PhoenixKitWeb.Live.Settings.SendErrorMessageTest do
  use ExUnit.Case, async: true

  alias PhoenixKitWeb.Live.Settings.SendErrorMessage

  # The request may have reached the provider.
  @maybe_sent [
    {:delivery_exception, :timeout},
    {:delivery_exception, ArgumentError},
    :timeout,
    :closed,
    %Mint.TransportError{reason: :timeout},
    %Finch.TransportError{reason: :closed},
    %Finch.Error{reason: :connection_closed},
    %Finch.Error{reason: :request_timeout},
    %Finch.HTTPError{reason: :invalid_status_line, module: Mint.HTTP1},
    %Mint.HTTPError{reason: :invalid_chunk_size, module: Mint.HTTP1},
    {502, "<html>bad gateway</html>"},
    {:send, {:network_failure, "smtp.test", {:error, :closed}}},
    {:send, {:unexpected_response, "smtp.test", ["???"]}},
    # Amazon SES: a 200 that cannot be read, and the failures of v1 that keep no status.
    {:acceptance_unknown, 200, "<html>"},
    %{code: "InternalFailure", message: "An internal error."},
    %{code: "ServiceUnavailable", message: "Try again."},
    %{code: "", message: ""},
    %{code: nil, message: nil},
    {503, %{code: "ServiceUnavailableException", message: "Try again."}},
    %Finch.Error{reason: :timeout},
    %Finch.Error{reason: :connection_process_went_down},
    %Finch.Error{reason: :read_only},
    # Not marked as a failure to connect, so the request may have left.
    %Finch.TransportError{reason: :ehostunreach},
    # Req, Swoosh's client in a new Phoenix project, wraps Finch and Mint, and
    # drops the mark that the connection never opened.
    %Req.HTTPError{protocol: :http2, reason: :connection_closed},
    %Req.HTTPError{protocol: :http2, reason: :read_only},
    %Req.HTTPError{protocol: :http2, reason: :request_timeout},
    %Req.HTTPError{protocol: :http1, reason: :invalid_status_line},
    %Req.TransportError{reason: :closed},
    %Req.TransportError{reason: :ehostunreach},
    %Req.TransportError{reason: :enetunreach},
    %Finch.TransportError{reason: :nxdomain}
  ]

  @never_left [
    {:not_sent, DBConnection.ConnectionError},
    {:invalid_header_value, "api-key", "secret-value\n"},
    %Finch.HTTPError{reason: {:invalid_header_value, "api-key", "secret-value\n"}},
    %Mint.HTTPError{reason: {:invalid_header_name, "bad name"}, module: Mint.HTTP1},
    %Mint.HTTPError{reason: {:invalid_request_target, "/a b"}, module: Mint.HTTP1},
    :nxdomain,
    %Mint.TransportError{reason: :econnrefused},
    {:retries_exceeded, {:network_failure, "smtp.test", {:error, :econnrefused}}},
    {:retries_exceeded, {:network_failure, "smtp.test", {:error, :timeout}}},
    %Finch.TransportError{reason: :timeout, phase: :connect},
    %Finch.TransportError{reason: :econnrefused, phase: :connect},
    %Finch.TransportError{reason: :closed, phase: :connect},
    %Finch.Error{reason: :could_not_connect},
    %Req.HTTPError{protocol: :http2, reason: :could_not_connect},
    %Req.HTTPError{protocol: :http2, reason: :disconnected},
    %Req.HTTPError{protocol: :http2, reason: :connection_not_ready},
    %Req.TransportError{reason: :econnrefused},
    %Req.TransportError{reason: :nxdomain},
    %Finch.Error{reason: :disconnected},
    %Finch.Error{reason: :connection_not_ready},
    :no_ca_store,
    :no_credentials,
    :no_relay
  ]

  @named [
    {:not_configured, "not set up"},
    {:deleted, "no longer exists"},
    {:unsupported_provider, "invalid setting"},
    {{:unsupported_provider, "carrier_pigeon"}, "invalid setting"},
    {{:invalid_smtp_port, "abc"}, "invalid setting"},
    {{:invalid_security, "rot13"}, "invalid setting"},
    {:invalid_ca_cert, "invalid setting"},
    {{:blocked, :blocklist}, "blocked"},
    {{:smtp_endpoint_refused, :blocked_port}, "ports 25, 465, 587"},
    {{:incomplete_credentials, ["host", "api_key"]}, "host, api_key"},
    {:swoosh_api_client_disabled, "HTTP client"},
    {{:send, {:permanent_failure, "smtp.test", "550 5.1.1 User unknown\r\n"}},
     "550 5.1.1 User unknown"},
    {{:retries_exceeded, {:temporary_failure, "smtp.test", "451 Try later\r\n"}},
     "451 Try later"},
    {{:no_more_hosts, {:permanent_failure, "smtp.test", :auth_failed}},
     "rejected the credentials"},
    {{:retries_exceeded, {:temporary_failure, "smtp.test", :tls_failed}}, "TLS connection"},
    {{:retries_exceeded, {:missing_requirement, "smtp.test", :tls}}, "required encryption"},
    {%Mint.TransportError{reason: {:tls_alert, {:unknown_ca, ~c"alert"}}}, "TLS connection"},
    {{401, %{"message" => "Key not found"}}, "denied access (HTTP 401)"},
    {%{code: "SignatureDoesNotMatch", message: "canonical string ..."},
     "denied access (SignatureDoesNotMatch)"},
    {%{code: "MessageRejected", message: "Email address is not verified."},
     "MessageRejected – Email address is not verified."},
    {{422, %{"errors" => [%{"message" => "Bad sender"}]}}, "refused the message: Bad sender"},
    {{429, "<html>slow down</html>"}, "refused the message: <html>slow down</html>"},
    {{400, "Bad request from boss@example.com"}, "Bad request from b***@example.com"},
    {{429, ""}, "refused the message."},
    {{403, %{}}, "denied access (HTTP 403)"},
    {{422, %{"Message" => "Sender signature not found"}},
     "refused the message: Sender signature not found"},
    {{400, %{code: "MessageRejected", message: "Email address is not verified."}},
     "MessageRejected – Email address is not verified."},
    {{429, %{code: "TooManyRequestsException", message: "Maximum sending rate exceeded."}},
     "TooManyRequestsException – Maximum sending rate exceeded."},
    {{400, %{code: "InvalidSignatureException", message: "canonical string ..."}},
     "denied access (InvalidSignatureException)"},
    {%Finch.TransportError{reason: {:tls_alert, {:unknown_ca, ~c"alert"}}, phase: :connect},
     "TLS connection"},
    {{:retries_exceeded,
      {:network_failure, "smtp.test", {:error, {:tls_alert, {:unknown_ca, ~c"alert"}}}}},
     "TLS connection"},
    {%Req.HTTPError{protocol: :http1, reason: {:invalid_header_value, "api-key", "zz\n"}},
     "line break"},
    {%Req.TransportError{reason: {:tls_alert, {:unknown_ca, ~c"alert"}}}, "TLS connection"},
    {:no_ca_store, "certificate store"},
    {:no_credentials, "user name or password"},
    {:no_relay, "no mail server address"}
  ]

  @unknown [
    :something_nobody_planned,
    {:weird, %{pid: self()}, ["a" | "b"]},
    <<255, 254>>,
    %RuntimeError{message: "secret: hunter2"},
    {:retries_exceeded, {:mystery, "smtp.test", :x}},
    %{__struct__: :not_a_module},
    nil
  ]

  test "says the message may have been sent when it may have" do
    for reason <- @maybe_sent do
      text = SendErrorMessage.flash(reason)
      assert text =~ ~r/may (or may not )?have been sent/, "#{inspect(reason)}: #{text}"
    end
  end

  test "says so only when it may have been sent" do
    for reason <- @never_left do
      text = SendErrorMessage.flash(reason)
      refute text =~ "have been sent", "#{inspect(reason)}: #{text}"
      refute text =~ "secret-value"
      refute text =~ "Unknown error", inspect(reason)
    end
  end

  test "names the common causes" do
    for {reason, expected} <- @named do
      text = SendErrorMessage.flash(reason)
      assert text =~ expected, "#{inspect(reason)}: #{text}"
    end
  end

  test "gives the general text for the rest, never the term" do
    for reason <- @unknown do
      assert SendErrorMessage.flash(reason) ==
               "Could not send test email: Unknown error. Details are in the server log.",
             inspect(reason)
    end
  end

  test "shows a reason an adapter gave as plain text, without claiming more than it says" do
    assert SendErrorMessage.flash("550 ops@example.com rejected") ==
             "Could not send test email: 550 o***@example.com rejected"

    refute SendErrorMessage.flash("refused password=hunter2") =~ "hunter2"
    assert SendErrorMessage.flash("  ") =~ "Unknown error"
  end

  test "a quoted reply is one short line without credentials" do
    reply = "535 bad password=hunter2\r\n" <> String.duplicate("x", 1000) <> <<0xFF>>
    text = SendErrorMessage.flash({:send, {:permanent_failure, "h", reply}})

    refute text =~ "hunter2"
    refute text =~ "\n"
    assert String.valid?(text)
    assert String.length(text) < 420
  end

  test "every text is translated in every language of the kit" do
    reasons = Enum.map(@named, &elem(&1, 0)) ++ @maybe_sent ++ @never_left ++ @unknown

    for locale <- ~w(de es et fr it pl ru uk zh), reason <- reasons do
      english = SendErrorMessage.flash(reason)

      translated =
        Gettext.with_locale(PhoenixKitWeb.Gettext, locale, fn ->
          SendErrorMessage.flash(reason)
        end)

      # The sentence after the shared opening, which is translated on its own.
      sentence = String.replace_prefix(english, "Could not send test email: ", "")
      refute translated =~ sentence, "#{locale}: #{english}"
      refute translated =~ "%{", "#{locale}: #{translated}"
    end
  end
end
