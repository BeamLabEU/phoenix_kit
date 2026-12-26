defmodule PhoenixKit.HiddenAdminTabsTest do
  @moduledoc """
  "I want this module's data but not its UI" is an ordinary need — a host may
  install `phoenix_kit_locations` purely as a data layer and never want its
  admin section.

  `Registry.unregister_tab/1` looks like the answer and is a trap: it mutates
  GenServer state, and the registry rebuilds from `AdminTabs.default_tabs/0`
  every time it initialises. Any supervisor restart resurrects the hidden tab
  mid-flight with nothing to signal it. The whole point of doing this from
  config, applied at init, is that it survives the rebuild — so that is what
  these test.
  """
  use ExUnit.Case, async: false

  alias PhoenixKit.Dashboard.AdminTabs
  alias PhoenixKit.Dashboard.Registry

  setup do
    previous = Application.get_env(:phoenix_kit, :hidden_admin_tabs)

    on_exit(fn ->
      if previous do
        Application.put_env(:phoenix_kit, :hidden_admin_tabs, previous)
      else
        Application.delete_env(:phoenix_kit, :hidden_admin_tabs)
      end
    end)

    :ok
  end

  # The exact composition `load_admin_defaults_internal/0` applies on every
  # registry rebuild, which is the property that matters: it is applied at the
  # rebuild, so a restart cannot resurrect a hidden tab.
  defp rebuilt_tab_ids do
    AdminTabs.default_tabs() |> Registry.apply_hidden_admin_tabs() |> Enum.map(& &1.id)
  end

  test "a configured tab id is absent from the rebuilt set" do
    # Pick a real tab so this cannot pass by naming something that never existed.
    [%{id: target} | _] = AdminTabs.core_tabs()

    assert target in rebuilt_tab_ids()

    Application.put_env(:phoenix_kit, :hidden_admin_tabs, [target])

    refute target in rebuilt_tab_ids()
  end

  test "hiding one tab leaves the others alone" do
    [%{id: target} | rest] = AdminTabs.core_tabs()
    survivor = hd(rest).id

    Application.put_env(:phoenix_kit, :hidden_admin_tabs, [target])

    ids = rebuilt_tab_ids()
    refute target in ids
    assert survivor in ids
  end

  test "an unset config hides nothing" do
    Application.delete_env(:phoenix_kit, :hidden_admin_tabs)

    assert Registry.hidden_admin_tabs() == []
    assert rebuilt_tab_ids() != []
  end

  test "non-atom entries are ignored rather than crashing the registry" do
    # A tab id is an atom; a config typo should not take the whole admin
    # sidebar down on boot.
    Application.put_env(:phoenix_kit, :hidden_admin_tabs, ["admin_dashboard", :admin_dashboard])

    assert Registry.hidden_admin_tabs() == [:admin_dashboard]
  end

  describe "hidden_admin_tab?/1 — the check every other admin tab source applies" do
    # Host `:admin_dashboard_tabs`, legacy categories and runtime `register/2`
    # all insert through this predicate; before it, only the kit's defaults
    # were filtered and a host's own tab could not be hidden from config.
    test "an admin tab named in the config is hidden, whatever its source" do
      Application.put_env(:phoenix_kit, :hidden_admin_tabs, [:admin_host_reports])

      assert Registry.hidden_admin_tab?(%PhoenixKit.Dashboard.Tab{
               id: :admin_host_reports,
               level: :admin
             })

      refute Registry.hidden_admin_tab?(%PhoenixKit.Dashboard.Tab{
               id: :admin_host_other,
               level: :admin
             })
    end

    test "a user dashboard tab with the same id is not affected" do
      Application.put_env(:phoenix_kit, :hidden_admin_tabs, [:reports])
      refute Registry.hidden_admin_tab?(%PhoenixKit.Dashboard.Tab{id: :reports, level: :user})
    end
  end

  describe "a setting that hides nothing is reported" do
    test "a string entry, a typo atom and a non-list are named; a hiding atom is not" do
      [%{id: target} | _] = AdminTabs.core_tabs()

      Application.put_env(:phoenix_kit, :hidden_admin_tabs, [
        target,
        "admin_jobs",
        :admin_jbos
      ])

      problems = Registry.hidden_admin_tabs_problems(MapSet.new([target]))

      assert [string_line, typo_line] = problems
      assert string_line =~ ~s("admin_jobs")
      assert string_line =~ ":admin_jobs"
      assert typo_line =~ ":admin_jbos"
      refute Enum.any?(problems, &(&1 =~ inspect(target)))

      Application.put_env(:phoenix_kit, :hidden_admin_tabs, :admin_jobs)
      assert [line] = Registry.hidden_admin_tabs_problems(MapSet.new())
      assert line =~ "must be a list"
      assert Registry.hidden_admin_tabs() == []
    end

    test "nothing configured, nothing reported" do
      Application.delete_env(:phoenix_kit, :hidden_admin_tabs)
      assert Registry.hidden_admin_tabs_problems(MapSet.new()) == []
    end
  end
end
