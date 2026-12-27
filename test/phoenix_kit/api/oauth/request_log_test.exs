defmodule PhoenixKit.API.OAuth.RequestLogTest do
  @moduledoc """
  What the Logger filter of `PhoenixKit.API.OAuth.RequestLog` does to an event, and that the kit
  registers it when its supervisor starts (a host's endpoint needs no option for it).
  """
  use ExUnit.Case, async: false

  alias PhoenixKit.API.OAuth.RequestLog

  @token String.duplicate("a", 43)

  defp event(message), do: %{level: :info, msg: {:string, message}, meta: %{}}
  defp conn(path), do: %Plug.Conn{request_path: path}

  describe "filter/2" do
    test "hides the token of a consent path in the request line, with and without a prefix" do
      for prefix <- ["", "/phoenix_kit"] do
        line = ["GET", ?\s, prefix <> "/oauth/consent/" <> @token]

        assert %{msg: {:string, ["GET", ?\s, redacted]}} = RequestLog.filter(event(line), [])
        assert redacted == prefix <> "/oauth/consent/[FILTERED]"
      end
    end

    test "hides the token of a consent path that carries a language, and drops the query" do
      assert RequestLog.redact("/oauth/consent/" <> @token <> "?lang=ru") ==
               "/oauth/consent/[FILTERED]?[FILTERED]"

      line = ["GET", ?\s, "/oauth/consent/" <> @token <> "?lang=ru"]

      assert %{msg: {:string, ["GET", ?\s, redacted]}} = RequestLog.filter(event(line), [])
      refute redacted =~ @token
    end

    test "hides it in the disconnect form's path and keeps the rest of the path" do
      line = ["POST", ?\s, "/oauth/consent/" <> @token <> "/revoke"]

      assert %{msg: {:string, ["POST", ?\s, "/oauth/consent/[FILTERED]/revoke"]}} =
               RequestLog.filter(event(line), [])
    end

    test "drops the query of any /oauth/ path (a code, a state)" do
      for path <- ["/oauth/authorize", "/oauth/token", "/oauth/callback"] do
        line = ["GET", ?\s, path <> "?code=SECRETCODE&state=SECRETSTATE"]

        assert %{msg: {:string, ["GET", ?\s, redacted]}} = RequestLog.filter(event(line), [])
        assert redacted == path <> "?[FILTERED]"
      end
    end

    test "hides the token in a plain text message" do
      assert %{msg: {:string, text}} =
               RequestLog.filter(event("could not render /oauth/consent/#{@token} for x"), [])

      assert text == "could not render /oauth/consent/[FILTERED] for x"
    end

    test "reads a message written as other chardata as one text" do
      token = @token

      # The request line nested another way, and with the path as a charlist.
      for line <- [
            [["GET", " "], ["/oauth/consent/", token]],
            ~c"GET /oauth/consent/" ++ String.to_charlist(token),
            ["GET ", ~c"/oauth/authorize?code=SECRETCODE"]
          ] do
        assert %{msg: {:string, redacted}} = RequestLog.filter(event(line), [])
        assert is_binary(redacted)
        refute redacted =~ token
        refute redacted =~ "SECRETCODE"
      end

      assert %{msg: {:string, "could not render /oauth/consent/[FILTERED] for x"}} =
               RequestLog.filter(
                 event(["could not render ", ["/oauth/consent/", token], " for x"]),
                 []
               )

      # Not chardata at all: as it is.
      odd = event([:not_chardata, "/oauth/consent/" <> token])
      assert RequestLog.filter(odd, []) == odd
    end

    test "leaves every other event as it is" do
      for line <- [
            ["GET", ?\s, "/users/log-in?return_to=%2Foauth"],
            ["GET", ?\s, "/oauth"],
            ["Sent", ?\s, "200", " in ", "3ms"],
            "plain message"
          ] do
        assert RequestLog.filter(event(line), []) == event(line)
      end

      report = %{level: :info, msg: {:report, %{path: "/oauth/consent/" <> @token}}, meta: %{}}
      assert RequestLog.filter(report, []) == report
    end
  end

  describe "the handoff redeem path" do
    test "hides the token in the request line, with and without a prefix" do
      for prefix <- ["", "/phoenix_kit"] do
        line = ["GET", ?\s, prefix <> "/handoff/" <> @token]

        assert %{msg: {:string, ["GET", ?\s, redacted]}} = RequestLog.filter(event(line), [])
        assert redacted == prefix <> "/handoff/[FILTERED]"
      end
    end

    test "leaves the three literal steps readable" do
      for path <- [
            "/handoff/start?lang=de&to=%2Fshop",
            "/handoff/prepare?return=a.test",
            "/handoff/mint?n=x"
          ] do
        line = ["GET", ?\s, path]
        assert RequestLog.filter(event(line), []) == event(line)
        assert RequestLog.redact(path) == path
      end

      assert RequestLog.redact("/phoenix_kit/handoff/start") == "/phoenix_kit/handoff/start"
      # A token that merely begins like a step name is still a token.
      assert RequestLog.redact("/handoff/starting" <> @token) == "/handoff/[FILTERED]"
    end

    test "hides it in a plain text message and in other chardata" do
      assert %{msg: {:string, "could not redeem /handoff/[FILTERED] for x"}} =
               RequestLog.filter(event("could not redeem /handoff/#{@token} for x"), [])

      for line <- [
            [["GET", " "], ["/handoff/", @token]],
            ~c"GET /handoff/" ++ String.to_charlist(@token)
          ] do
        assert %{msg: {:string, redacted}} = RequestLog.filter(event(line), [])
        assert is_binary(redacted)
        refute redacted =~ @token
        assert redacted =~ "/handoff/[FILTERED]"
      end
    end

    test "path/1 (what RequestTimer logs) has the token hidden" do
      assert RequestLog.path(conn("/phoenix_kit/handoff/" <> @token)) ==
               "/phoenix_kit/handoff/[FILTERED]"

      assert RequestLog.path(conn("/phoenix_kit/handoff/start")) == "/phoenix_kit/handoff/start"
    end

    # The router drops empty segments, so these all reach `redeem` with the same token.
    test "hides the token whichever way the router accepts its path spelled" do
      for path <- [
            "/handoff//" <> @token,
            "/handoff////" <> @token,
            "/handoff/" <> @token <> "/",
            "/handoff/" <> @token <> "//",
            "/handoff//" <> @token <> "//",
            "//phoenix_kit//handoff//" <> @token,
            "/phoenix_kit/handoff//" <> @token <> "?x=1"
          ] do
        redacted = RequestLog.redact(path)
        refute redacted =~ @token, "#{path} -> #{redacted}"
        assert redacted =~ "/[FILTERED]"

        line = ["GET", ?\s, path]
        assert %{msg: {:string, ["GET", ?\s, from_line]}} = RequestLog.filter(event(line), [])
        assert from_line == redacted
      end
    end

    test "a step's name after repeated slashes is still a step, not a token" do
      for path <- ["/handoff//start?lang=de", "/handoff///prepare", "/handoff//mint/"] do
        assert RequestLog.redact(path) == path
      end
    end

    test "a path that only mentions handoff is as it is" do
      for path <- ["/handoff", "/handoff-guide/" <> @token, "/shop/handoffs/" <> @token] do
        assert RequestLog.redact(path) == path
      end
    end
  end

  describe "the sign-in finish paths" do
    test "hides the one-time token, with and without a prefix, and keeps the query" do
      for prefix <- ["", "/phoenix_kit"], kind <- ["passkey", "qr-login"] do
        path = "#{prefix}/users/#{kind}/finish/#{@token}?return_to=%2Fadmin"

        assert RequestLog.redact(path) ==
                 "#{prefix}/users/#{kind}/finish/[FILTERED]?return_to=%2Fadmin"

        line = ["GET", ?\s, path]

        assert %{msg: {:string, ["GET", ?\s, redacted]}} = RequestLog.filter(event(line), [])
        assert redacted == RequestLog.redact(path)
      end
    end

    test "hides it in a plain text message, in other chardata, and in path/1" do
      assert %{msg: {:string, text}} =
               RequestLog.filter(
                 event("could not finish /users/passkey/finish/#{@token} for x"),
                 []
               )

      assert text == "could not finish /users/passkey/finish/[FILTERED] for x"

      for line <- [
            [["GET", " "], ["/users/qr-login/finish/", @token]],
            ~c"GET /users/passkey/finish/" ++ String.to_charlist(@token)
          ] do
        assert %{msg: {:string, redacted}} = RequestLog.filter(event(line), [])
        assert is_binary(redacted)
        refute redacted =~ @token
        assert redacted =~ "/finish/[FILTERED]"
      end

      assert RequestLog.path(conn("/users/passkey/finish/" <> @token)) ==
               "/users/passkey/finish/[FILTERED]"
    end

    test "hides sign-in finish and consent tokens after repeated slashes" do
      for path <- [
            "/users/passkey/finish//" <> @token,
            "/users/passkey//finish//" <> @token,
            "/users/qr-login/finish//" <> @token,
            "/users/qr-login//finish/" <> @token,
            "/oauth/consent//" <> @token,
            "/oauth//consent//" <> @token
          ] do
        redacted = RequestLog.redact(path)
        refute redacted =~ @token, "#{path} -> #{redacted}"
        assert redacted =~ "[FILTERED]"
      end
    end

    test "a path that only mentions a finish is as it is" do
      for path <- ["/users/passkey/finish", "/shop/finish/" <> @token, "/users/log-in"] do
        assert RequestLog.redact(path) == path
      end
    end
  end

  describe "path/1" do
    test "is the path with the consent token hidden" do
      assert RequestLog.path(conn("/oauth/consent/" <> @token)) == "/oauth/consent/[FILTERED]"
      assert RequestLog.path(conn("/mcp/admin")) == "/mcp/admin"
    end
  end

  describe "install/0" do
    setup do
      on_exit(fn -> RequestLog.install() end)
      _ = :logger.remove_primary_filter(:phoenix_kit_oauth_request_log)
      :ok
    end

    defp registered? do
      Enum.any?(
        :logger.get_primary_config().filters,
        &match?({:phoenix_kit_oauth_request_log, _}, &1)
      )
    end

    test "registers the filter once, and again is not an error" do
      refute registered?()
      assert RequestLog.install() == :ok
      assert RequestLog.install() == :ok
      assert registered?()
    end

    test "the kit's supervisor registers it when it starts" do
      refute registered?()
      assert {:ok, _spec} = PhoenixKit.Supervisor.init([])
      assert registered?()
    end
  end
end
