defmodule PhoenixKit.Integration.Settings.OrganizationTaxSourceTest do
  @moduledoc """
  The tax rate and switch are the billing settings, the ones invoices are made
  by. The organization page shows those, and writes one only when a person
  changed it there.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.CountryData
  alias PhoenixKit.Utils.Routes

  @form ~s(form[phx-submit="save_tax"])
  @rate "billing_default_tax_rate"
  @enabled "billing_tax_enabled"

  setup do
    Settings.delete_setting("company_info")
    set!(@rate, "0")
    set!(@enabled, "false")

    {admin, _token} = create_admin_user()
    %{conn: log_in_user(build_conn(), admin)}
  end

  defp set!(key, value), do: {:ok, _} = Settings.update_setting(key, value)

  defp open(conn) do
    {:ok, lv, _html} = live(conn, Routes.path("/admin/settings/organization"))
    lv
  end

  # Submits the form as the page holds it, `changes` typed over it.
  defp save(lv, changes \\ %{}), do: lv |> form(@form) |> render_submit(changes)

  # What the page stored before this test's "billing" change.
  defp saved_here!(conn, enabled, rate),
    do: conn |> open() |> save(%{"tax_enabled" => enabled, "tax_rate" => rate})

  defp shows_rate?(lv, rate), do: has_element?(lv, ~s(input[name="tax_rate"][value="#{rate}"]))

  defp ticked?(lv),
    do: has_element?(lv, ~s(input[type="checkbox"][name="tax_enabled"][checked]))

  defp leftover!(enabled, rate) do
    {:ok, _} =
      Settings.update_json_setting("company_info", %{
        "name" => "Acme",
        "tax_enabled" => enabled,
        "tax_rate" => rate
      })
  end

  # Rolled back with the test's transaction, like everything else it writes.
  defp refuse_writes!(key) do
    PhoenixKit.Test.Repo.query!("""
    CREATE FUNCTION pk_test_refuse() RETURNS trigger LANGUAGE plpgsql AS
    $$ BEGIN RAISE EXCEPTION 'refused by the test'; END $$
    """)

    PhoenixKit.Test.Repo.query!("""
    CREATE TRIGGER pk_test_refuse BEFORE INSERT OR UPDATE ON phoenix_kit_settings
    FOR EACH ROW WHEN (NEW.key = '#{key}') EXECUTE FUNCTION pk_test_refuse()
    """)
  end

  defp capture_and_return(fun) do
    {result, _log} = with_log(fun)
    result
  end

  # Stands in for a second window: it renames the company right after the page
  # reads the document without holding its row. A read that locks the row
  # (`FOR UPDATE`) is one that window would have to wait for.
  defp another_window_saves_after_the_next_unlocked_read do
    id = {__MODULE__, make_ref()}
    :telemetry.attach(id, [:phoenix_kit, :test, :repo, :query], &__MODULE__.on_query/4, id)
    on_exit(fn -> :telemetry.detach(id) end)
  end

  @doc false
  def on_query(_event, _measurements, %{query: query, params: ["company_info"]}, id) do
    if query =~ "value_json" and not (query =~ "FOR UPDATE") do
      :telemetry.detach(id)
      info = Settings.get_json_setting("company_info")

      {:ok, _} =
        Settings.update_json_setting("company_info", Map.put(info, "name", "Acme Two"))
    end
  end

  def on_query(_event, _measurements, _metadata, _id), do: :ok

  describe "a value changed in billing" do
    test "is what the page shows, and saving it as shown keeps it", %{conn: conn} do
      saved_here!(conn, "true", "24")
      set!(@rate, "10")

      lv = open(conn)
      assert shows_rate?(lv, "10")

      save(lv)
      assert Settings.get_setting(@rate) == "10"
    end

    test "holds for tax that was switched off", %{conn: conn} do
      saved_here!(conn, "true", "24")
      set!(@enabled, "false")

      lv = open(conn)
      refute ticked?(lv)

      save(lv)
      assert Settings.get_setting(@enabled) == "false"
    end
  end

  describe "a page left open while billing changed" do
    test "writes nothing when saved as it was", %{conn: conn} do
      set!(@rate, "24")
      set!(@enabled, "true")
      lv = open(conn)

      set!(@rate, "10")
      set!(@enabled, "false")
      assert shows_rate?(lv, "24")
      html = save(lv)

      assert Settings.get_setting(@rate) == "10"
      assert Settings.get_setting(@enabled) == "false"
      assert html =~ "No changes to the tax settings"
      refute html =~ "Tax settings saved"
      assert shows_rate?(lv, "10")
      refute ticked?(lv)
    end

    test "does not write its old tick along with a changed rate", %{conn: conn} do
      set!(@rate, "24")
      set!(@enabled, "true")
      lv = open(conn)

      set!(@enabled, "false")
      assert ticked?(lv)
      save(lv, %{"tax_rate" => "30"})

      assert Settings.get_setting(@rate) == "30"
      assert Settings.get_setting(@enabled) == "false"
    end

    test "writes only what was changed on it", %{conn: conn} do
      set!(@rate, "24")
      lv = open(conn)

      set!(@rate, "10")
      assert shows_rate?(lv, "24")
      save(lv, %{"tax_enabled" => "true"})

      assert Settings.get_setting(@enabled) == "true"
      assert Settings.get_setting(@rate) == "10"
    end

    # A focused field keeps its value through a reconnect; a new element does not.
    test "gets a new field when the stored value moved", %{conn: conn} do
      set!(@rate, "24")
      lv = open(conn)
      assert has_element?(lv, ~s([id="tax-rate-24"]))

      set!(@rate, "10")
      send(lv.pid, {:organization_settings_changed, %{}})

      assert has_element?(lv, ~s([id="tax-rate-10"]))
      refute has_element?(lv, ~s([id="tax-rate-24"]))
    end

    test "writes nothing from a form that does not say what it showed", %{conn: conn} do
      set!(@rate, "24")
      lv = open(conn)

      html = render_submit(lv, "save_tax", %{"tax_enabled" => "true", "tax_rate" => "30"})

      assert html =~ "Failed to save tax settings"
      assert Settings.get_setting(@rate) == "24"
      assert Settings.get_setting(@enabled) == "false"
    end
  end

  describe "a value left in company_info" do
    # Billing and the shop charge nothing here, so the page shows nothing.
    test "is named, not applied, where billing has no setting", %{conn: conn} do
      Settings.delete_setting(@rate)
      Settings.delete_setting(@enabled)
      leftover!(true, "19")

      lv = open(conn)
      assert shows_rate?(lv, "0")
      refute ticked?(lv)
      assert render(lv) =~ "An earlier value saved here: 19%"
      assert %{enabled: false, rate: "0"} = CountryData.get_tax_config()

      save(lv)
      assert Settings.get_setting(@rate) == nil
      assert CountryData.get_company_info()["tax_rate"] == "19"
    end

    # Billing's settings page leaves the row with no value when the rate is erased.
    test "does not return when the rate is erased in billing", %{conn: conn} do
      set!(@rate, "24")
      set!(@enabled, "true")
      leftover!(true, "24")
      set!(@rate, "")
      assert Settings.get_setting(@rate) in [nil, ""]

      lv = open(conn)
      assert shows_rate?(lv, "0")
      assert render(lv) =~ "An earlier value saved here: 24%"
      assert %{rate: "0"} = CountryData.get_tax_config()
    end

    # The migration seeds "0" and "false", which is what invoices go by.
    test "stays until a changed tax is saved", %{conn: conn} do
      leftover!(true, "24")

      lv = open(conn)
      assert shows_rate?(lv, "0")
      refute ticked?(lv)
      assert render(lv) =~ "An earlier value saved here: 24%"

      save(lv)

      assert Settings.get_setting(@rate) == "0"
      assert CountryData.get_company_info()["tax_rate"] == "24"
      assert render(lv) =~ "An earlier value saved here"

      save(lv, %{"tax_rate" => "24"})

      assert Settings.get_setting(@rate) == "24"
      info = CountryData.get_company_info()
      assert info["name"] == "Acme"
      refute Map.has_key?(info, "tax_rate")
      refute Map.has_key?(info, "tax_enabled")
      refute render(lv) =~ "An earlier value saved here"
    end

    test "can be let go without touching billing", %{conn: conn} do
      set!(@rate, "10")
      leftover!(true, "24")
      lv = open(conn)
      assert render(lv) =~ "An earlier value saved here: 24%"

      lv |> element(~s(button[phx-click="keep_current_tax"])) |> render_click()

      refute render(lv) =~ "An earlier value saved here"
      # A second click, from a tab that still shows the button.
      render_click(lv, "keep_current_tax")

      assert Settings.get_setting(@rate) == "10"
      assert Settings.get_setting(@enabled) == "false"
      info = CountryData.get_company_info()
      assert info["name"] == "Acme"
      refute Map.has_key?(info, "tax_rate")
      refute Map.has_key?(info, "tax_enabled")
    end

    test "is removed without losing what another window saved meanwhile", %{conn: conn} do
      leftover!(true, "24")
      lv = open(conn)
      another_window_saves_after_the_next_unlocked_read()

      lv |> element(~s(button[phx-click="keep_current_tax"])) |> render_click()

      info = CountryData.get_company_info()
      assert info["name"] == "Acme Two"
      refute Map.has_key?(info, "tax_rate")
    end

    test "that could not be removed does not undo a saved tax", %{conn: conn} do
      leftover!(true, "24")
      lv = open(conn)
      refuse_writes!("company_info")

      html = capture_and_return(fn -> save(lv, %{"tax_rate" => "30"}) end)

      assert Settings.get_setting(@rate) == "30"
      assert html =~ "Tax settings saved"
      refute html =~ "Failed to save tax settings"
      assert html =~ "An earlier value saved here: 24%"
    end

    test "that is not a number or text does not break the page", %{conn: conn} do
      leftover!(%{"a" => 1}, %{"a" => 1})

      assert conn |> open() |> shows_rate?("0")
    end
  end

  test "saving the company information leaves the tax keys and billing alone", %{conn: conn} do
    leftover!(true, "24")
    set!(@rate, "10")
    lv = open(conn)

    render_submit(lv, "save_company", %{
      "company_name" => "Acme Two",
      "company_country" => "EE",
      "company_address_line1" => "Harbour 1",
      "company_city" => "Tallinn",
      "company_postal_code" => "10111",
      "company_registration" => "12345678"
    })

    info = CountryData.get_company_info()
    assert info["name"] == "Acme Two"
    assert info["tax_rate"] == "24"
    assert Settings.get_setting(@rate) == "10"
  end

  test "an unreadable rate is named, and not written back", %{conn: conn} do
    set!(@rate, "about 20")
    lv = open(conn)

    assert render(lv) =~ "The stored tax rate cannot be read: about 20."

    save(lv, %{"tax_enabled" => "true"})

    assert Settings.get_setting(@rate) == "about 20"
    assert Settings.get_setting(@enabled) == "true"
  end

  # LiveView replays after a reconnect only a form that has `phx-change` itself.
  test "a refused value is not written by a reconnect: the form is never replayed", %{conn: conn} do
    lv = open(conn)
    save(lv, %{"tax_rate" => "7.125"})

    assert has_element?(lv, "form#tax-settings-form")
    refute has_element?(lv, "form#tax-settings-form[phx-change]")
    assert Settings.get_setting(@rate) == "0"
  end

  test "a forged value that is not text is refused without breaking the page", %{conn: conn} do
    set!(@rate, "24")
    lv = open(conn)
    shown = %{"tax_shown_rate" => "24", "tax_shown_enabled" => "false"}
    forged = %{"a" => "1"}

    assert render_submit(lv, "save_tax", Map.put(shown, "tax_rate", forged)) =~
             "Tax rate must be a number"

    render_submit(lv, "save_tax", %{shown | "tax_shown_rate" => forged})
    render_change(lv, "tax_rate_changed", %{"tax_rate" => forged})

    assert has_element?(lv, "form#tax-settings-form")
    assert Settings.get_setting(@rate) == "24"
  end

  # One write the database refuses must not leave the others behind.
  test "is written all or nothing", %{conn: conn} do
    set!(@rate, "24")
    set!("shop_tax_rate", "24")

    refuse_writes!("shop_tax_rate")

    Process.flag(:trap_exit, true)
    lv = open(conn)

    capture_log(fn ->
      try do
        save(lv, %{"tax_enabled" => "true", "tax_rate" => "30"})
      catch
        :exit, _reason -> :ok
      end
    end)

    assert Settings.get_setting(@rate) == "24"
    assert Settings.get_setting(@enabled) == "false"
    assert Settings.get_setting("shop_tax_rate") == "24"
  end

  describe "the rate as typed" do
    test "takes a comma and a percent sign, and is stored with a dot", %{conn: conn} do
      lv = open(conn)
      save(lv, %{"tax_rate" => "7,5 %"})

      assert Settings.get_setting(@rate) == "7.5"
      assert Settings.get_setting("shop_tax_rate") == "7.5"
    end

    test "is refused with more than two decimals", %{conn: conn} do
      lv = open(conn)

      assert save(lv, %{"tax_rate" => "7.125"}) =~ "with at most two decimal places"
      assert Settings.get_setting(@rate) == "0"
    end
  end

  describe "CountryData.get_tax_config/0" do
    test "goes by the billing settings" do
      leftover!(true, "24")
      set!(@rate, "24,5")

      assert %{enabled: false, rate: "24.5", rate_decimal: decimal, readable?: true} =
               CountryData.get_tax_config()

      assert Decimal.equal?(decimal, Decimal.new("0.245"))
    end

    test "says a stored rate cannot be read rather than making it another number" do
      set!(@rate, "about 20")

      assert %{rate: "about 20", readable?: false, rate_decimal: decimal} =
               CountryData.get_tax_config()

      assert Decimal.equal?(decimal, 0)
    end
  end
end
