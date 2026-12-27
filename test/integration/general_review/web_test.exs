defmodule PhoenixKit.Integration.GeneralReview.WebTest do
  @moduledoc """
  Page and controller fixes from the 2026-12-25 general review: a malformed
  sign-in body, the tax form, the user status dialogs confirmed by two admins,
  stale ids on the send profile and activity pages, and a module that is not
  installed.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Email.SendProfile
  alias PhoenixKit.Email.SendProfiles
  alias PhoenixKit.Integrations
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.History
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Live.Settings.Organization

  defp admin_conn do
    {admin, _token} = create_admin_user()
    log_in_user(build_conn(), admin)
  end

  defp person do
    {:ok, user} =
      Auth.register_user(%{
        email: "gr-web-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    user
  end

  describe "POST /users/log-in with a malformed body" do
    for {label, body} <- [
          {"no password", %{"user" => %{"email" => "a@b.c"}}},
          {"no identifier", %{"user" => %{"password" => "x"}}},
          {"a password that is not text", %{"user" => %{"email" => "a@b.c", "password" => %{}}}},
          {"no user map", %{"email" => "a@b.c"}},
          {"a user that is not a map", %{"user" => "a@b.c"}}
        ] do
      test "#{label} is a failed sign-in, not a server error" do
        conn = post(build_conn(), Routes.path("/users/log-in"), unquote(Macro.escape(body)))

        assert redirected_to(conn) == Routes.path("/users/log-in")

        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
                 "Invalid email/username or password"
      end
    end
  end

  describe "Organization tax settings" do
    setup do
      Settings.delete_setting("company_info")
      :ok
    end

    defp submit_tax(lv, params),
      do: lv |> element(~s(form[phx-submit="save_tax"])) |> render_submit(params)

    test "a blank rate is saved as 0, in every key" do
      {:ok, lv, _html} = live(admin_conn(), Routes.path("/admin/settings/organization"))

      html = submit_tax(lv, %{"tax_enabled" => "true", "tax_rate" => ""})

      assert html =~ "Tax settings saved"
      assert Organization.get_company_info()["tax_rate"] == "0"
      assert Settings.get_setting("billing_default_tax_rate") == "0"
      assert Settings.get_setting("shop_tax_rate") == "0"
      assert Settings.get_setting("billing_tax_enabled") == "true"
    end

    test "a rate that is not a number from 0 to 100 is refused and nothing is written" do
      {:ok, lv, _html} = live(admin_conn(), Routes.path("/admin/settings/organization"))
      submit_tax(lv, %{"tax_enabled" => "true", "tax_rate" => "20"})

      html = render_submit(lv, "save_tax", %{"tax_enabled" => "true", "tax_rate" => "abc"})

      assert html =~ "Tax rate must be a number between 0 and 100"
      assert Organization.get_company_info()["tax_rate"] == "20"
      assert Settings.get_setting("billing_default_tax_rate") == "20"
    end

    test "the save is recorded with the admin as its actor" do
      {admin, _token} = create_admin_user()
      conn = log_in_user(build_conn(), admin)
      {:ok, lv, _html} = live(conn, Routes.path("/admin/settings/organization"))

      submit_tax(lv, %{"tax_enabled" => "true", "tax_rate" => "21"})

      assert [%{actor_uuid: actor} | _] =
               History.list("billing_default_tax_rate")

      assert actor == admin.uuid
    end
  end

  describe "the status dialog confirmed after someone else acted" do
    test "the users list does not reverse a deactivation" do
      target = person()
      {:ok, lv, _html} = live(admin_conn(), Routes.path("/admin/users"))

      render_click(lv, "request_status_toggle", %{
        "user_uuid" => target.uuid,
        "is_active" => "true"
      })

      # Another admin confirms the same dialog first.
      {:ok, _} = Auth.update_user_status(Repo.get!(User, target.uuid), %{"is_active" => false})

      html =
        render_click(lv, "confirm_action", %{
          "action" => "toggle_user_status",
          "user_uuid" => target.uuid
        })

      assert html =~ "Someone else already changed this user"
      refute Repo.get!(User, target.uuid).is_active
    end

    test "the users list still deactivates when nothing changed meanwhile" do
      target = person()
      {:ok, lv, _html} = live(admin_conn(), Routes.path("/admin/users"))

      render_click(lv, "request_status_toggle", %{
        "user_uuid" => target.uuid,
        "is_active" => "true"
      })

      render_click(lv, "confirm_action", %{
        "action" => "toggle_user_status",
        "user_uuid" => target.uuid
      })

      refute Repo.get!(User, target.uuid).is_active
    end

    test "the users list does not re-confirm an address someone else unconfirmed" do
      target = person()
      {:ok, lv, _html} = live(admin_conn(), Routes.path("/admin/users"))

      render_click(lv, "request_confirmation_toggle", %{
        "user_uuid" => target.uuid,
        "is_confirmed" => "true"
      })

      {:ok, _} = Auth.toggle_user_confirmation(Repo.get!(User, target.uuid))
      assert Repo.get!(User, target.uuid).confirmed_at == nil

      html =
        render_click(lv, "confirm_action", %{
          "action" => "toggle_user_confirmation",
          "user_uuid" => target.uuid
        })

      assert html =~ "Someone else already changed this user"
      assert Repo.get!(User, target.uuid).confirmed_at == nil
    end

    test "a double-click on confirm_action does not toggle the user right back" do
      target = person()
      {:ok, lv, _html} = live(admin_conn(), Routes.path("/admin/users"))

      render_click(lv, "request_status_toggle", %{
        "user_uuid" => target.uuid,
        "is_active" => "true"
      })

      render_click(lv, "confirm_action", %{
        "action" => "toggle_user_status",
        "user_uuid" => target.uuid
      })

      refute Repo.get!(User, target.uuid).is_active

      # Second confirm_action after modal closed must be a no-op.
      render_click(lv, "confirm_action", %{
        "action" => "toggle_user_status",
        "user_uuid" => target.uuid
      })

      refute Repo.get!(User, target.uuid).is_active
    end

    test "user details checks the database rather than the stale assign and ignores double-click" do
      target = person()
      {:ok, lv, _html} = live(admin_conn(), Routes.path("/admin/users/view/#{target.uuid}"))

      render_click(lv, "request_status_toggle", %{"is_active" => "true"})

      # Change the user directly in Postgres without going through PubSub so the
      # LiveView's in-memory assign stays stale.
      Repo.update_all(from(u in User, where: u.uuid == ^target.uuid), set: [is_active: false])

      html = render_click(lv, "confirm_action", %{"action" => "toggle_user_status"})
      assert html =~ "Someone else already changed this user"
      refute Repo.get!(User, target.uuid).is_active

      # A second confirm_action with no open modal must not reactivate them either.
      render_click(lv, "confirm_action", %{"action" => "toggle_user_status"})
      refute Repo.get!(User, target.uuid).is_active
    end
  end

  describe "send profiles with a stale or malformed uuid" do
    setup do
      {:ok, %{uuid: integration}} =
        Integrations.add_connection("smtp", "gr #{System.unique_integer([:positive])}")

      {:ok, profile} =
        SendProfiles.create_send_profile(%{
          name: "Gone",
          integration_uuid: integration,
          provider_kind: "smtp"
        })

      %{profile: profile}
    end

    test "Make default and Delete on a deleted profile say so", %{profile: profile} do
      {:ok, lv, _html} = live(admin_conn(), Routes.path("/admin/settings/emails-bulk"))
      {:ok, _} = SendProfiles.delete_send_profile(profile)

      assert render_click(lv, "make_default", %{"uuid" => profile.uuid}) =~
               "Send profile not found"

      assert render_click(lv, "delete_send_profile", %{"uuid" => profile.uuid}) =~
               "Send profile not found"

      assert render_click(lv, "delete_send_profile", %{"uuid" => "not-a-uuid"}) =~
               "Send profile not found"
    end
  end

  describe "a send profile's connection" do
    test "cannot be a person's own connection" do
      owner = person()

      personal =
        Enum.find_value(SendProfile.valid_provider_kinds(), fn provider ->
          case Integrations.add_connection(provider, "mine", nil, owner: {:user, owner.uuid}) do
            {:ok, %{uuid: uuid}} -> {provider, uuid}
            _ -> nil
          end
        end)

      case personal do
        nil ->
          # No email provider allows a personal connection in this build:
          # nothing to refuse.
          :ok

        {provider, uuid} ->
          assert {:error, changeset} =
                   SendProfiles.create_send_profile(%{
                     name: "Borrowed",
                     integration_uuid: uuid,
                     provider_kind: provider
                   })

          assert {"integration not found", _} = changeset.errors[:base]
      end
    end
  end

  describe "activity pages with an id that is not a uuid" do
    test "the entry page takes its not-found path" do
      assert {:error, {kind, %{to: to}}} =
               live(admin_conn(), Routes.path("/admin/activity/not-a-uuid"))

      assert kind in [:redirect, :live_redirect]
      assert to =~ "/admin/activity"
    end

    test "the list ignores a resource_uuid filter that is not a uuid" do
      assert {:ok, _lv, html} =
               live(admin_conn(), Routes.path("/admin/activity") <> "?resource_uuid=abc")

      assert is_binary(html)
    end
  end

  describe "toggling a module that is not installed" do
    test "legal answers Module not found instead of crashing" do
      if ModuleRegistry.get_by_key("legal") == nil do
        {:ok, lv, _html} = live(admin_conn(), Routes.path("/admin/modules"))

        assert render_click(lv, "toggle_module", %{"key" => "legal"}) =~ "Module not found"
      end
    end
  end
end
