defmodule PhoenixKit.MailerTest.FakeBrevoApiClient do
  @moduledoc false
  # Stands in for `Swoosh.ApiClient` (`config :swoosh, :api_client, ...`)
  # so the real `Swoosh.Adapters.Brevo` code path can be exercised without
  # any real HTTP call — `post/4` runs synchronously in the calling
  # (test) process, so messaging `self()` is safe.
  @behaviour Swoosh.ApiClient

  @impl true
  def post(url, headers, body, _email) do
    send(self(), {:fake_brevo_post, url, headers, body})

    Process.get(
      :fake_brevo_response,
      {:ok, 201, [], JSON.encode!(%{"messageId" => "test-message-id"})}
    )
  end
end

defmodule PhoenixKit.Modules.Emails.RateLimiter do
  @moduledoc false
  # Stands in for the optional `emails` package's real RateLimiter (core has
  # no dependency on `phoenix_kit_emails` — confirmed absent from
  # `mix.exs`), so `Mailer.check_recipient_allowed/1`'s soft-call
  # (`Code.ensure_loaded?/1` + `function_exported?/3` + `apply/3`) can be
  # exercised for real instead of only the "module absent" branch — the
  # same reason `FakeBrevoApiClient`/`TrackingProvider` below stand in for
  # other optional/external behaviour. Mirrors the real
  # `check_blocklist/1` contract: `:ok | {:blocked, reason}`, deterministic on
  # the recipient address so no shared mutable state is needed.
  #
  # The Mailer deliberately calls `check_blocklist/1`, NOT `check_limits/1` —
  # the latter also enforces per-recipient/global send caps, which must not
  # gate app-wide mail or cap bulk broadcasts (see the Mailer's note).
  def check_blocklist("blocked@example.com"), do: {:blocked, :blocklist}

  def check_blocklist("broken@example.com"),
    do: raise(ArgumentError, "no row for broken@example.com")

  def check_blocklist(_address), do: :ok
end

