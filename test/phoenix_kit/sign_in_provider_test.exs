defmodule PhoenixKit.SignInProviderTest do
  @moduledoc """
  Module sign-in providers (`PhoenixKit.SignInProvider`): what a declaration may hold, whose
  handler answers for each provider, and that a handler's fault or odd answer is a failed
  sign-in and nothing worse.
  """
  # async: false - the module registry and the "logged once" marks are global.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Phoenix.ConnTest, only: [build_conn: 0]

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.SignInMethod
  alias PhoenixKit.SignInProvider
  alias PhoenixKit.SignInProvider.Context
  alias PhoenixKit.Users.OAuth.Identity

  defmodule Handler do
    @behaviour PhoenixKit.SignInProvider.Handler

    # Each test says what the next call does.
    @impl true
    def request(conn, _context), do: Process.get(:answer).(conn)
    @impl true
    def callback(conn, _context), do: Process.get(:answer).(conn)
  end

  defmodule NoCallback do
    def request(conn, _context), do: conn
  end

  def component(_assigns), do: nil

  def declaration(overrides \\ %{}) do
    Map.merge(
      %{
        id: :github,
        name: "GitHub",
        icon: &__MODULE__.component/1,
        handler: Handler,
        credentials: [credential(:client_id), credential(:client_secret)],
        setup: &__MODULE__.component/1
      },
      overrides
    )
  end

  def credential(name),
    do: %{name: name, label: fn -> "#{name}" end, hint: fn -> "where to find it" end}

  defmodule Bravo do
    def sign_in_providers, do: [PhoenixKit.SignInProviderTest.declaration(%{name: "Bravo"})]
  end

  defmodule Alpha do
    def sign_in_providers, do: [PhoenixKit.SignInProviderTest.declaration(%{name: "Alpha"})]
  end

  defmodule Invalid do
    def sign_in_providers,
      do: [PhoenixKit.SignInProviderTest.declaration(%{handler: NoSuchHandler})]
  end

  defmodule Twice do
    def sign_in_providers do
      [
        PhoenixKit.SignInProviderTest.declaration(%{name: "First"}),
        PhoenixKit.SignInProviderTest.declaration(%{name: "Second"})
      ]
    end
  end

  defmodule Raises do
    def sign_in_providers, do: raise("the-secret-in-the-message")
  end

  defmodule Exits do
    def sign_in_providers, do: exit(:the_secret_in_the_reason)
  end

  defmodule Throws do
    def sign_in_providers, do: throw(:the_secret_thrown)
  end

  defmodule BothWays do
    def enabled?, do: true
    def sign_in_providers, do: [PhoenixKit.SignInProviderTest.declaration()]

    def sign_in_methods,
      do: [%{id: "both-ways", label: "Both ways", path: "/users/both/start"}]
  end

  # Written for a PhoenixKit that knows more providers than this one: its method is the fallback.
  defmodule ForLater do
    def enabled?, do: true
    def sign_in_providers, do: [PhoenixKit.SignInProviderTest.declaration(%{id: :apple})]

    def sign_in_methods,
      do: [%{id: "for-later", label: "For later", path: "/users/later/start"}]
  end

  defmodule DeclaresNone do
    def enabled?, do: true
    def sign_in_providers, do: []

    def sign_in_methods,
      do: [%{id: "declares-none", label: "None", path: "/users/none/start"}]
  end

  # Written for a PhoenixKit that reads more of a declaration than this one.
  defmodule Richer do
    def sign_in_providers do
      credentials = [
        Map.put(PhoenixKit.SignInProviderTest.credential(:client_id), :placeholder, "x"),
        PhoenixKit.SignInProviderTest.credential(:client_secret)
      ]

      [PhoenixKit.SignInProviderTest.declaration(%{credentials: credentials, shade: "dark"})]
    end
  end

  # A clause that does not match holds its arguments in the stacktrace.
  defmodule Strict do
    def only(:nothing, _), do: :ok
  end

  # Registered though switched off: the Authorization page must be able to switch it on.
  defmodule SwitchedOff do
    def enabled?, do: raise("never asked")

    def sign_in_providers,
      do: [PhoenixKit.SignInProviderTest.declaration(%{name: "Switched off"})]
  end

  setup do
    for {{SignInProvider, :logged, _} = key, _} <- :persistent_term.get(),
        do: :persistent_term.erase(key)

    :ok
  end

  defp register(modules) do
    for module <- modules, do: :ok = ModuleRegistry.register(module)
    on_exit(fn -> Enum.each(modules, &ModuleRegistry.unregister/1) end)
  end

  defp names, do: Enum.map(SignInProvider.list(), & &1.name)

  describe "a declaration" do
    test "is taken as a map or a keyword list, with the credentials in the table's order" do
      reversed = [credential(:client_secret), credential(:client_id)]

      for entry <- [
            declaration(%{credentials: reversed}),
            Map.to_list(declaration(%{credentials: reversed}))
          ] do
        assert {:ok, %SignInProvider{id: :github, module: nil} = provider} =
                 SignInProvider.new(entry)

        assert Enum.map(provider.credentials, & &1.name) == [:client_id, :client_secret]
      end
    end

    test "for Facebook names its own fields" do
      credentials = [credential(:app_id), credential(:app_secret)]

      assert {:ok, _} =
               SignInProvider.new(declaration(%{id: :facebook, credentials: credentials}))

      assert {:error, _} = SignInProvider.new(declaration(%{id: :facebook}))
    end

    @refused [
      id: :apple,
      id: "github",
      id: nil,
      name: "  ",
      name: nil,
      name: :github,
      icon: nil,
      icon: "hero-key",
      setup: nil,
      setup: &__MODULE__.declaration/0,
      handler: NoSuchHandler,
      handler: NoCallback,
      handler: nil,
      handler: "Handler",
      credentials: nil,
      credentials: [],
      credentials: :one_of_two,
      credentials: :one_twice,
      credentials: :another_name,
      credentials: :a_third,
      credentials: :label_text,
      credentials: :no_hint
    ]

    for {{field, value}, index} <- Enum.with_index(@refused) do
      test "is refused: #{index}, #{field} #{inspect(value, limit: 2)}" do
        value = broken(unquote(Macro.escape(value)))

        assert {:error, reason} = SignInProvider.new(declaration(%{unquote(field) => value}))
        assert reason =~ "#{unquote(field)}"
      end
    end

    test "is refused when it is no map" do
      for entry <- ["github", :github, [1, 2], %Identity{}] do
        assert {:error, _} = SignInProvider.new(entry)
      end
    end

    defp broken(:one_of_two), do: [credential(:client_id)]
    defp broken(:one_twice), do: [credential(:client_id), credential(:client_id)]
    defp broken(:another_name), do: [credential(:client_id), credential(:app_secret)]

    defp broken(:a_third),
      do: [credential(:client_id), credential(:client_secret), credential(:app_id)]

    defp broken(:label_text),
      do: [%{credential(:client_id) | label: "Client ID"}, credential(:client_secret)]

    defp broken(:no_hint),
      do: [Map.delete(credential(:client_id), :hint), credential(:client_secret)]

    defp broken(value), do: value

    test "keeps nothing of a key PhoenixKit does not know" do
      credentials = [Map.put(credential(:client_id), :secret, false), credential(:client_secret)]
      entry = declaration(%{credentials: credentials, module: __MODULE__, shade: "dark"})

      assert {:ok, %SignInProvider{module: nil} = provider} = SignInProvider.new(entry)
      refute Map.has_key?(provider, :shade)
      assert Enum.all?(provider.credentials, &(Enum.sort(Map.keys(&1)) == [:hint, :label, :name]))
    end

    test "with unknown keys is served, and they are named once" do
      log =
        capture_log(fn ->
          for _ <- 1..2, do: assert([%{module: Richer}] = SignInProvider.from_module(Richer))
        end)

      assert [_, said] = String.split(log, "keys this PhoenixKit does not know")
      assert said =~ "shade"
      assert said =~ "placeholder"
    end
  end

  test "the callback is optional, as its siblings are" do
    assert {:sign_in_providers, 0} in PhoenixKit.Module.behaviour_info(:optional_callbacks)
    assert {:sign_in_providers, 0} in PhoenixKit.Module.behaviour_info(:callbacks)
  end

  describe "who answers" do
    test "PhoenixKit's three, in the order of the table" do
      assert [
               %{id: :google, handler: PhoenixKit.SignInProvider.Google, module: nil},
               %{id: :github, handler: PhoenixKit.SignInProvider.Github},
               %{id: :facebook, handler: PhoenixKit.SignInProvider.Facebook}
             ] = SignInProvider.list()

      assert Keyword.keys(SignInProvider.table()) == [:google, :github, :facebook]
    end

    test "PhoenixKit names the same fields as the table" do
      core = SignInProvider.core()

      for {id, fields} <- SignInProvider.table() do
        assert Enum.map(core[id].credentials, & &1.name) == Keyword.keys(fields)
      end
    end

    test "a module instead of PhoenixKit, enabled or not, and it is said once" do
      register([SwitchedOff])

      previous = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: previous) end)

      log =
        capture_log(fn ->
          assert names() == ["Google", "Switched off", "Facebook"]
          assert names() == ["Google", "Switched off", "Facebook"]
        end)

      assert [_, _] = String.split(log, "instead of PhoenixKit's handler")
      assert {:ok, %{module: SwitchedOff, handler: Handler}} = SignInProvider.fetch("github")
    end

    test "of two modules the alphabetically first, whichever registered first" do
      register([Bravo, Alpha])

      log = capture_log(fn -> assert names() == ["Google", "Alpha", "Facebook"] end)

      assert log =~ "#{inspect(Bravo)} also declares the github sign-in provider"
    end

    test "PhoenixKit, where the module's declaration is not valid" do
      register([Invalid])

      log =
        capture_log(fn ->
          assert names() == ["Google", "GitHub", "Facebook"]
          assert names() == ["Google", "GitHub", "Facebook"]
        end)

      assert [_, _] = String.split(log, "entry 0 ignored, the handler must be")
    end

    test "the first of two declarations of one module" do
      register([Twice])

      log = capture_log(fn -> assert "First" in names() end)

      refute "Second" in names()
      assert log =~ "declares one sign-in provider twice"
    end

    test "nobody for a row without PhoenixKit's handler and without a module's" do
      core = Map.delete(SignInProvider.core(), :github)

      assert [{:google, _, []}, {:github, nil, []}, {:facebook, _, []}] =
               SignInProvider.choose([], core)
    end

    test "a module that raises, throws or exits declares nothing, and only the kind is logged" do
      register([Raises, Exits, Throws])

      log = capture_log(fn -> assert names() == ["Google", "GitHub", "Facebook"] end)

      assert log =~ "#{inspect(Raises)}.sign_in_providers/0 raised RuntimeError"
      assert log =~ "#{inspect(Exits)}.sign_in_providers/0 failed (exit)"
      assert log =~ "#{inspect(Throws)}.sign_in_providers/0 failed (throw)"
      refute log =~ "secret"
    end

    test "an address is matched as text and makes no atom" do
      assert {:ok, %{id: :facebook}} = SignInProvider.fetch("facebook")

      unknown = "provider#{System.unique_integer([:positive])}"

      for name <- [unknown, "apple", "GitHub", "github ", "", nil, :github, ["github"]] do
        assert SignInProvider.fetch(name) == :error
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom(unknown) end
    end

    test "a module with providers loses its sign-in methods, said once" do
      register([BothWays])

      log =
        capture_log(fn ->
          for _ <- 1..2 do
            refute Enum.any?(ModuleRegistry.all_sign_in_methods(), &(&1.id == "both-ways"))
          end
        end)

      assert [_, _] = String.split(log, "its sign_in_methods/0 is not read")
      # Only the registry leaves them out: the entry itself is a valid method.
      assert [%SignInMethod{}] = SignInMethod.from_module(BothWays)
    end

    test "a module with no valid declaration keeps its sign-in methods" do
      register([ForLater, DeclaresNone])

      capture_log(fn ->
        ids = Enum.map(ModuleRegistry.all_sign_in_methods(), & &1.id)

        assert "for-later" in ids
        assert "declares-none" in ids
      end)
    end
  end

  describe "a handler is called" do
    setup do
      {:ok, provider} = SignInProvider.new(declaration())

      context = %Context{
        provider: "github",
        request_path: "/users/auth/github",
        callback_path: "/users/auth/github/callback",
        callback_url: "https://example.com/users/auth/github/callback",
        credentials: %{client_id: "the-id", client_secret: "the-client-secret"}
      }

      %{provider: provider, context: context, conn: build_conn()}
    end

    defp answer(fun), do: Process.put(:answer, fun)

    test "the context hides the keys", %{context: context} do
      refute inspect(context) =~ "the-client-secret"
      assert inspect(context) =~ "github"
    end

    test "a redirect is the first phase", %{provider: p, conn: conn, context: context} do
      answer(&Phoenix.Controller.redirect(&1, external: "https://example.com/authorize"))

      assert {:ok, %{status: 302}} = SignInProvider.request(p, conn, context)
    end

    for {label, fun, status} <- [
          {"a conn without a redirect", quote(do: & &1), nil},
          {"a redirect status that names no address", quote(do: &Plug.Conn.put_status(&1, 302)),
           nil},
          {"a page of its own", quote(do: &Plug.Conn.send_resp(&1, 200, "x")), 200},
          {"something else", quote(do: fn _ -> :ok end), nil},
          {"a raise", quote(do: fn _ -> raise "the-secret" end), nil},
          {"a throw", quote(do: fn _ -> throw(:the_secret) end), nil},
          {"an exit", quote(do: fn _ -> exit(:the_secret) end), nil}
        ] do
      test "the first phase fails on #{label}", %{provider: p, conn: conn, context: context} do
        answer(unquote(fun))

        log =
          capture_log(fn ->
            assert {:error, answered, {:failed, "unknown"}} =
                     SignInProvider.request(p, conn, context)

            # A response the handler sent cannot be taken back; otherwise the caller's conn.
            assert answered.status == unquote(status)
          end)

        assert log =~ "#{inspect(Handler)}.request/2"
        refute log =~ "the-secret"
        refute log =~ "the_secret"
        if unquote(label) == "a raise", do: assert(log =~ "raised RuntimeError")

        if unquote(label) in ["a raise", "a throw", "an exit"],
          do: assert(log =~ "sign_in_provider_test.exs:")
      end
    end

    test "an identity on a conn that is neither sent nor halted", context do
      %{provider: p, conn: conn, context: sign_in} = context
      identity = %Identity{provider_uid: "1"}
      answer(&{:ok, Plug.Conn.assign(&1, :handled, true), identity})

      assert {:ok, %{assigns: %{handled: true}}, ^identity} =
               SignInProvider.callback(p, conn, sign_in)
    end

    for {label, fun} <- [
          {"a halted conn", quote(do: &{:ok, Plug.Conn.halt(&1), %Identity{provider_uid: "1"}})},
          {"a sent conn",
           quote(do: &{:ok, Plug.Conn.send_resp(&1, 200, "x"), %Identity{provider_uid: "1"}})},
          {"no Identity", quote(do: &{:ok, &1, %{provider_uid: "1"}})},
          {"a cancel on a sent conn",
           quote(do: &{:error, Plug.Conn.send_resp(&1, 200, "x"), :cancelled})},
          {"a failure on a sent conn",
           quote(do: &{:error, Plug.Conn.send_resp(&1, 200, "x"), {:failed, "code"}})},
          {"a cancel on a halted conn", quote(do: &{:error, Plug.Conn.halt(&1), :cancelled})},
          {"no conn", quote(do: fn _ -> {:ok, nil, %Identity{provider_uid: "1"}} end)},
          {"an unknown reason", quote(do: &{:error, &1, :nope})},
          {"no tuple", quote(do: & &1)},
          {"a raise", quote(do: fn _ -> raise "the-secret" end)},
          {"a throw", quote(do: fn _ -> throw(:the_secret) end)},
          {"an exit", quote(do: fn _ -> exit(:the_secret) end)}
        ] do
      test "the second phase fails on #{label}", %{provider: p, conn: conn, context: context} do
        answer(unquote(fun))

        log =
          capture_log(fn ->
            assert {:error, %Plug.Conn{}, {:failed, "unknown"}} =
                     SignInProvider.callback(p, conn, context)
          end)

        assert log =~ "#{inspect(Handler)}.callback/2"
        refute log =~ "the-secret"
        refute log =~ "the_secret"
        if unquote(label) == "a raise", do: assert(log =~ "raised RuntimeError")

        if unquote(label) in ["a raise", "a throw", "an exit"],
          do: assert(log =~ "sign_in_provider_test.exs:")
      end
    end

    test "a fault is placed by function and line, never by its arguments", context do
      %{provider: p, conn: conn, context: sign_in} = context
      answer(&Strict.only("the-secret-argument", &1))

      log =
        capture_log(fn ->
          assert {:error, _, {:failed, "unknown"}} = SignInProvider.callback(p, conn, sign_in)
        end)

      assert log =~ "raised FunctionClauseError"
      assert log =~ "#{inspect(Strict)}.only/2"
      assert log =~ ~r/sign_in_provider_test\.exs:\d+/
      refute log =~ "the-secret"
    end

    test "a sent conn is handed back as it is", %{provider: p, conn: conn, context: context} do
      answer(&{:ok, Plug.Conn.send_resp(&1, 200, "x"), %Identity{provider_uid: "1"}})

      capture_log(fn ->
        assert {:error, %{state: :sent}, _} = SignInProvider.callback(p, conn, context)
      end)
    end

    test "a cancelled sign-in", %{provider: p, conn: conn, context: context} do
      answer(&{:error, &1, :cancelled})

      assert {:error, _, :cancelled} = SignInProvider.callback(p, conn, context)
    end

    test "a code is passed on only if it is fit for a log", context do
      %{provider: p, conn: conn, context: sign_in} = context

      for {code, kept} <- [
            {"bad_verification_code", "bad_verification_code"},
            {"A.b-c_1", "A.b-c_1"},
            {String.duplicate("c", 64), String.duplicate("c", 64)},
            {String.duplicate("c", 65), "unknown"},
            {"", "unknown"},
            {"two words", "unknown"},
            {"line\nbreak", "unknown"},
            {"trailing\n", "unknown"},
            {%{"access_token" => "t"}, "unknown"},
            {nil, "unknown"}
          ] do
        answer(&{:error, &1, {:failed, code}})

        assert {:error, _, {:failed, ^kept}} = SignInProvider.callback(p, conn, sign_in)
      end
    end
  end
end
