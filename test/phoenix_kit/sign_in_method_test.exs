defmodule PhoenixKit.SignInMethodTest do
  @moduledoc """
  Module sign-in methods (`PhoenixKit.SignInMethod`): what an entry may hold,
  which methods of which modules a page is offered, their order, and that one
  module's failing callback or malformed entry never breaks the list.
  """
  # async: false - `register/1` changes global state.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.SignInMethod

  defmodule UsingModule do
    use PhoenixKit.Module

    @impl PhoenixKit.Module
    def module_key, do: "sim_using_fake"
    @impl PhoenixKit.Module
    def module_name, do: "Sign-in method using fake"
    @impl PhoenixKit.Module
    def enabled?, do: true
    @impl PhoenixKit.Module
    def enable_system, do: :ok
    @impl PhoenixKit.Module
    def disable_system, do: :ok

    @impl PhoenixKit.Module
    def sign_in_methods do
      [%{id: :sim_using, label: "Using", path: "/users/using/start"}]
    end
  end

  defmodule PlainModule do
    use PhoenixKit.Module

    @impl PhoenixKit.Module
    def module_key, do: "sim_plain_fake"
    @impl PhoenixKit.Module
    def module_name, do: "Sign-in method plain fake"
    @impl PhoenixKit.Module
    def enabled?, do: true
    @impl PhoenixKit.Module
    def enable_system, do: :ok
    @impl PhoenixKit.Module
    def disable_system, do: :ok
  end

  defmodule OnModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{id: "sim-on-login", label: "On login", path: "/users/on/login"},
        %{
          id: "sim-on-both",
          label: "On both",
          path: "/users/on/both",
          pages: [:login, :register]
        },
        %{
          id: "sim-on-register",
          label: "On register",
          path: "/users/on/register",
          pages: [:register]
        }
      ]
    end
  end

  defmodule OffModule do
    def enabled?, do: false

    def sign_in_methods do
      [%{id: "sim-off", label: "Off", path: "/users/off/start", pages: [:login, :register]}]
    end
  end

  defmodule OffRaisingModule do
    def enabled?, do: false
    def sign_in_methods, do: raise("never asked")
  end

  defmodule NoEnabledModule do
    def sign_in_methods do
      [%{id: "sim-no-enabled", label: "No enabled", path: "/users/none/start"}]
    end
  end

  defmodule VisibleModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{id: "sim-v-false", label: "No", path: "/users/v/no", visible: fn _ctx -> false end},
        %{id: "sim-v-nil", label: "Nil", path: "/users/v/nil", visible: fn _ctx -> nil end},
        %{id: "sim-v-true", label: "Yes", path: "/users/v/yes", visible: fn _ctx -> true end},
        %{
          id: "sim-v-raises",
          label: "Raises",
          path: "/users/v/raises",
          visible: fn _ctx -> raise "boom" end
        },
        %{
          id: "sim-v-throws",
          label: "Throws",
          path: "/users/v/throws",
          visible: fn _ctx -> throw(:boom) end
        },
        %{
          id: "sim-v-ctx",
          label: "Context",
          path: "/users/v/ctx",
          pages: [:login, :register],
          visible: fn ctx -> ctx.host == "login.example.test" and ctx.scope == :a_scope end
        }
      ]
    end
  end

  defmodule BrokenModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        :not_a_map,
        %{id: "sim-b-url", label: "URL", path: "https://evil.example/start"},
        %{id: "sim-b-ok", label: "Fine", path: "/users/b/ok"}
      ]
    end
  end

  defmodule RaisingModule do
    def enabled?, do: true
    def sign_in_methods, do: raise("boom")
  end

  defmodule GarbageModule do
    def enabled?, do: true
    def sign_in_methods, do: :garbage
  end

  defmodule UnavailableModule do
    def enabled?, do: exit(:unavailable)

    def sign_in_methods,
      do: [%{id: "sim-unavailable", label: "Unavailable", path: "/users/u/start"}]
  end

  defmodule EnabledRaisingModule do
    def enabled?, do: raise("secret-enabled-message")

    def sign_in_methods,
      do: [%{id: "sim-enabled-raises", label: "Raises", path: "/users/er/start"}]
  end

  defmodule EnabledThrowingModule do
    def enabled?, do: throw(:secret_enabled_throw)

    def sign_in_methods,
      do: [%{id: "sim-enabled-throws", label: "Throws", path: "/users/et/start"}]
  end

  defmodule EnabledExitingModule do
    def enabled?, do: exit(:secret_enabled_exit)

    def sign_in_methods,
      do: [%{id: "sim-enabled-exits", label: "Exits", path: "/users/ee/start"}]
  end

  defmodule ThrowingModule do
    def enabled?, do: true
    def sign_in_methods, do: throw(:boom)
  end

  defmodule ExitingModule do
    def enabled?, do: true
    def sign_in_methods, do: exit(:boom)
  end

  defmodule GeneratedIdsModule do
    def enabled?, do: true

    def sign_in_methods do
      [%{id: "bad id #{System.unique_integer([:positive])}", label: "X", path: "/users/g/start"}]
    end
  end

  # Each call returns a fresh, valid id: the warning keys must not follow it.
  defmodule FreshLabelRaisesModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{
          id: "sim-fresh-#{System.unique_integer([:positive])}",
          label: fn -> raise "boom" end,
          path: "/users/f/label"
        }
      ]
    end
  end

  defmodule FreshVisibleRaisesModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{
          id: "sim-fresh-#{System.unique_integer([:positive])}",
          label: "Fresh",
          path: "/users/f/visible",
          visible: fn _ctx -> raise "boom" end
        }
      ]
    end
  end

  defmodule FreshDuplicateModule do
    def enabled?, do: true

    def sign_in_methods do
      id = "sim-fresh-#{System.unique_integer([:positive])}"

      [
        %{id: id, label: "First", path: "/users/f/first"},
        %{id: id, label: "Second", path: "/users/f/second"}
      ]
    end
  end

  defmodule LabelsModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{id: "sim-l-ok", label: fn -> "Fine" end, path: "/users/l/ok"},
        %{id: "sim-l-blank", label: fn -> "" end, path: "/users/l/blank"},
        %{id: "sim-l-atom", label: fn -> :nope end, path: "/users/l/atom"},
        %{id: "sim-l-raises", label: fn -> raise "boom" end, path: "/users/l/raises"},
        %{id: "sim-l-throws", label: fn -> throw(:boom) end, path: "/users/l/throws"},
        %{id: "sim-l-exits", label: fn -> exit(:boom) end, path: "/users/l/exits"},
        %{id: "sim-l-space", label: fn -> "  " end, path: "/users/l/space"}
      ]
    end
  end

  defmodule HostModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{
          id: "sim-h-none",
          label: "No host",
          path: "/users/h/none",
          visible: fn ctx -> ctx.host == nil end
        },
        %{
          id: "sim-h-named",
          label: "Named host",
          path: "/users/h/named",
          visible: fn ctx -> ctx.host == "login.example.test" and ctx.scope == :a_scope end
        }
      ]
    end
  end

  defmodule OrderModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{id: "sim-o-late", label: "Late", path: "/users/o/late", priority: 900},
        %{id: "sim-o-default-a", label: "A", path: "/users/o/a"},
        %{id: "sim-o-first", label: "First", path: "/users/o/first", priority: 10},
        %{id: "sim-o-default-b", label: "B", path: "/users/o/b"}
      ]
    end
  end

  defmodule DuplicateModule do
    def enabled?, do: true

    def sign_in_methods,
      do: [%{id: "sim-on-login", label: "Again", path: "/users/dup/start"}]
  end

  defmodule LeakyModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{
          id: "sim-leaky",
          label: "Leaky",
          path: "/users/leaky/start",
          visible: fn ctx -> {:ok, _} = ctx.scope end
        }
      ]
    end
  end

  setup do
    forget_warnings()
    on_exit(&forget_warnings/0)
  end

  # Warnings are logged once per VM; each test starts from none.
  defp forget_warnings do
    for {{SignInMethod, :warned, _} = key, _} <- :persistent_term.get(),
        do: :persistent_term.erase(key)
  end

  defp with_registered(modules, fun) do
    for module <- modules, do: :ok = ModuleRegistry.register(module)

    try do
      fun.()
    after
      Enum.each(modules, &ModuleRegistry.unregister/1)
    end
  end

  defp context(page, overrides \\ []),
    do: Map.merge(%{page: page, host: "login.example.test", scope: nil}, Map.new(overrides))

  defp ids(methods), do: Enum.map(methods, &to_string(&1.id))

  defp warning_keys,
    do: for({{SignInMethod, :warned, _} = key, _} <- :persistent_term.get(), do: key)

  describe "new/1" do
    test "a map or a keyword list, with defaults" do
      assert {:ok,
              %SignInMethod{
                id: "smart-id",
                label: "Smart-ID",
                icon: nil,
                path: "/users/smart-id/start",
                pages: [:login],
                visible: nil,
                priority: 500
              }} =
               SignInMethod.new(%{
                 id: "smart-id",
                 label: "Smart-ID",
                 path: "/users/smart-id/start"
               })

      assert {:ok, %SignInMethod{id: :smart_id, pages: [:login, :register]}} =
               SignInMethod.new(
                 id: :smart_id,
                 label: "Smart-ID",
                 path: "/users/smart-id/start",
                 pages: [:login, :register]
               )
    end

    test "accepts a label function, an icon, a visible function and a priority" do
      assert {:ok, %SignInMethod{icon: "hero-identification", priority: 10} = method} =
               SignInMethod.new(%{
                 id: "x",
                 label: fn -> "X" end,
                 path: "/users/x/start",
                 icon: "hero-identification",
                 visible: fn _ctx -> true end,
                 priority: 10
               })

      assert is_function(method.label, 0)
      assert is_function(method.visible, 1)
    end

    test "refuses a path that is not a local path without a query" do
      for path <- [
            "https://evil.example/start",
            "//evil.example/start",
            "users/smart-id/start",
            "/users/x?next=1",
            "/users/x#frag",
            "",
            nil,
            :atom
          ] do
        assert {:error, _} = SignInMethod.new(%{id: "x", label: "X", path: path})
      end
    end

    test "refuses a path with a .. segment, however it is written" do
      for path <- [
            "/..",
            "/users/..",
            "/users/../..//evil.com",
            "/users/../x",
            "/users/%2e%2e/x",
            "/users/%2E%2e/x",
            "/users/.%2e/x",
            "/users/..\\x",
            "/users/x/../../y"
          ] do
        assert {:error, _} = SignInMethod.new(%{id: "x", label: "X", path: path}),
               "accepted #{inspect(path)}"
      end

      for path <- ["/users/a..b/start", "/users/..a/start", "/users/a.b/..c"] do
        assert {:ok, _} = SignInMethod.new(%{id: "x", label: "X", path: path}),
               "refused #{inspect(path)}"
      end
    end

    test "refuses a path that starts with a backslash or holds a control character" do
      for path <- [
            "/\\evil.example",
            "/users/x\ty",
            "/users/x\r\ny",
            "/users/x\0y",
            "/users/x\ay"
          ] do
        assert {:error, _} = SignInMethod.new(%{id: "x", label: "X", path: path}),
               "accepted #{inspect(path)}"
      end
    end

    test "refuses pages that are not a non-empty list of :login and :register" do
      for pages <- [[], [:admin], [:login, :other], :login, "login", [:login, "register"]] do
        assert {:error, _} =
                 SignInMethod.new(%{id: "x", label: "X", path: "/users/x", pages: pages})
      end
    end

    test "refuses a priority that is not an integer" do
      for priority <- [1.5, "10", nil, :high] do
        assert {:error, _} =
                 SignInMethod.new(%{id: "x", label: "X", path: "/users/x", priority: priority})
      end
    end

    test "refuses an id, label, icon or visible of the wrong shape, and unknown keys" do
      base = %{id: "x", label: "X", path: "/users/x"}

      for id <- ["", "Has Space", "a/b", nil, 1] do
        assert {:error, _} = SignInMethod.new(%{base | id: id})
      end

      for label <- ["", "  ", "\t\n", nil, fn _ -> "X" end, {Mod, :fun, []}] do
        assert {:error, _} = SignInMethod.new(%{base | label: label})
      end

      assert {:error, blank} = SignInMethod.new(%{base | label: "  "})
      assert blank =~ "must not be blank"

      for icon <- [
            "",
            "puzzle",
            :hero_x,
            1,
            "hero-",
            "hero-x bar onclick",
            ~s(hero-x" onclick="y),
            "hero-X",
            "hero-x\n"
          ] do
        assert {:error, _} = SignInMethod.new(Map.put(base, :icon, icon)),
               "accepted #{inspect(icon)}"
      end

      for icon <- ["hero-identification", "hero-arrow-path-20-solid"] do
        assert {:ok, _} = SignInMethod.new(Map.put(base, :icon, icon))
      end

      for visible <- [fn -> true end, :yes, {Mod, :fun}] do
        assert {:error, _} = SignInMethod.new(Map.put(base, :visible, visible))
      end

      assert {:error, reason} = SignInMethod.new(Map.put(base, :lable, "typo"))
      assert reason =~ "lable"

      assert {:error, _} = SignInMethod.new(%{id: "x", label: "X"})
      assert {:error, _} = SignInMethod.new(:not_a_map)
      assert {:error, _} = SignInMethod.new(["not", "keywords"])
    end
  end

  describe "label/1" do
    test "a string is shown as is, a function is called on each call" do
      {:ok, plain} = SignInMethod.new(%{id: "plain", label: "Plain", path: "/users/p"})
      assert SignInMethod.label(plain) == "Plain"

      counter = :counters.new(1, [])

      {:ok, dynamic} =
        SignInMethod.new(%{
          id: "dynamic",
          label: fn ->
            :counters.add(counter, 1, 1)
            "Call #{:counters.get(counter, 1)}"
          end,
          path: "/users/d"
        })

      assert SignInMethod.label(dynamic) == "Call 1"
      assert SignInMethod.label(dynamic) == "Call 2"
    end

    test "a label that is blank, not a string, raises, throws or exits has no label, with one warning" do
      labels = [
        {"blank", fn -> "" end},
        {"whitespace", fn -> " \t\n " end},
        {"wrong", fn -> :nope end},
        {"raising", fn -> raise "secret-label-message" end},
        {"throwing", fn -> throw(:boom) end},
        {"exiting", fn -> exit(:boom) end}
      ]

      log =
        capture_log(fn ->
          for {id, label} <- labels do
            {:ok, method} = SignInMethod.new(%{id: id, label: label, path: "/users/x"})
            # Warnings are one per module: give each method a module of its own.
            method = %{method | module: Module.concat(__MODULE__, "Label#{id}")}

            assert SignInMethod.label(method) == nil
            assert SignInMethod.label(method) == nil
          end
        end)

      assert count(log, "label of the sign-in method") == 6
      refute log =~ "secret-label-message"
    end
  end

  describe "list/1" do
    test "offers the methods of enabled modules only" do
      with_registered([OnModule, OffModule, NoEnabledModule], fn ->
        listed = ids(SignInMethod.list(context(:login)))

        assert "sim-on-login" in listed
        refute "sim-off" in listed
        refute "sim-no-enabled" in listed
      end)
    end

    test "a disabled module is not asked for its methods" do
      with_registered([OffRaisingModule], fn ->
        log = capture_log(fn -> assert SignInMethod.list(context(:login)) == [] end)

        refute log =~ "OffRaisingModule"
      end)
    end

    test "a module whose enabled? exits reads as disabled" do
      with_registered([UnavailableModule], fn ->
        capture_log(fn ->
          refute "sim-unavailable" in ids(SignInMethod.list(context(:login)))
        end)
      end)
    end

    test "a module whose enabled? raises, throws or exits reads as disabled, with one warning" do
      modules = [EnabledRaisingModule, EnabledThrowingModule, EnabledExitingModule, OnModule]

      with_registered(modules, fn ->
        log =
          capture_log(fn ->
            for _ <- 1..3 do
              assert ids(SignInMethod.list(context(:login))) == ["sim-on-login", "sim-on-both"]
            end
          end)

        assert count(log, "EnabledRaisingModule") == 1
        assert count(log, "EnabledThrowingModule") == 1
        assert count(log, "EnabledExitingModule") == 1
        assert log =~ "RuntimeError"
        refute log =~ "secret-enabled-message"
        refute log =~ "secret_enabled"
      end)
    end

    test "tags each method with its module" do
      with_registered([OnModule], fn ->
        assert [%SignInMethod{module: OnModule} | _] = SignInMethod.list(context(:login))
      end)
    end

    test "a module that defines no sign_in_methods contributes nothing" do
      with_registered([PlainModule], fn ->
        assert SignInMethod.list(context(:login)) == []
        assert SignInMethod.list(context(:register)) == []
      end)
    end

    test "a module built with `use PhoenixKit.Module` can declare them" do
      with_registered([UsingModule], fn ->
        assert [%{id: :sim_using, module: UsingModule}] = SignInMethod.list(context(:login))
      end)
    end

    test "filters by the page" do
      with_registered([OnModule], fn ->
        assert ids(SignInMethod.list(context(:login))) == ["sim-on-login", "sim-on-both"]
        assert ids(SignInMethod.list(context(:register))) == ["sim-on-both", "sim-on-register"]
      end)
    end

    test "a page that is neither login nor register is offered nothing" do
      with_registered([OnModule], fn ->
        assert SignInMethod.list(context(:admin)) == []
        assert SignInMethod.list(%{}) == []
      end)
    end

    test "`visible` decides, and only a literal true shows the method" do
      with_registered([VisibleModule], fn ->
        capture_log(fn ->
          listed = ids(SignInMethod.list(context(:login)))

          assert "sim-v-true" in listed
          refute "sim-v-false" in listed
          refute "sim-v-nil" in listed
        end)
      end)
    end

    test "`visible` that raises or throws hides the method and does not raise, with one warning" do
      with_registered([VisibleModule], fn ->
        log =
          capture_log(fn ->
            for _ <- 1..3 do
              listed = ids(SignInMethod.list(context(:login)))
              refute "sim-v-raises" in listed
              refute "sim-v-throws" in listed
              assert "sim-v-true" in listed
            end
          end)

        assert count(log, "visibility check of the sign-in method") == 1
      end)
    end

    test "`visible` receives the page, the host and the scope" do
      with_registered([VisibleModule], fn ->
        capture_log(fn ->
          shown = context(:login, scope: :a_scope)
          assert "sim-v-ctx" in ids(SignInMethod.list(shown))
          assert "sim-v-ctx" in ids(SignInMethod.list(%{shown | page: :register}))

          refute "sim-v-ctx" in ids(SignInMethod.list(context(:login)))
          refute "sim-v-ctx" in ids(SignInMethod.list(%{shown | host: "other.example.test"}))
          refute "sim-v-ctx" in ids(SignInMethod.list(%{shown | host: nil}))
        end)
      end)
    end

    test "malformed entries are skipped with one warning, the valid ones stay" do
      with_registered([BrokenModule], fn ->
        log =
          capture_log(fn ->
            for _ <- 1..3, do: assert(ids(SignInMethod.list(context(:login))) == ["sim-b-ok"])
          end)

        assert count(log, "sim-b-url") == 1
        assert log =~ "BrokenModule"
      end)
    end

    test "a callback that raises, throws, exits or returns garbage breaks neither the list nor other modules" do
      modules = [RaisingModule, ThrowingModule, ExitingModule, GarbageModule, OnModule]

      with_registered(modules, fn ->
        log =
          capture_log(fn ->
            for _ <- 1..3 do
              assert ids(SignInMethod.list(context(:login))) == ["sim-on-login", "sim-on-both"]
            end
          end)

        assert count(log, "RaisingModule") == 1
        assert count(log, "ThrowingModule") == 1
        assert count(log, "ExitingModule") == 1
        assert count(log, "GarbageModule") == 1
      end)
    end

    test "warning keys follow the module and the kind, never an id a module generates" do
      cases = [
        {FreshLabelRaisesModule, "label of the sign-in method"},
        {FreshVisibleRaisesModule, "visibility check of the sign-in method"},
        {FreshDuplicateModule, "already declared"}
      ]

      for {module, text} <- cases do
        forget_warnings()

        with_registered([module], fn ->
          log =
            capture_log(fn ->
              for _ <- 1..20, do: SignInMethod.list(context(:login))
            end)

          assert count(log, text) == 1, "#{inspect(module)} logged #{count(log, text)} times"
          assert length(warning_keys()) == 1, "#{inspect(module)} left #{inspect(warning_keys())}"
        end)
      end
    end

    test "ids generated at runtime do not grow the warning keys" do
      with_registered([GeneratedIdsModule], fn ->
        log =
          capture_log(fn ->
            for _ <- 1..5, do: assert(SignInMethod.list(context(:login)) == [])
          end)

        assert count(log, "GeneratedIdsModule") == 1

        keys = for {{SignInMethod, :warned, _} = key, _} <- :persistent_term.get(), do: key
        assert length(keys) == 1
      end)
    end

    test "a method whose label is unusable is not offered, with one warning" do
      with_registered([LabelsModule], fn ->
        log =
          capture_log(fn ->
            for _ <- 1..3, do: assert(ids(SignInMethod.list(context(:login))) == ["sim-l-ok"])
          end)

        assert count(log, "label of the sign-in method") == 1
      end)
    end

    test "the methods come back with their label resolved to a string" do
      with_registered([LabelsModule], fn ->
        capture_log(fn ->
          assert [%SignInMethod{id: "sim-l-ok", label: "Fine"}] =
                   SignInMethod.list(context(:login))
        end)
      end)
    end

    test "orders by priority, lower first, declaration order within one priority" do
      with_registered([OrderModule], fn ->
        assert ids(SignInMethod.list(context(:login))) ==
                 ["sim-o-first", "sim-o-default-a", "sim-o-default-b", "sim-o-late"]
      end)
    end

    test "orders across modules by priority" do
      with_registered([OnModule, OrderModule], fn ->
        listed = ids(SignInMethod.list(context(:login)))

        assert hd(listed) == "sim-o-first"
        assert List.last(listed) == "sim-o-late"
      end)
    end

    test "a later duplicate id is dropped with one warning" do
      with_registered([OnModule, DuplicateModule], fn ->
        log =
          capture_log(fn ->
            for _ <- 1..2 do
              assert [%{module: OnModule}] =
                       Enum.filter(SignInMethod.list(context(:login)), &(&1.id == "sim-on-login"))
            end
          end)

        assert count(log, "already declared") == 1
      end)
    end

    test "logs no data of the person whose scope the check was given" do
      with_registered([LeakyModule], fn ->
        log =
          capture_log(fn ->
            scope = {:error, "person@example.test"}
            assert SignInMethod.list(context(:login, scope: scope)) == []
          end)

        assert log =~ "sim-leaky"
        refute log =~ "person@example.test"
      end)
    end
  end

  describe "for_socket/2" do
    test "gives the page the host the socket is served on and its scope" do
      socket = %Phoenix.LiveView.Socket{
        host_uri: URI.parse("https://login.example.test/users/log-in"),
        assigns: %{__changed__: %{}, phoenix_kit_current_scope: :a_scope}
      }

      with_registered([HostModule], fn ->
        assert ids(SignInMethod.for_socket(:login, socket)) == ["sim-h-named"]
      end)
    end

    test "a socket with no host URI reads as no host" do
      with_registered([HostModule], fn ->
        for host_uri <- [nil, :not_mounted_at_router] do
          socket = %Phoenix.LiveView.Socket{host_uri: host_uri}

          assert ids(SignInMethod.for_socket(:login, socket)) == ["sim-h-none"]
        end
      end)
    end
  end

  defp count(log, text), do: length(String.split(log, text)) - 1
end
