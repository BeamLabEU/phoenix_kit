defmodule PhoenixKitWeb.Live.Settings.SendErrorMessage do
  @moduledoc false
  # The reason a test send failed, as a sentence for the administrator. The
  # term itself is never shown; the caller writes it to the log. The common
  # causes have their own words, the rest get a general text.
  #
  # Where the request may already have reached the provider, the text says the
  # message may have been sent, so nobody sends it twice by mistake.

  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Mailer.Redaction
  alias PhoenixKit.Mailer.SmtpEndpointPolicy

  @max_reply 300

  @invalid_settings [
    :invalid_smtp_port,
    :invalid_security,
    :invalid_verify_cert,
    :invalid_auth,
    :invalid_timeout
  ]

  # Refused while the request was being built: it never left.
  @bad_request_values [:invalid_header_name, :invalid_request_method, :invalid_request_target]

  # Network reasons that mean no connection was opened.
  @unreachable [:nxdomain, :econnrefused, :ehostunreach, :enetunreach]
  @network @unreachable ++ [:timeout, :closed, :econnreset]

  # `Finch.TransportError` and `Finch.HTTPError` are matched by name: the
  # oldest Finch the kit allows has neither struct.
  @transport_errors [Mint.TransportError, Finch.TransportError, Req.TransportError]

  # Req wraps both libraries' errors, and drops the mark that the connection
  # never opened: these two reasons can then follow a write.
  @unmarked_unreachable [:ehostunreach, :enetunreach]

  # A request Finch lost or gave up on once it may have left (`:read_only` can
  # cut a body that is still streaming), and one it never took.
  @finch_dropped [
    :connection_closed,
    :request_timeout,
    :timeout,
    :connection_process_went_down,
    :read_only
  ]
  @finch_refused [:could_not_connect, :disconnected, :connection_not_ready]

  # SES v1 answers that say the service failed, not that it refused: the status
  # is not in them, and an unreadable body leaves no code at all.
  @ses_failure_codes ["", nil, "InternalFailure", "ServiceUnavailable"]

  # SES error codes whose message can quote the signed request.
  @ses_credential_codes ~w(
    SignatureDoesNotMatch InvalidClientTokenId IncompleteSignature
    MissingAuthenticationToken UnrecognizedClientException InvalidSignatureException
  )

  @doc "The whole flash text for a failed test send."
  @spec flash(term()) :: String.t()
  def flash(:swoosh_api_client_disabled),
    do:
      gettext(
        "Could not send test email: Swoosh has no HTTP client. Your config sets config :swoosh, :api_client, false (phx.new puts it in config/dev.exs); set it to Swoosh.ApiClient.Finch and restart."
      )

  def flash({:incomplete_credentials, fields}) when is_list(fields),
    do:
      gettext(
        "Could not send test email: the send integration is missing required field(s): %{fields}",
        fields: Enum.map_join(fields, ", ", &to_string/1)
      )

  def flash(reason),
    do: gettext("Could not send test email: %{reason}", reason: message(reason))

  # Send settings
  defp message(reason) when reason in [:not_configured, :deleted],
    do:
      gettext(
        "The send integration is not set up or no longer exists. Check the email sending settings."
      )

  defp message(reason) when reason in [:unsupported_provider, :invalid_ca_cert],
    do: invalid_setting()

  defp message({:unsupported_provider, _}), do: invalid_setting()
  defp message({kind, _}) when kind in @invalid_settings, do: invalid_setting()

  defp message({:smtp_endpoint_refused, reason}) when reason in [:blocked_port, :blocked_host],
    do: SmtpEndpointPolicy.message(reason)

  defp message({:blocked, _}), do: gettext("Sending to this recipient is blocked.")

  # Refused by the SMTP client before it connects
  defp message(:no_ca_store),
    do:
      gettext(
        "No certificate store was found on this server, so the mail server cannot be verified and nothing was sent."
      )

  defp message(:no_credentials),
    do:
      gettext(
        "The mail server requires authentication, but the send integration has no user name or password, so nothing was sent."
      )

  defp message(:no_relay),
    do: gettext("The send integration has no mail server address, so nothing was sent.")

  # Failures inside the application
  defp message({:not_sent, _}),
    do:
      gettext(
        "An internal error occurred and the message was not sent. Details are in the server log."
      )

  defp message({:delivery_exception, :timeout}), do: no_confirmation()

  defp message({:delivery_exception, _}),
    do:
      gettext(
        "The mail adapter failed. The message may or may not have been sent; check before trying again."
      )

  # HTTP client errors. Structs come before the provider answers: an exception
  # may carry `code` and `message` too.
  defp message({:invalid_header_value, _, _}), do: bad_value()
  defp message(%{reason: {:invalid_header_value, _, _}}), do: bad_value()
  defp message(%{reason: {kind, _}}) when kind in @bad_request_values, do: bad_value()

  # Finch says when a connection never opened; without that mark the request
  # may have left, whatever the network reason reads like.
  defp message(%{__struct__: Finch.TransportError, phase: :connect, reason: {:tls_alert, _}}),
    do: tls_failed()

  defp message(%{__struct__: Finch.TransportError, phase: :connect}), do: cannot_connect()
  defp message(%{__struct__: Finch.TransportError, phase: nil}), do: no_confirmation()

  # `Req.HTTPError` and `Req.TransportError` are matched by name: Req is not
  # loaded in every installation.
  defp message(%{__struct__: Req.TransportError, reason: reason})
       when reason in @unmarked_unreachable,
       do: no_confirmation()

  defp message(%module{reason: reason}) when module in @transport_errors, do: transport(reason)

  defp message(%{__struct__: Req.HTTPError, reason: reason}) when reason in @finch_refused,
    do: cannot_connect()

  defp message(%{__struct__: Req.HTTPError}), do: no_confirmation()

  defp message(%Finch.Error{reason: reason}) when reason in @finch_refused,
    do: cannot_connect()

  # The request had left; what came back could not be read.
  defp message(%Finch.Error{reason: reason}) when reason in @finch_dropped,
    do: no_confirmation()

  defp message(%{__struct__: Finch.HTTPError}), do: no_confirmation()
  defp message(%Mint.HTTPError{}), do: no_confirmation()
  defp message(%_{}), do: unknown()

  defp message(reason) when reason in @network, do: transport(reason)

  # SMTP, as gen_smtp reports it
  defp message({type, {kind, _host, detail}})
       when type in [:retries_exceeded, :no_more_hosts, :send],
       do: smtp(type, kind, detail)

  # Amazon SES. v2 answers 200 with a body it cannot vouch for, or a status
  # with the code and the words; v1 answers the code and the words alone.
  defp message({:acceptance_unknown, _, _}), do: no_confirmation()

  defp message(%{code: code, message: _}) when code in @ses_credential_codes,
    do: rejected_credentials(code)

  defp message(%{code: code, message: _}) when code in @ses_failure_codes, do: no_confirmation()

  defp message(%{code: code, message: text}), do: refused(join(code, text))

  defp message({status, %{code: code}})
       when is_integer(status) and code in @ses_credential_codes,
       do: rejected_credentials(code)

  # HTTP API providers
  defp message({status, _body}) when status in [401, 403],
    do: rejected_credentials("HTTP #{status}")

  # A gateway can fail after the provider took the message.
  defp message({status, _body}) when is_integer(status) and status >= 500,
    do: no_confirmation()

  defp message({status, body}) when is_integer(status), do: refused(body_text(body))

  # A reason the adapter wrote as text is shown as it is, redacted: nothing
  # says whether it is a refusal, so no more is claimed.
  defp message(text) when is_binary(text) do
    with true <- String.valid?(text),
         line when line != "" <- quoted(text) do
      line
    else
      _ -> unknown()
    end
  end

  defp message(_), do: unknown()

  defp smtp(_, :permanent_failure, :auth_failed),
    do: gettext("The mail provider rejected the credentials.")

  defp smtp(_, _, :tls_failed), do: tls_failed()

  defp smtp(_, kind, reply) when kind in [:permanent_failure, :temporary_failure],
    do: refused(reply)

  defp smtp(_, :missing_requirement, _),
    do: gettext("The mail server does not offer the required encryption or authentication.")

  # With `:send` the session was already open: a lost connection does not say
  # the server has not taken the message.
  defp smtp(:send, kind, _) when kind in [:network_failure, :unexpected_response],
    do: no_confirmation()

  defp smtp(_, :network_failure, {:error, {:tls_alert, _}}), do: tls_failed()
  defp smtp(_, :network_failure, _), do: cannot_connect()
  defp smtp(_, _, _), do: unknown()

  defp transport({:tls_alert, _}), do: tls_failed()
  defp transport(reason) when reason in @unreachable, do: cannot_connect()
  defp transport(_), do: no_confirmation()

  defp invalid_setting,
    do: gettext("The send integration has an invalid setting. Check the connection.")

  defp bad_value,
    do:
      gettext(
        "A key or another value in the send integration contains a line break or an invisible character, so nothing was sent. Enter the value again."
      )

  defp tls_failed, do: gettext("The TLS connection to the mail server failed.")

  defp cannot_connect,
    do: gettext("Could not connect to the mail server, so nothing was sent. Check its address.")

  defp no_confirmation,
    do:
      gettext(
        "The mail server did not confirm the message. It may have been sent; check before trying again."
      )

  # A provider may answer the same way for a wrong key and for an address it
  # does not let in, so the log, which has its words, is named too.
  defp rejected_credentials(code),
    do:
      gettext(
        "The mail provider rejected the credentials or denied access (%{code}). Details are in the server log.",
        code: code
      )

  defp unknown, do: gettext("Unknown error. Details are in the server log.")

  # The provider's own words: valid text, one line, no credentials, short.
  defp refused(reply) do
    case quoted(reply) do
      "" -> gettext("The mail provider refused the message.")
      text -> gettext("The mail provider refused the message: %{reply}", reply: text)
    end
  end

  defp quoted(text) when is_binary(text) do
    text =
      text
      |> String.replace_invalid("?")
      |> Redaction.text()
      |> String.replace(~r/\s+/u, " ")
      |> String.trim()

    if String.length(text) > @max_reply,
      do: String.slice(text, 0, @max_reply) <> "…",
      else: text
  end

  defp quoted(_), do: ""

  defp join(code, text) do
    [quoted(code), quoted(text)] |> Enum.reject(&(&1 == "")) |> Enum.join(" – ")
  end

  # Brevo and Mailgun say "message", Postmark "Message", SendGrid "errors",
  # SES v2 comes with atom keys, and a body that is not JSON stays a string.
  defp body_text(text) when is_binary(text), do: text
  defp body_text(%{code: code, message: text}), do: join(code, text)
  defp body_text(%{"message" => text}), do: text
  defp body_text(%{"Message" => text}), do: text

  defp body_text(%{"errors" => [%{"message" => text} | _]}), do: text
  defp body_text(_), do: nil
end