defmodule PhoenixKit.MailerTest.TrackingProvider do
  @moduledoc false
  # A `PhoenixKit.Email.Provider` implementation that notifies the test
  # process on intercept/after-send, to prove `deliver_via_integration/3`
  # preserves the same tracking seam `deliver_email/2` uses. All other
  # callbacks mirror `PhoenixKit.Email.DefaultProvider`'s no-ops.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(email, opts) do
    send(self(), {:intercept_before_send_called, opts})
    email
  end

  @impl true
  def handle_after_send(_email, result) do
    send(self(), {:handle_after_send_called, result})
    :ok
  end

  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerTest.QueuingProvider do
  @moduledoc false
  # Implements the OPTIONAL `maybe_enqueue/2` callback, to prove the queue seam:
  # the offer short-circuits the send, the caller gets the queued shape back, and
  # a worker re-sending with `skip_queue: true` / `already_intercepted: true`
  # reaches the adapter without being offered (or intercepted) a second time.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(email, opts) do
    send(self(), {:intercept_before_send_called, opts})
    email
  end

  @impl true
  def maybe_enqueue(_email, opts) do
    send(self(), {:maybe_enqueue_called, opts})
    {:queued, "queue-ref-1"}
  end

  @impl true
  def handle_after_send(_email, result) do
    send(self(), {:handle_after_send_called, result})
    :ok
  end

  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerTest.ConnectionKeepingQueuingProvider do
  @moduledoc false
  # A queue that says it re-sends through the chosen connection
  # (`queues_integration_sends?/0`), so explicit-connection sends are offered to it.
  @behaviour PhoenixKit.Email.Provider

  alias PhoenixKit.MailerTest.QueuingProvider

  # A plain function, as the emails package defines it (not a callback).
  def queues_integration_sends?, do: true

  @impl true
  defdelegate intercept_before_send(email, opts), to: QueuingProvider
  @impl true
  defdelegate maybe_enqueue(email, opts), to: QueuingProvider
  @impl true
  defdelegate handle_after_send(email, result), to: QueuingProvider
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerTest do
  # async: false — one test swaps the global `:swoosh, :api_client` and
  # `:phoenix_kit, :email_provider` app env, which `Mailer.deliver_email/2`
  # and other adapters read too; keep it from racing concurrently-running
  # async test files.
  use PhoenixKit.DataCase, async: false

  import Swoosh.Email

  alias PhoenixKit.Integrations
  alias PhoenixKit.Mailer
  alias PhoenixKit.Mailer.Redaction
  alias PhoenixKit.MailerTest.FakeBrevoApiClient
  alias PhoenixKit.MailerTest.TrackingProvider
  alias PhoenixKit.Settings

  describe "describe_delivery_error/1" do
    test "masks an address with a non-ASCII local part" do
      line = Mailer.describe_delivery_error("550 <josé@example.com> rejected")
      refute line =~ "josé"
      assert line =~ "j***@example.com"
    end

    test "still reads a binary that is not UTF-8" do
      assert Redaction.term(<<"550 ", 0xFF, " a@b.cc">>) == <<"550 ", 0xFF, " a***@b.cc">>
    end
  end

  describe "describe_delivery_error/1 and the Mua adapter" do
    # Swoosh's Mua adapter returns a relay's ordinary refusal as an exception.
    # mua is not a dependency here, so the structs are written out.
    defp mua_error(module, fields),
      do: Map.merge(%{__struct__: module, __exception__: true}, fields)

    test "keeps what the relay answered, with the address masked" do
      for {code, text} <- [
            {550, "5.1.1 <other.person@example.org> user unknown"},
            {535, "5.7.8 authentication failed for other.person@example.org"}
          ] do
        error = mua_error(Mua.SMTPError, %{code: code, lines: ["#{code} #{text}"]})
        line = Mailer.describe_delivery_error(error)

        assert line =~ "Mua.SMTPError"
        assert line =~ "#{code} " <> String.replace(text, "other.person", "o***")
        refute line =~ "other.person"
      end
    end

    test "keeps why the relay could not be reached and which hosts were mixed" do
      unreachable = mua_error(Mua.TransportError, %{reason: :econnrefused})
      assert Mailer.describe_delivery_error(unreachable) =~ ":econnrefused"

      mixed =
        mua_error(Swoosh.Adapters.Mua.MultihostError, %{hosts: ["a.example", "b.example"]})

      assert Mailer.describe_delivery_error(mixed) =~ "b.example"
    end
  end

  describe "describe_delivery_error/1 hides credentials" do
    # No known prefix, so only the shape of the term can give it away.
    @secret "zz-opaque-9f3c1a\n"
    @visible "zz-opaque-9f3c1a"

    defp mint_header_error do
      %Mint.HTTPError{
        reason: {:invalid_header_value, "api-key", @secret},
        module: Mint.HTTP1
      }
    end

    test "the value of a header the HTTP client refused" do
      for reason <- [
            mint_header_error(),
            Finch.HTTPError.from_mint(mint_header_error()),
            {:invalid_header_value, "x-custom", @secret}
          ] do
        line = Mailer.describe_delivery_error(reason)

        refute line =~ @visible
        assert line =~ "invalid_header_value"
        assert line =~ "[FILTERED]"
      end
    end

    test "the value under a credential name, in a pair, a keyword list or a map" do
      names = ~w(password passwd secret secret_key access_key api_key api-key apikey token
                 session_token authorization signature client_secret private_key cookie)

      for name <- names ++ ["X-Postmark-Server-Token", "X-Api-Key", "Proxy-Authorization"] do
        for reason <- [
              {name, @visible},
              [{name, @visible}],
              %{name => @visible},
              {:adapter_config, %{"nested" => [%{name => @visible}]}}
            ] do
          line = Mailer.describe_delivery_error(reason)
          refute line =~ @visible, "#{name}: #{line}"
        end
      end

      for reason <- [
            [adapter: Swoosh.Adapters.Brevo, api_key: @visible],
            %{secret_key: @visible},
            %{password: String.to_charlist(@visible)},
            {:authorization, ["Token ", @visible]},
            %{token: %{value: @visible}},
            %KeyError{key: :relay, term: [password: @visible]}
          ] do
        refute Mailer.describe_delivery_error(reason) =~ @visible, inspect(reason)
      end
    end

    test "the header a Req error refused, in the term and in its message" do
      error = %Req.HTTPError{
        protocol: :http1,
        reason: {:invalid_header_value, "x-custom", "zz-opaque-9f3c1a\n"}
      }

      for reason <- [error, {:error, error}, Exception.message(error)] do
        refute Mailer.describe_delivery_error(reason) =~ "zz-opaque", inspect(reason)
      end
    end

    test "an error tag written out keeps its phrase, never bytes" do
      text = ~S|{:invalid_token, "token has expired"}|
      assert Redaction.text(text) == text

      for text <- [
            "{:invalid_token, <<122, 122, 45, 111>>}",
            "{:invalid_token, [122, 122, 45, 111]}",
            ~S|{:bad_password, "zz-opaque"}|
          ] do
        assert Redaction.text(text) =~ ~r/, \[FILTERED\]\}\z/, text
      end
    end

    test "a pair whose name is a bare atom, as Erlang writes it" do
      for text <- [
            ~S|{password,<<"zz-opaque-9f3c1a">>}|,
            ~S|{password,"zz-opaque-9f3c1a"}|
          ] do
        assert Redaction.text(text) == "{password,[FILTERED]}"
      end
    end

    test "a list under a secret name, whatever it holds" do
      for {text, redacted} <- [
            {~S|{"password", ["zz-opaque-9f3c1a"]}|, ~S|{"password", [FILTERED]}|},
            {~S|[api_key: ["zz-opaque-9f3c1a"]]|, "[api_key: [FILTERED]]"},
            {~S|password: [<<"zz-opaque">>, 'x'], retry|, "password: [FILTERED], retry"}
          ] do
        assert Redaction.text(text) == redacted
      end

      assert Redaction.text("password: [FILTERED], x") == "password: [FILTERED], x"
    end

    test "one word under an error tag in a term is hidden" do
      for tag <- [:invalid_token, :bad_password, :missing_api_key] do
        assert Redaction.term({:error, {tag, @visible}}) == {:error, {tag, "[FILTERED]"}}
      end
    end

    test "the refused sign-in mode is shown, being a setting and no credential" do
      assert Redaction.term({:invalid_auth, "ntlm"}) == {:invalid_auth, "ntlm"}
      assert Redaction.text(~S|{:invalid_auth, "ntlm"}|) == ~S|{:invalid_auth, "ntlm"}|
      assert Redaction.term(%{auth: @visible}) == %{auth: "[FILTERED]"}
    end

    test "an exception is named and nothing it holds is shown, wherever it sits" do
      held = "https://site.test/users/magic-link/SIGNIN-TOKEN"

      assert Redaction.term({:error, [%{cause: %KeyError{key: :a, term: held}}]}) ==
               {:error, [%{cause: KeyError}]}

      assert Redaction.term(%ArgumentError{message: held}) == ArgumentError
      assert Redaction.term(%Jason.EncodeError{message: held}) == Jason.EncodeError
    end

    test "a message is named and nothing of it is shown, wherever it sits" do
      link = "https://site.test/users/magic-link/SIGNIN-TOKEN"
      email = Swoosh.Email.text_body(Swoosh.Email.new(), link)

      assert Redaction.term({:badmatch, email}) == {:badmatch, Swoosh.Email}

      assert Redaction.term({:error, [%{request: email}]}) ==
               {:error, [%{request: Swoosh.Email}]}
    end

    test "what a provider or an HTTP client answered stays readable" do
      for {reason, kept} <- [
            {{400, %{"code" => "invalid_parameter", "message" => "sender is not valid"}},
             ["400", "invalid_parameter", "sender is not valid"]},
            {{:permanent_failure, ~c"smtp.test", "550 mailbox unavailable"},
             ["permanent_failure", "550 mailbox unavailable"]},
            {%Mint.TransportError{reason: :econnrefused},
             ["Mint.TransportError", ":econnrefused"]},
            {%Finch.Error{reason: :connection_closed}, ["Finch.Error", ":connection_closed"]},
            {%Req.TransportError{reason: :timeout}, ["Req.TransportError", ":timeout"]}
          ],
          text <- kept do
        assert Mailer.describe_delivery_error(reason) =~ text
      end
    end

    test "names that only mention a credential keep their value" do
      for {reason, kept} <- [
            {{:incomplete_credentials, ["api_key", "password"]}, "api_key"},
            {{:invalid_auth, "perhaps"}, "perhaps"},
            {{:missing_api_key, "set it in the integration"}, "set it in the integration"},
            {{:bad_token, "it was revoked"}, "it was revoked"},
            {%{token_count: 12}, "12"},
            {{:invalid_token, :expired}, ":expired"},
            {%{secret: nil}, "nil"}
          ] do
        assert Mailer.describe_delivery_error(reason) =~ kept
      end
    end

    test "known kinds of key written inside a text" do
      for secret <- [
            "AKIAABCDEFGHIJKLMNOP",
            "ASIAABCDEFGHIJKLMNOP",
            "xkeysib-0123456789abcdef-QrStUv",
            "xsmtpsib-0123456789abcdef-QrStUv",
            "SG.abcdefgh12345678.ijklmnop90123456",
            "key-" <> String.duplicate("0123456789abcdef", 2),
            "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.sig_nature-part"
          ] do
        line = Mailer.describe_delivery_error(%{"message" => "key #{secret} is not valid"})
        refute line =~ secret, line
        assert line =~ "is not valid"
      end
    end

    test "a written-out credential: header scheme, name and value" do
      for text <- [
            "sent Bearer zz-opaque-9f3c1a",
            "sent Basic dXNlcjp6ei1vcGFxdWU=",
            "bad password=zz-opaque-9f3c1a, retry",
            ~s(expected [:api_key] to be set, got: [api_key: "zz-opaque-9f3c1a"]),
            ~s({"secret_key": "zz-opaque-9f3c1a"}),
            ~s(%{"client_secret" => "zz-opaque-9f3c1a"}),
            ~s|invalid value for header "api-key": "zz-opaque-9f3c1a\\n"|,
            "GET /send?api_key=zz-opaque-9f3c1a&x=1"
          ] do
        line = Mailer.describe_delivery_error(text)
        refute line =~ "zz-opaque", line
        refute line =~ "dXNlcjp6", line
      end
    end

    test "an unquoted value goes whole, brackets and all" do
      line = Mailer.describe_delivery_error("password=zz[op]aq{ue}<9f>)3c, retry")

      assert line == inspect("password=[FILTERED], retry")
    end

    test "login and password in a URL, whole, before addresses are masked" do
      for url <- [
            "smtp://mailer:zz-opaque-9f3c1a@relay.example.com:587",
            "https://user%40corp:zz-opaque-9f3c1a@relay.example.com/send"
          ] do
        line = Mailer.describe_delivery_error("could not reach #{url}")
        refute line =~ "zz-opaque"
        refute line =~ "z***"
        refute line =~ "mailer:"
        assert line =~ "relay.example.com"
      end
    end

    test "ordinary provider replies are left alone" do
      for text <- [
            "535 5.7.8 Basic Authentication is disabled",
            "Invalid password, please check your settings",
            "Bearer token missing"
          ] do
        assert Mailer.describe_delivery_error(text) == inspect(text)
      end
    end

    test "ordinary shapes come back as they are, not as the withheld marker" do
      pid = self()
      ref = make_ref()

      for reason <- [
            nil,
            42,
            pid,
            ref,
            &String.length/1,
            <<255, 254>>,
            ["a" | "b"],
            {},
            [],
            %{__struct__: :not_a_module, port: 587},
            [?a | "b"]
          ] do
        assert Redaction.term(reason) === reason
      end

      assert Redaction.term([{:password, "a"} | :tail]) == [{:password, "[FILTERED]"} | :tail]
      assert Redaction.term(<<"password=", 0xFF, " x">>) == "password=[FILTERED] x"

      assert Redaction.term(%{self() => "x", {1, 2} => "y", password: self()}) ==
               %{self() => "x", {1, 2} => "y", password: "[FILTERED]"}

      assert Redaction.term({:invalid_header_value, "a", <<255>>}) ==
               {:invalid_header_value, "a", "[FILTERED]"}
    end

    test "a value written as a charlist or a binary literal goes whole" do
      for text <- [
            ~S|api_key: ~c"zz-opaque 9f3c1a"|,
            ~S|secret: <<"zz-opaque>9f3c1a">>|,
            ~S|password = <<122, 122, 45, 111, 112, 97, 113, 117, 101, 10>>|,
            ~S|%{"token" => [122, 122, 45, 111, 112, 97, 113, 117, 101]}|,
            "api_key:\n  <<122, 122, 45, 111,\n  112, 97, 113, 117, 101, ...>>"
          ] do
        line = Redaction.text(text <> " then more")
        refute line =~ "opaque", line
        refute line =~ "112", line
        assert line =~ "then more", line
      end
    end

    test "a pair or a refused header written out in a text" do
      for text <- [
            ~S|{"api-key", "zz-opaque-9f3c1a"}|,
            ~S|[{:secret, "zz-opaque-9f3c1a"}]|,
            ~S|{<<"x-api-key">>, <<"zz-opaque-9f3c1a">>}|,
            ~S|{:invalid_header_value, "x-custom", "zz-opaque-9f3c1a\n"}|,
            ~S|{:invalid_header_value, "api-key", <<122, 122, 45, 111, 112, 97, 113>>}|,
            ~S|body: "{\\\"api_key\\\":\\\"zz-opaque\\\\n9f3c1a\\\"}"|,
            "AUTH PLAIN AHp6LW9wYXF1ZQB6ei1vcGFxdWU="
          ] do
        line = Redaction.text(text)
        refute line =~ "opaque", line
        refute line =~ "9f3c1a", line
        refute line =~ "112", line
        refute line =~ "AHp6", line
        assert line =~ "[FILTERED]", line
      end

      assert Redaction.text(~S|{"content-type", "application/json"}|) ==
               ~S|{"content-type", "application/json"}|
    end

    test "names the activity log counts as secrets, and the ones only this module knows" do
      for name <- ~w(passphrase client_credential cookie session_id otp pin private_key
                     smtp_pass pass db_pwd bearer userinfo) do
        assert Redaction.term({name, "zzopaque"}) == {name, "[FILTERED]"}, name
      end

      # A charlist name counts too; it is read as text on the way.
      assert Redaction.term({~c"api-key", "zzopaque"}) == {"api-key", "[FILTERED]"}

      assert Redaction.term([{<<"password", 0xFF>>, "zzopaque"}, {:relay, "smtp.test"}]) ==
               [{<<"password", 0xFF>>, "[FILTERED]"}, {:relay, "smtp.test"}]
    end

    test "names written in a text that the activity log counts as secrets" do
      for name <- ~w(passphrase cookie session_id smtp_pass pwd client_credential salt totp
                     otp pin signing_key client_key hmac_key) do
        assert Redaction.text("#{name}=zzopaque, retry") == "#{name}=[FILTERED], retry"
      end
    end

    test "a charlist is read as the text it is" do
      assert Redaction.term(~c"535 boss@example.com password=zzopaque") ==
               "535 b***@example.com password=[FILTERED]"
    end

    test "the value after a name and a scheme word" do
      assert Redaction.text("authorization: Bearer opaquevaluehere, retry") ==
               "authorization: [FILTERED], retry"
    end

    test "the login of a URI struct, its authority included" do
      uri = %URI{
        scheme: "smtp",
        userinfo: "mailer:zzopaque",
        authority: "mailer:zzopaque@relay.test:587",
        host: "relay.test",
        port: 587
      }

      assert {:error, %URI{userinfo: "[FILTERED]", authority: nil, host: "relay.test"}} =
               Redaction.term({:error, uri})
    end

    test "no value is not hidden, and the bracket after it stays" do
      for text <- [
            "%{api_key: nil}",
            "[password: nil, port: 25]",
            ~S|%{"secret" => nil}|,
            "api_key => nil",
            ~S|{"token": null}|,
            "{:secret, nil}"
          ] do
        assert Redaction.text(text) == text
      end

      assert Redaction.text("password: nilsson-zz1, x") == "password: [FILTERED], x"
    end

    test "a text too long is cut before the replacements, never through a secret" do
      # 10 000 bytes is the limit; the filler ends just short of it.
      for {filler, tail} <- [
            {String.duplicate("a ", 4_995), "password=zzopaque-4b7e2d rest"},
            {String.duplicate("a ", 4_998), "boss@example.com rest"},
            {String.duplicate("a ", 4_989), ~S|api_key: "zz opaque 4b7e2d" rest|}
          ] do
        line = Redaction.text(filler <> tail)
        refute line =~ "zzopaque", line
        refute line =~ "boss", line
        refute line =~ "opaque", line
        assert byte_size(line) <= 10_100
        assert String.ends_with?(line, "(cut)")
      end
    end

    test "a text cut inside a many-byte character stays valid UTF-8" do
      input = "josé@example.com  " <> String.duplicate("я я", 4_000)
      # The limit falls inside a character.
      refute String.valid?(binary_part(input, 0, 10_000))

      line = Redaction.text(input)

      assert String.valid?(line)
      assert line =~ "j***@example.com"
      assert String.ends_with?(line, "(cut)")
    end

    test "a long text that is one unbroken piece is withheld whole" do
      for text <- [String.duplicate("z", 20_000), String.duplicate("я", 20_000)] do
        assert Redaction.text(text) == "(withheld: too long to redact)"
      end

      line = Redaction.text(<<0xFF, " boss@example.com ">> <> String.duplicate("a ", 9_000))
      assert line =~ "b***@example.com"
    end

    # Inputs that made a pattern try again at every position.
    test "a megabyte takes no noticeable time" do
      for text <- [
            String.duplicate("-eyJ", 250_000),
            String.duplicate("a", 1_000_000) <> " @",
            String.duplicate("-eyJ ", 200_000),
            String.duplicate("a@", 500_000)
          ] do
        {micros, _} = :timer.tc(fn -> Redaction.term({:error, text}) end)
        assert micros < 2_000_000, "#{micros} µs for #{binary_part(text, 0, 8)}…"
      end

      # Just under the limit, where nothing is cut.
      # Twenty times over, so that a quadratic pattern stands out of the noise.
      for text <- [String.duplicate("-eyJ", 2_400), String.duplicate("a", 9_900) <> " @"] do
        {micros, _} = :timer.tc(fn -> for _ <- 1..20, do: Redaction.text(text) end)
        # A quadratic fallback takes 13-20 s; a loaded machine can take 1 s.
        assert micros < 4_000_000, "#{micros} µs for #{binary_part(text, 0, 8)}…"
      end
    end

    test "the delivery log line hides them too" do
      original = Application.get_env(:swoosh, :api_client)
      Application.put_env(:swoosh, :api_client, FakeBrevoApiClient)
      on_exit(fn -> Application.put_env(:swoosh, :api_client, original) end)

      {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "secret-log")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => @visible})

      reason = Finch.HTTPError.from_mint(mint_header_error())
      Process.put(:fake_brevo_response, {:error, reason})

      email =
        new()
        |> to("someone@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Secret in the error")

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, ^reason} = Mailer.deliver_via_integration(email, uuid)
        end)

      assert log =~ "[PhoenixKit.Mailer] FAILED"
      assert log =~ "invalid_header_value"
      refute log =~ @visible
    end
  end

  describe "reserved placeholder recipients" do
    test "drops .invalid from to, cc and bcc while delivering to real recipients" do
      email =
        new()
        |> to(["org@organization.invalid", "real@example.com"])
        |> cc("api@service.invalid")
        |> bcc(["other@Sub.INVALID", "copy@example.com"])
        |> Swoosh.Email.from("from@example.com")
        |> subject("Hi")

      assert {:ok, _} = Mailer.deliver_email(email)
      assert_received {:email, sent}
      assert sent.to == [{"", "real@example.com"}]
      assert sent.cc == []
      assert sent.bcc == [{"", "copy@example.com"}]
    end

    test "an all-placeholder message is suppressed before either transport is resolved" do
      email = new() |> to("org@organization.invalid") |> cc("api@service.invalid")
      assert {:ok, %{suppressed: true}} = Mailer.deliver_email(email)
      assert {:ok, %{suppressed: true}} = Mailer.deliver_via_integration(email, UUIDv7.generate())
      refute_received {:email, _}
    end
  end

  describe "swoosh_config_for/1" do
    test "aws_ses credentials build an AmazonSES adapter config" do
      creds = %{
        "provider" => "aws_ses",
        "access_key" => "AKIA_T",
        "secret_key" => "S",
        "aws_region" => "eu-central-1"
      }

      assert {:ok, {Swoosh.Adapters.AmazonSES, config}} = Mailer.swoosh_config_for(creds)
      assert config[:region] == "eu-central-1"
      assert config[:access_key] == "AKIA_T"
      assert config[:secret] == "S"
    end

    test "smtp credentials build an SMTP adapter config, port as string" do
      creds = %{
        "provider" => "smtp",
        "host" => "smtp-relay.brevo.com",
        "port" => "587",
        "username" => "sub1@smtp-brevo.com",
        "password" => "not-a-real-smtp-secret"
      }

      assert {:ok, {Swoosh.Adapters.SMTP, config}} = Mailer.swoosh_config_for(creds)
      assert config[:relay] == "smtp-relay.brevo.com"
      assert config[:port] == 587
      assert config[:username] == "sub1@smtp-brevo.com"
      assert config[:password] == "not-a-real-smtp-secret"
      # 587 = mandatory STARTTLS, fail-closed (no plaintext downgrade)
      assert config[:tls] == :always
      refute Keyword.has_key?(config, :ssl)

      # TLS options are load-bearing: gen_smtp supplies none, and OTP's :ssl
      # defaults to verify_peer with no CA store, so the handshake dies without
      # them. Verified against a real relay.
      assert config[:tls_options][:verify] == :verify_peer
      assert config[:tls_options][:cacerts] != nil
      assert config[:tls_options][:server_name_indication] == ~c"smtp-relay.brevo.com"
      assert config[:tls_options][:customize_hostname_check] != nil
    end

    test "smtp credentials on port 465 use implicit TLS (ssl: true), not STARTTLS" do
      creds = %{
        "provider" => "smtp",
        "host" => "smtp.example.com",
        "port" => 465,
        "username" => "user",
        "password" => "pw"
      }

      assert {:ok, {Swoosh.Adapters.SMTP, config}} = Mailer.swoosh_config_for(creds)
      assert config[:port] == 465
      # gen_smtp opens an SSL socket only when `ssl: true`; `tls:` is STARTTLS-only
      assert config[:ssl] == true
      refute Keyword.has_key?(config, :tls)

      # For the ssl protocol gen_smtp hands `sockopts` straight to :ssl.connect,
      # so the verification options must ride there — without them the connect
      # fails outright with {:options, :incompatible, [verify: :verify_peer,
      # cacerts: :undefined]}.
      assert config[:sockopts][:verify] == :verify_peer
      assert config[:sockopts][:cacerts] != nil
      assert config[:sockopts][:server_name_indication] == ~c"smtp.example.com"
    end

    test "an smtp relay with no credentials allows opportunistic STARTTLS" do
      # e.g. a local dev relay (MailHog:1025) or an internal plaintext
      # smarthost — nothing on the wire to protect, so mandatory STARTTLS
      # would only break it.
      creds = %{"provider" => "smtp", "host" => "localhost", "port" => 1025}

      assert {:ok, {Swoosh.Adapters.SMTP, config}} = Mailer.swoosh_config_for(creds)
      assert config[:port] == 1025
      assert config[:tls] == :if_available
      # still offered verified TLS if the relay happens to support it
      assert config[:tls_options][:verify] == :verify_peer
    end

    test "smtp credentials with an unparseable port are rejected" do
      creds = %{
        "provider" => "smtp",
        "host" => "smtp.example.com",
        "port" => "not-a-port",
        "username" => "user",
        "password" => "pw"
      }

      assert {:error, {:invalid_smtp_port, "not-a-port"}} = Mailer.swoosh_config_for(creds)
    end

    test "brevo_api credentials build a Brevo adapter config" do
      creds = %{"provider" => "brevo_api", "api_key" => "xkeysib-test"}

      assert {:ok, {Swoosh.Adapters.Brevo, config}} = Mailer.swoosh_config_for(creds)
      assert config[:api_key] == "xkeysib-test"
    end

    test "unknown provider is rejected" do
      assert {:error, {:unsupported_provider, "openrouter"}} =
               Mailer.swoosh_config_for(%{"provider" => "openrouter"})
    end

    test "missing provider key is rejected" do
      assert {:error, :unsupported_provider} = Mailer.swoosh_config_for(%{})
    end

    test "aws_ses credentials missing a required field are rejected, not raised" do
      creds = %{
        "provider" => "aws_ses",
        "access_key" => "AKIA_T",
        "secret_key" => "S",
        "aws_region" => nil
      }

      assert {:error, {:incomplete_credentials, ["aws_region"]}} =
               Mailer.swoosh_config_for(creds)
    end

    test "smtp credentials with a blank host are rejected, not raised" do
      # A stored connection's `status` can say "connected" while `host` was
      # blanked out after the last successful validation. Regression for a
      # bug where this reached Swoosh.Mailer.deliver/2 and raised an
      # ArgumentError with the full config — password included — inlined in
      # the (uncaught) exception message.
      creds = %{
        "provider" => "smtp",
        "host" => "",
        "port" => "587",
        "username" => "sub1@smtp-brevo.com",
        "password" => "not-a-real-smtp-secret"
      }

      assert {:error, {:incomplete_credentials, ["host"]}} = Mailer.swoosh_config_for(creds)
    end

    test "brevo_api credentials with a blank api_key are rejected, not raised" do
      assert {:error, {:incomplete_credentials, ["api_key"]}} =
               Mailer.swoosh_config_for(%{"provider" => "brevo_api", "api_key" => ""})
    end
  end

  describe "deliver_email/2 — recipient blocklist enforcement (E2)" do
    test "a blocklisted recipient is rejected without attempting delivery" do
      email =
        new()
        |> to("blocked@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Hi")

      assert {:error, {:blocked, :blocklist}} = Mailer.deliver_email(email)
      refute_received {:email, _}
    end

    test "a check that raises lets the mail go, and is named without its message" do
      email =
        new()
        |> to("broken@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Hi")

      log = ExUnit.CaptureLog.capture_log(fn -> assert {:ok, _} = Mailer.deliver_email(email) end)

      assert log =~ "blocklist check failed, allowing send: ArgumentError\n"
      assert log =~ "test/phoenix_kit/mailer_test.exs:"
      refute log =~ "no row for"
      refute log =~ "broken@example.com"
    end

    test "a normal recipient still delivers" do
      email =
        new() |> to("ok@example.com") |> Swoosh.Email.from("from@example.com") |> subject("Hi")

      assert {:ok, _} = Mailer.deliver_email(email)
      assert_received {:email, _}
    end

    test "a blocklisted address in cc is rejected (suppression cannot be bypassed)" do
      email =
        new()
        |> to("ok@example.com")
        |> Swoosh.Email.cc("blocked@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Hi")

      assert {:error, {:blocked, :blocklist}} = Mailer.deliver_email(email)
      refute_received {:email, _}
    end

    test "a blocklisted address in bcc is rejected (suppression cannot be bypassed)" do
      email =
        new()
        |> to("ok@example.com")
        |> Swoosh.Email.bcc("blocked@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Hi")

      assert {:error, {:blocked, :blocklist}} = Mailer.deliver_email(email)
      refute_received {:email, _}
    end
  end

  # Without the optional emails package there is no email log, and a send
  # used to leave no trace at all: an operator asking "did that reset email
  # go?" had nothing to read.
  describe "deliver_email/2 — the delivery log line" do
    # The suite runs at :warning; this line is :info.
    setup do
      previous = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: previous) end)
    end

    test "a send is logged with its subject, the adapter, and the recipient masked" do
      email =
        new()
        |> to({"Max Example", "max.example@example.com"})
        |> Swoosh.Email.from("from@example.com")
        |> subject("Reset your password")
        |> text_body("https://example.com/reset/SECRET-TOKEN")

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          assert {:ok, _} = Mailer.deliver_email(email)
        end)

      assert log =~ "[PhoenixKit.Mailer] sent"
      assert log =~ "Reset your password"
      assert log =~ "Swoosh.Adapters.Test"
      assert log =~ "m***@example.com"
      # never the address itself, the name, or the body with its token
      refute log =~ "max.example@example.com"
      refute log =~ "SECRET-TOKEN"
    end

    test "a blocked recipient is not logged as sent" do
      email =
        new()
        |> to("blocked@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Hi")

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          assert {:error, {:blocked, :blocklist}} = Mailer.deliver_email(email)
        end)

      refute log =~ "[PhoenixKit.Mailer] sent"
    end

    test "mask_address/1 keeps the first letter and the domain, and echoes nothing else" do
      assert Mailer.mask_address("max@don.ee") == "m***@don.ee"
      assert Mailer.mask_address("a@b.c") == "a***@b.c"
      assert Mailer.mask_address("not an address") == "(unparseable address)"
      assert Mailer.mask_address("@nolocal.example") == "(unparseable address)"
      assert Mailer.mask_address(nil) == "(unparseable address)"
    end

    test "failed adapter responses mask nested addresses before the log is truncated" do
      original_api_client = Application.get_env(:swoosh, :api_client)
      Application.put_env(:swoosh, :api_client, FakeBrevoApiClient)
      on_exit(fn -> Application.put_env(:swoosh, :api_client, original_api_client) end)

      {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "failure-log")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"})

      long_local = String.duplicate("private-recipient", 40)
      address = long_local <> "@example.com"
      error = %{"message" => "invalid recipient #{address}", "cc" => ["other.person@example.org"]}
      Process.put(:fake_brevo_response, {:ok, 400, [], JSON.encode!(error)})

      email =
        new()
        |> to(address)
        |> Swoosh.Email.from("from@example.com")
        |> subject("Delivery failure")

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, {400, ^error}} = Mailer.deliver_via_integration(email, uuid)
        end)

      assert log =~ "[PhoenixKit.Mailer] FAILED"
      assert log =~ "invalid recipient p***@example.com"
      assert log =~ "o***@example.org"
      refute log =~ "private-recipient"
      refute log =~ "other.person"

      # SMTP errors commonly carry an Erlang charlist instead of a binary.
      Process.put(
        :fake_brevo_response,
        {:error, {:permanent_failure, ~c"550 other.person@example.org rejected"}}
      )

      smtp_log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, {:permanent_failure, _}} = Mailer.deliver_via_integration(email, uuid)
        end)

      assert smtp_log =~ "550 o***@example.org rejected"
      refute smtp_log =~ "other.person"

      # Finch, Mint and Req adapters return an exception struct, which is not
      # enumerable; redacting it must neither crash nor lose its name.
      Process.put(
        :fake_brevo_response,
        {:error, %ArgumentError{message: "refused other.person@example.org"}}
      )

      struct_log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, %ArgumentError{message: "refused other.person@example.org"}} =
                   Mailer.deliver_via_integration(email, uuid)
        end)

      assert struct_log =~ "ArgumentError"
      # Its message is not shown at all: an exception can quote the whole email.
      refute struct_log =~ "refused"
      refute struct_log =~ "other.person"

      # A tuple of small integers is not a charlist, and an improper list is
      # valid iodata; neither may replace the delivery error with an exception.
      Process.put(:fake_brevo_response, {:error, {80, 70, ["550 " | "other.person@example.org"]}})

      odd_log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, {80, 70, ["550 " | "other.person@example.org"]}} =
                   Mailer.deliver_via_integration(email, uuid)
        end)

      assert odd_log =~ "FAILED"
      assert odd_log =~ "o***@example.org"
      refute odd_log =~ "other.person"

      # An adapter may return bytes which are not UTF-8; logging must not
      # replace the delivery error with a regex exception.
      Process.put(:fake_brevo_response, {:error, {502, <<255>>}})

      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, {502, <<255>>}} = Mailer.deliver_via_integration(email, uuid)
      end)
    end
  end

  describe "deliver_via_integration/3" do
    test "returns an error when the integration uuid doesn't resolve" do
      email =
        new() |> to("to@example.com") |> Swoosh.Email.from("from@example.com") |> subject("Hi")

      assert {:error, :deleted} =
               Mailer.deliver_via_integration(email, Ecto.UUID.generate())
    end

    test "a blocklisted recipient is rejected before the integration is even resolved (E2)" do
      email =
        new()
        |> to("blocked@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Hi")

      # A bogus uuid would normally surface as {:error, :deleted} (see test
      # above) -- getting {:blocked, ...} instead proves the recipient check
      # runs first, ahead of Integrations.get_credentials/1.
      assert {:error, {:blocked, :blocklist}} =
               Mailer.deliver_via_integration(email, Ecto.UUID.generate())
    end

    test "returns an unsupported-provider error without attempting delivery" do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("openrouter", "test")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "sk-test"})

      email =
        new() |> to("to@example.com") |> Swoosh.Email.from("from@example.com") |> subject("Hi")

      assert {:error, {:unsupported_provider, "openrouter"}} =
               Mailer.deliver_via_integration(email, uuid)
    end

    test "delivers via brevo_api, capturing the request and firing tracking hooks" do
      original_api_client = Application.get_env(:swoosh, :api_client)
      original_provider = Application.get_env(:phoenix_kit, :email_provider)

      Application.put_env(:swoosh, :api_client, FakeBrevoApiClient)
      Application.put_env(:phoenix_kit, :email_provider, TrackingProvider)

      on_exit(fn ->
        if original_api_client,
          do: Application.put_env(:swoosh, :api_client, original_api_client),
          else: Application.delete_env(:swoosh, :api_client)

        if original_provider,
          do: Application.put_env(:phoenix_kit, :email_provider, original_provider),
          else: Application.delete_env(:phoenix_kit, :email_provider)
      end)

      {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "test")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"})

      email =
        new()
        |> to("to@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Hello via Brevo")
        |> text_body("Hi there")

      assert {:ok, %{id: "test-message-id"}} = Mailer.deliver_via_integration(email, uuid)

      assert_received {:fake_brevo_post, url, headers, _body}
      assert IO.iodata_to_binary(url) == "https://api.brevo.com/v3/smtp/email"
      assert Enum.any?(headers, fn {k, v} -> k == "Api-Key" and v == "xkeysib-test" end)

      assert_received {:intercept_before_send_called, intercept_opts}
      # provider is injected so the tracking interceptor attributes the send to
      # the integration's provider, not the host app's static mailer adapter.
      assert intercept_opts[:provider] == "brevo_api"
      assert_received {:handle_after_send_called, {:ok, %{id: "test-message-id"}}}
    end
  end

  describe "deliver_email/2 — default send integration routing" do
    test "no \"default_email_integration_uuid\" setting delivers via the built-in path unchanged" do
      email =
        new() |> to("ok@example.com") |> Swoosh.Email.from("from@example.com") |> subject("Hi")

      assert {:ok, _} = Mailer.deliver_email(email)
      assert_received {:email, _}
    end

    test "a blank \"default_email_integration_uuid\" setting is treated as absent" do
      {:ok, _} = Settings.update_setting("default_email_integration_uuid", "")

      email =
        new() |> to("ok@example.com") |> Swoosh.Email.from("from@example.com") |> subject("Hi")

      assert {:ok, _} = Mailer.deliver_email(email)
      assert_received {:email, _}
    end

    test "a setting pointing at a deleted/unknown integration falls back to the built-in path" do
      {:ok, _} =
        Settings.update_setting("default_email_integration_uuid", Ecto.UUID.generate())

      email =
        new() |> to("ok@example.com") |> Swoosh.Email.from("from@example.com") |> subject("Hi")

      assert {:ok, _} = Mailer.deliver_email(email)
      assert_received {:email, _}
    end

    test "a setting resolving to a configured connection routes through that integration, bypassing the built-in mailer" do
      original_api_client = Application.get_env(:swoosh, :api_client)
      original_provider = Application.get_env(:phoenix_kit, :email_provider)

      Application.put_env(:swoosh, :api_client, FakeBrevoApiClient)
      Application.put_env(:phoenix_kit, :email_provider, TrackingProvider)

      on_exit(fn ->
        if original_api_client,
          do: Application.put_env(:swoosh, :api_client, original_api_client),
          else: Application.delete_env(:swoosh, :api_client)

        if original_provider,
          do: Application.put_env(:phoenix_kit, :email_provider, original_provider),
          else: Application.delete_env(:phoenix_kit, :email_provider)
      end)

      {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "default sender")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"})
      {:ok, _} = Settings.update_setting("default_email_integration_uuid", uuid)

      email =
        new()
        |> to("to@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Routed via default integration")

      assert {:ok, %{id: "test-message-id"}} = Mailer.deliver_email(email)

      # Delivered via the Brevo integration's own HTTP path, not the
      # built-in Swoosh.Adapters.Test mailer configured for `PhoenixKit.Mailer`.
      assert_received {:fake_brevo_post, _url, _headers, _body}
      refute_received {:email, _}

      assert_received {:intercept_before_send_called, intercept_opts}
      assert intercept_opts[:provider] == "brevo_api"
    end

    test "recipient blocklist is still enforced when routed through a default integration" do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "default sender")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"})
      {:ok, _} = Settings.update_setting("default_email_integration_uuid", uuid)

      email =
        new()
        |> to("blocked@example.com")
        |> Swoosh.Email.from("from@example.com")
        |> subject("Hi")

      assert {:error, {:blocked, :blocklist}} = Mailer.deliver_email(email)
      refute_received {:email, _}
    end
  end

  describe "deliver_email/2 — provider queue seam" do
    setup do
      previous = Application.get_env(:phoenix_kit, :email_provider)
      Application.put_env(:phoenix_kit, :email_provider, PhoenixKit.MailerTest.QueuingProvider)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:phoenix_kit, :email_provider, previous),
          else: Application.delete_env(:phoenix_kit, :email_provider)
      end)

      :ok
    end

    defp queue_test_email do
      new()
      |> to("queued@example.com")
      |> Swoosh.Email.from("from@example.com")
      |> subject("Hi")
    end

    test "a provider that queues short-circuits the send and reports the queue ref" do
      assert {:ok, %{id: "queue-ref-1", queued: true}} = Mailer.deliver_email(queue_test_email())

      assert_received {:intercept_before_send_called, _opts}
      assert_received {:maybe_enqueue_called, _opts}
      # Neither the adapter nor the after-send hook runs for a queued message.
      refute_received {:email, _}
      refute_received {:handle_after_send_called, _}
    end

    test "a send through a chosen connection is never offered to the queue" do
      # The queue's worker re-sends through deliver_email/2, i.e. the default
      # connection: a queued message would lose the connection chosen here.
      original_api_client = Application.get_env(:swoosh, :api_client)
      Application.put_env(:swoosh, :api_client, FakeBrevoApiClient)

      on_exit(fn ->
        if original_api_client,
          do: Application.put_env(:swoosh, :api_client, original_api_client),
          else: Application.delete_env(:swoosh, :api_client)
      end)

      {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "queue-seam")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"})

      assert {:ok, %{id: "test-message-id"}} =
               Mailer.deliver_via_integration(queue_test_email(), uuid)

      refute_received {:maybe_enqueue_called, _opts}
      assert_received {:fake_brevo_post, _url, _headers, _body}
      # The interceptor is told which connection sends, so the log names it.
      assert_received {:intercept_before_send_called, opts}
      assert opts[:integration_uuid] == uuid
    end

    test "a provider whose queue keeps the connection gets the send, with the connection" do
      Application.put_env(
        :phoenix_kit,
        :email_provider,
        PhoenixKit.MailerTest.ConnectionKeepingQueuingProvider
      )

      {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "queue-keeps")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"})

      assert {:ok, %{id: "queue-ref-1", queued: true}} =
               Mailer.deliver_via_integration(queue_test_email(), uuid)

      assert_received {:maybe_enqueue_called, opts}
      assert opts[:integration_uuid] == uuid
    end

    test "a caller's skip_queue or queue: false still sends inline through a keeping queue" do
      Application.put_env(
        :phoenix_kit,
        :email_provider,
        PhoenixKit.MailerTest.ConnectionKeepingQueuingProvider
      )

      original_api_client = Application.get_env(:swoosh, :api_client)
      Application.put_env(:swoosh, :api_client, FakeBrevoApiClient)

      on_exit(fn ->
        if original_api_client,
          do: Application.put_env(:swoosh, :api_client, original_api_client),
          else: Application.delete_env(:swoosh, :api_client)
      end)

      {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "queue-inline")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"})

      for opts <- [[skip_queue: true], [queue: false]] do
        assert {:ok, %{id: "test-message-id"}} =
                 Mailer.deliver_via_integration(queue_test_email(), uuid, opts)

        refute_received {:maybe_enqueue_called, _opts}
        assert_received {:fake_brevo_post, _url, _headers, _body}
      end
    end

    test "deliver_email/2 drops a caller-supplied integration_uuid before the queue sees it" do
      assert {:ok, %{queued: true}} =
               Mailer.deliver_email(queue_test_email(), integration_uuid: Ecto.UUID.generate())

      assert_received {:maybe_enqueue_called, opts}
      refute Keyword.has_key?(opts, :integration_uuid)
    end

    test "skip_queue sends on this process instead of offering the message" do
      assert {:ok, _metadata} = Mailer.deliver_email(queue_test_email(), skip_queue: true)

      assert_received {:intercept_before_send_called, _opts}
      refute_received {:maybe_enqueue_called, _opts}
      assert_received {:handle_after_send_called, {:ok, _}}
    end

    test "already_intercepted skips interception, so a worker's re-send is not tracked twice" do
      assert {:ok, _metadata} =
               Mailer.deliver_email(queue_test_email(),
                 skip_queue: true,
                 already_intercepted: true
               )

      refute_received {:intercept_before_send_called, _opts}
      refute_received {:maybe_enqueue_called, _opts}
      # The after-send hook still runs — that is what closes out the log row the
      # message already carries.
      assert_received {:handle_after_send_called, {:ok, _}}
    end

    test "already_intercepted alone still skips the queue, so a worker cannot loop" do
      # `already_intercepted: true` can only be a worker re-sending what it
      # dequeued. If it did not imply `skip_queue`, a worker that set one opt and
      # forgot the other would hand its own job straight back to the queue.
      assert {:ok, _metadata} =
               Mailer.deliver_email(queue_test_email(), already_intercepted: true)

      refute_received {:intercept_before_send_called, _opts}
      refute_received {:maybe_enqueue_called, _opts}
      assert_received {:handle_after_send_called, {:ok, _}}
    end
  end

  describe "the personal SMTP policy" do
    setup do
      Application.put_env(:phoenix_kit, :personal_smtp_policy, :restricted)
      on_exit(fn -> Application.delete_env(:phoenix_kit, :personal_smtp_policy) end)
    end

    defp smtp_creds(host, port, owner_uuid) do
      base = %{
        "provider" => "smtp",
        "host" => host,
        "port" => port,
        "username" => "user",
        "password" => "pw"
      }

      if owner_uuid,
        do: Map.merge(base, %{"owner_type" => "user", "owner_uuid" => owner_uuid}),
        else: base
    end

    # Accepts one connection, reports it, and hangs up at once — so a send that
    # does get through fails fast instead of waiting on gen_smtp's read timeout.
    defp hang_up_relay do
      test = self()

      {:ok, listener} =
        :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

      {:ok, port} = :inet.port(listener)

      server =
        spawn(fn ->
          case :gen_tcp.accept(listener) do
            {:ok, socket} ->
              send(test, :relay_accepted)
              :gen_tcp.close(socket)
              # A retry must find nothing listening, not a backlog that never
              # answers.
              :gen_tcp.close(listener)

            _ ->
              :ok
          end
        end)

      on_exit(fn ->
        Process.exit(server, :kill)
        :gen_tcp.close(listener)
      end)

      port
    end

    defp personal_smtp(host, port) do
      owner = {:user, Ecto.UUID.generate()}

      {:ok, %{uuid: uuid}} =
        Integrations.add_connection("smtp", "personal relay", nil, owner: owner)

      {:ok, _} =
        Integrations.save_setup(
          uuid,
          %{"host" => host, "port" => to_string(port), "username" => "u", "password" => "p"},
          nil,
          owner: owner
        )

      uuid
    end

    defp system_smtp(host, port) do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("smtp", "system relay")

      {:ok, _} =
        Integrations.save_setup(uuid, %{
          "host" => host,
          "port" => to_string(port),
          "username" => "u",
          "password" => "p"
        })

      uuid
    end

    defp policy_email do
      new()
      |> to("to@example.com")
      |> Swoosh.Email.from("from@example.com")
      |> subject("Hi")
      |> text_body("Hello")
    end

    test "swoosh_config_for/1 refuses a personal connection to an internal address" do
      owner = Ecto.UUID.generate()

      assert {:error, {:smtp_endpoint_refused, :blocked_host}} =
               Mailer.swoosh_config_for(smtp_creds("127.0.0.1", 587, owner))

      assert {:error, {:smtp_endpoint_refused, :blocked_port}} =
               Mailer.swoosh_config_for(smtp_creds("8.8.8.8", 5432, owner))

      assert {:error, {:smtp_endpoint_refused, :blocked_host}} =
               Mailer.swoosh_config_for(smtp_creds("pgbouncer", 587, owner))
    end

    test "swoosh_config_for/1 leaves a personal connection to a public address as it was" do
      assert {:ok, {Swoosh.Adapters.SMTP, config}} =
               Mailer.swoosh_config_for(smtp_creds("8.8.8.8", 587, Ecto.UUID.generate()))

      assert config[:relay] == "8.8.8.8"
      assert config[:port] == 587
    end

    test "swoosh_config_for/1 does not touch a system connection" do
      creds = smtp_creds("127.0.0.1", 5432, nil)
      assert {:ok, {Swoosh.Adapters.SMTP, config}} = Mailer.swoosh_config_for(creds)
      assert config[:relay] == "127.0.0.1"
      assert config[:port] == 5432
    end

    test "swoosh_config_for/1 with the policy off is what it always was" do
      Application.delete_env(:phoenix_kit, :personal_smtp_policy)
      creds = smtp_creds("127.0.0.1", 5432, Ecto.UUID.generate())

      assert Mailer.swoosh_config_for(creds) ==
               Mailer.swoosh_config_for(Map.drop(creds, ["owner_type", "owner_uuid"]))

      assert {:ok, {Swoosh.Adapters.SMTP, config}} = Mailer.swoosh_config_for(creds)
      assert config[:relay] == "127.0.0.1"
    end

    test "deliver_via_integration/3 refuses a personal internal relay without connecting" do
      port = hang_up_relay()
      uuid = personal_smtp("127.0.0.1", port)

      # A non-mail port is refused first.
      assert {:error, {:smtp_endpoint_refused, :blocked_port}} =
               Mailer.deliver_via_integration(policy_email(), uuid)

      refute_receive :relay_accepted, 200
    end

    test "deliver_via_integration/3 refuses a personal relay at a loopback address" do
      uuid = personal_smtp("127.0.0.1", 587)

      assert {:error, {:smtp_endpoint_refused, :blocked_host}} =
               Mailer.deliver_via_integration(policy_email(), uuid)
    end

    test "deliver_via_integration/3 still connects a system relay on any address" do
      port = hang_up_relay()
      uuid = system_smtp("127.0.0.1", port)

      result = Mailer.deliver_via_integration(policy_email(), uuid)

      refute match?({:error, {:smtp_endpoint_refused, _}}, result)
      assert_receive :relay_accepted, 5_000
    end
  end
end
