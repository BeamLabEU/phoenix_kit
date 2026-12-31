defmodule PhoenixKitWeb.CompanyNotificationLinkTest do
  @moduledoc """
  A notification about work for a company: its link leads through the page that
  switches the person to that company, from every place that shows the link.
  """

  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Activity
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.DeliveryWorker
  alias PhoenixKit.Notifications.OpenLink
  alias PhoenixKit.Notifications.Push
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.UserToken
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Live.NotificationsBell
  alias PhoenixKitWeb.Users.MultiSession

  @record "/admin/orders/WM-7?tab=thread#pk-comment-1"

  defmodule OrderHandler do
    @moduledoc false
    # Answers from the test's own words: `{:organization, uuid}` for one person,
    # nothing for anyone else.
    def notification_organization(uuid, opts) do
      send(self(), {:asked, uuid, opts[:resource_type]})

      case Application.get_env(:phoenix_kit, :test_order_buyers) do
        :raise -> raise "a secret order"
        buyers -> Map.get(buyers || %{}, opts[:user_uuid])
      end
    end
  end

  setup do
    Settings.update_setting("enable_organization_accounts", "true")
    Settings.update_setting("multi_session_enabled", "false")

    anna = F.person(%{first_name: "Anna", last_name: "Kask"})
    oak = F.organization(%{organization_name: "Oak <Works>"})
    link = F.manager(oak, anna)

    %{anna: anna, oak: oak, link: link, conn: signed_in(anna)}
  end

  defp signed_in(user) do
    {token, _row} = F.session(user)
    init_test_session(build_conn(), %{user_token: token, pk_session_accounts: [token]})
  end

  defp notification(user, organization, attrs \\ %{}) do
    {:ok, entry} =
      Activity.log(
        Map.merge(
          %{
            action: "order.commented",
            module: "orders",
            mode: "manual",
            actor_uuid: F.person().uuid,
            target_uuid: user.uuid,
            metadata: %{
              "notification_text" => "News on WM-7",
              "notification_link" => @record,
              "notification_organization_uuid" => organization && organization.uuid
            }
          },
          attrs
        )
      )

    {:ok, notification} =
      OpenLink.fetch(OpenLink.id(%Notifications.Notification{activity: entry}))

    notification
  end

  defp open(notification), do: OpenLink.open_path(OpenLink.id(notification))
  defp acting_as(conn), do: Auth.get_user_by_session_token(get_session(conn, :user_token)).uuid

  describe "the link" do
    test "leads through the page only for someone who may act for the company", s do
      n = notification(s.anna, s.oak)
      path = OpenLink.path(n, @record, s.anna.uuid)

      assert path == open(n)
      assert OpenLink.open_path?(path)
      # Short enough for a text message.
      assert String.length(OpenLink.id(n)) == 23
      assert OpenLink.url(n, s.anna) == Routes.base_url() <> path

      stranger = F.person()
      assert OpenLink.path(n, @record, stranger.uuid) == @record
      assert OpenLink.path(notification(s.anna, nil), @record, s.anna.uuid) == @record
      assert OpenLink.path(n, nil, s.anna.uuid) == nil

      Settings.update_setting("enable_organization_accounts", "false")
      assert OpenLink.path(n, @record, s.anna.uuid) == @record
    end

    test "a standalone notification can name its company", s do
      {:ok, n} =
        Notifications.create(%{
          recipient_uuid: s.anna.uuid,
          text: "News",
          link: @record,
          metadata: %{"notification_organization_uuid" => s.oak.uuid}
        })

      assert OpenLink.path(n, @record, s.anna.uuid) == open(n)
      assert {:ok, %{uuid: uuid}} = OpenLink.fetch(OpenLink.id(n))
      assert uuid == n.uuid
      assert s.conn |> get(open(n)) |> html_response(200) =~ "This is for your work at"
    end

    test "the record's handler answers for each person, over the metadata", s do
      handlers = Application.get_env(:phoenix_kit, :comment_resource_handlers)
      Application.put_env(:phoenix_kit, :comment_resource_handlers, %{"order_t" => OrderHandler})

      on_exit(fn ->
        Application.delete_env(:phoenix_kit, :test_order_buyers)

        if handlers,
          do: Application.put_env(:phoenix_kit, :comment_resource_handlers, handlers),
          else: Application.delete_env(:phoenix_kit, :comment_resource_handlers)
      end)

      order = UUIDv7.generate()
      n = notification(s.anna, s.oak, %{resource_type: "order_t", resource_uuid: order})

      # Staff of the site, linked to the company or not, open it as themselves.
      assert OpenLink.path(n, @record, s.anna.uuid) == @record
      assert_received {:asked, ^order, "order_t"}
      assert s.conn |> get(open(n)) |> redirected_to() == @record

      Application.put_env(:phoenix_kit, :test_order_buyers, %{s.anna.uuid => s.oak.uuid})
      assert OpenLink.path(n, @record, s.anna.uuid) == open(n)

      Application.put_env(:phoenix_kit, :test_order_buyers, :raise)

      # A handler that fails is asked as no handler: the metadata decides, so
      # the company link survives a broken handler.
      log =
        capture_log(fn -> assert OpenLink.path(n, @record, s.anna.uuid) == open(n) end)

      assert log =~ "notification_organization/2 failed"
      refute log =~ "a secret order"

      # Metadata that names no company still leaves the plain link.
      bare = notification(s.anna, nil, %{resource_type: "order_t", resource_uuid: order})

      capture_log(fn ->
        assert OpenLink.path(bare, @record, s.anna.uuid) == @record
      end)
    end
  end

  describe "the page" do
    test "asks, then switches and opens the record", s do
      n = notification(s.anna, s.oak)
      page = s.conn |> get(open(n)) |> html_response(200)

      assert page =~ "This is for your work at Oak &lt;Works&gt;"
      assert page =~ "Anna Kask"
      assert page =~ "Switch and open"
      assert page =~ "Stay"
      refute page =~ @record

      # Looking changes nothing: mail scanners follow links too.
      refute Repo.exists?(from(t in UserToken, where: t.user_uuid == ^s.oak.uuid))

      switched = post(s.conn, open(n))
      assert redirected_to(switched) == @record
      assert acting_as(switched) == s.oak.uuid
      assert Phoenix.Flash.get(switched.assigns.flash, :info) =~ "You are now acting as"

      # Acting for it already: no page, on either request.
      assert switched |> recycle() |> get(open(n)) |> redirected_to() == @record
      assert switched |> recycle() |> post(open(n)) |> redirected_to() == @record
    end

    test "a handler that fails still opens the record for someone acting for the company", s do
      handlers = Application.get_env(:phoenix_kit, :comment_resource_handlers)
      Application.put_env(:phoenix_kit, :comment_resource_handlers, %{"order_t" => OrderHandler})
      Application.put_env(:phoenix_kit, :test_order_buyers, :raise)

      on_exit(fn ->
        Application.delete_env(:phoenix_kit, :test_order_buyers)

        if handlers,
          do: Application.put_env(:phoenix_kit, :comment_resource_handlers, handlers),
          else: Application.delete_env(:phoenix_kit, :comment_resource_handlers)
      end)

      {:ok, acting, _} = MultiSession.act_as_organization(s.conn, s.oak.uuid)

      n =
        notification(s.anna, s.oak, %{
          resource_type: "order_t",
          resource_uuid: UUIDv7.generate()
        })

      # The metadata names the company: a broken handler is not read as
      # "personal", which would ask this person to switch back.
      capture_log(fn ->
        assert acting |> get(open(n)) |> redirected_to() == @record
        assert acting |> post(open(n)) |> redirected_to() == @record
      end)
    end

    test "from another company", s do
      birch = F.organization(%{organization_name: "Birch"})
      F.manager(birch, s.anna)
      {:ok, conn, _} = MultiSession.act_as_organization(s.conn, birch.uuid)
      n = notification(s.anna, s.oak)

      page = conn |> get(open(n)) |> html_response(200)
      assert page =~ "Birch"
      switched = post(conn, open(n))
      assert redirected_to(switched) == @record
      assert acting_as(switched) == s.oak.uuid
    end

    test "a colleague the link was forwarded to can open it for the same company", s do
      colleague = F.person()
      F.manager(s.oak, colleague)
      n = notification(s.anna, s.oak)

      switched = colleague |> signed_in() |> post(open(n))
      assert redirected_to(switched) == @record
      assert acting_as(switched) == s.oak.uuid
    end

    test "someone who no longer works there, and anyone else, learn nothing", s do
      n = notification(s.anna, s.oak)
      Repo.delete!(s.link)

      unknown = "a" <> Base.url_encode64(Ecto.UUID.dump!(UUIDv7.generate()), padding: false)

      for {conn, path} <- [
            {s.conn, open(n)},
            {signed_in(F.person()), open(n)},
            {signed_in(F.person()), open(notification(s.anna, nil))},
            {s.conn, OpenLink.open_path(unknown)}
          ],
          verb <- [:get, :post] do
        page = conn |> dispatch(@endpoint, verb, path) |> html_response(200)
        assert page =~ "can&#39;t be opened here"
        refute page =~ "Oak"
        refute page =~ "WM-7"
      end
    end

    test "signed out: the sign-in page, then back here, whatever the id", s do
      n = notification(s.anna, s.oak)
      unknown = OpenLink.open_path("a" <> String.duplicate("A", 22))

      for path <- [open(n), unknown] do
        to = build_conn() |> get(path) |> redirected_to()
        assert to == Routes.path("/users/log-in") <> Routes.return_to_query(path)
      end

      signed_in =
        post(build_conn(), Routes.path("/users/log-in"), %{
          "user" => %{
            "email_or_username" => s.anna.email,
            "password" => "ValidPassword123!",
            "return_to" => open(n)
          },
          "return_to" => open(n)
        })

      assert redirected_to(signed_in) == open(n)
    end

    test "a refusal says why and keeps the account", s do
      n = notification(s.anna, s.oak)
      limits = Application.get_env(:phoenix_kit, PhoenixKit.Users.RateLimiter)

      Application.put_env(
        :phoenix_kit,
        PhoenixKit.Users.RateLimiter,
        Keyword.merge(limits || [], organization_enter_limit: 0)
      )

      on_exit(fn ->
        if limits,
          do: Application.put_env(:phoenix_kit, PhoenixKit.Users.RateLimiter, limits),
          else: Application.delete_env(:phoenix_kit, PhoenixKit.Users.RateLimiter)
      end)

      conn = post(s.conn, open(n))
      assert html_response(conn, 200) =~ "Too many organization switches"
      assert acting_as(conn) == s.anna.uuid
    end

    test "for another account of this browser: that account first, then the company", s do
      Settings.update_setting("multi_session_enabled", "true")
      other = F.person()
      {:ok, conn} = MultiSession.add_authenticated_user(s.conn, other)
      assert acting_as(conn) == other.uuid
      n = notification(s.anna, s.oak)

      page = conn |> get(open(n)) |> html_response(200)
      assert page =~ "This notification is for another account"

      switched = post(conn, open(n))
      assert redirected_to(switched) == open(n)
      assert acting_as(switched) == s.anna.uuid
    end

    test "a personal notification clicked while acting for a company asks to switch back", s do
      {:ok, acting, _} = MultiSession.act_as_organization(s.conn, s.oak.uuid)
      personal = notification(s.anna, nil)

      page = acting |> get(open(personal)) |> html_response(200)
      assert page =~ "This notification is for another account"
      assert page =~ "Anna Kask"
      assert page =~ "Oak &lt;Works&gt;"
      refute page =~ @record

      switched = post(acting, open(personal))
      assert redirected_to(switched) == @record
      assert acting_as(switched) == s.anna.uuid
    end

    test "a personal push clicked while acting for a company asks to switch back", s do
      {:ok, acting, _} = MultiSession.act_as_organization(s.conn, s.oak.uuid)
      path = URI.parse(Push.open_url(s.anna.uuid, "/admin/mine?x=1", false)).path

      page = acting |> get(path) |> html_response(200)
      assert page =~ "This notification is for another account"
      assert page =~ "Anna Kask"
      refute page =~ "/admin/mine"

      switched = post(acting, path)
      assert redirected_to(switched) == "/admin/mine?x=1"
      assert acting_as(switched) == s.anna.uuid
    end

    test "a push for someone else names no one while acting for a company", s do
      {:ok, acting, _} = MultiSession.act_as_organization(s.conn, s.oak.uuid)
      other = F.person(%{first_name: "Olev", last_name: "Tamm"})
      path = URI.parse(Push.open_url(other.uuid, "/admin/mine", false)).path

      for conn <- [get(acting, path), post(acting, path)] do
        page = html_response(conn, 200)
        assert page =~ "can&#39;t be opened here"
        refute page =~ "Olev"
      end
    end

    test "a multi-session account removed from the company is not offered a switch", s do
      Settings.update_setting("multi_session_enabled", "true")
      other = F.person()
      {:ok, conn} = MultiSession.add_authenticated_user(s.conn, other)
      n = notification(s.anna, s.oak)
      Repo.delete!(s.link)

      page = conn |> get(open(n)) |> html_response(200)
      assert page =~ "can&#39;t be opened here"
      refute page =~ "Anna Kask"
    end
  end

  describe "where the link is shown" do
    test "a push leads there too, also while acting for a company", s do
      n = notification(s.anna, s.oak)
      full = Routes.base_url() <> open(n)
      handle = Push.open_url(s.anna.uuid, full, false) |> String.split("/open/") |> List.last()
      path = Routes.path("/notifications/open/" <> handle)

      assert s.conn |> get(path) |> redirected_to() == open(n)
      {:ok, acting, _} = MultiSession.act_as_organization(s.conn, s.oak.uuid)
      assert acting |> get(path) |> redirected_to() == open(n)
    end

    test "every channel gets it, each reader their own", s do
      ModuleRegistry.register(ChannelsModule)
      Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])
      Application.put_env(:phoenix_kit, :spec_channel_listener, self())

      on_exit(fn ->
        ModuleRegistry.unregister(ChannelsModule)
        Application.delete_env(:phoenix_kit, :test_channels_module)
        Application.delete_env(:phoenix_kit, :spec_channel_listener)
      end)

      n = notification(s.anna, s.oak)
      staff = F.person()

      for {reader, url} <- [
            {s.anna, Routes.base_url() <> open(n)},
            {staff, Routes.base_url() <> @record}
          ] do
        {:ok, _} =
          Auth.merge_user_custom_fields(
            reader,
            %{"notification_channel:spec" => %{"types" => %{"account" => true}}},
            ensure_definitions: false
          )

        job =
          DeliveryWorker.build(%{
            "activity_uuid" => n.activity.uuid,
            "recipient_uuid" => reader.uuid,
            "type_key" => "account",
            "channel" => "spec"
          })

        args = Ecto.Changeset.get_field(job, :args)
        assert :ok = DeliveryWorker.perform(%Oban.Job{args: args})
        assert_received {:spec_delivered, %{url: ^url}}
      end
    end

    test "a company notice with no record opens the default page", s do
      n =
        notification(s.anna, s.oak, %{
          metadata: %{
            "notification_text" => "News on WM-7",
            "notification_organization_uuid" => s.oak.uuid
          }
        })

      assert OpenLink.path(n, nil, s.anna.uuid) == nil
      [row] = Notifications.recent_for_user(s.anna.uuid, 5)
      admin = Routes.path("/admin")

      {:ok, bell, _} =
        live_isolated(s.conn, NotificationsBell, session: %{"user_uuid" => s.anna.uuid})

      assert {:error, {:live_redirect, %{to: ^admin}}} =
               bell |> element("button[phx-value-uuid='#{row.uuid}']") |> render_click()

      # The open URL is the switcher. After it, the default page — never "/".
      page = s.conn |> get(open(n)) |> html_response(200)
      assert page =~ "Switch and open"

      switched = post(s.conn, open(n))
      assert redirected_to(switched) == admin
      assert acting_as(switched) == s.oak.uuid
      assert switched |> recycle() |> get(open(n)) |> redirected_to() == admin

      {:ok, _} = Roles.assign_role(s.anna, "Admin")
      {:ok, inbox, _} = live(s.conn, Routes.path("/admin/notifications"))

      assert inbox
             |> element("button.leading-snug[phx-value-uuid='#{row.uuid}']")
             |> render_click() =~ "News on WM-7"
    end

    test "a blank default still lands on the admin index after a switch", s do
      on_exit(fn -> Settings.update_setting("notification_default_link", "/admin") end)
      {:ok, _} = Settings.update_setting("notification_default_link", "")

      n =
        notification(s.anna, s.oak, %{
          metadata: %{
            "notification_text" => "News on WM-7",
            "notification_organization_uuid" => s.oak.uuid
          }
        })

      [row] = Notifications.recent_for_user(s.anna.uuid, 5)

      {:ok, bell, html} =
        live_isolated(s.conn, NotificationsBell, session: %{"user_uuid" => s.anna.uuid})

      assert html =~ "cursor-default"
      assert bell |> element("button[phx-value-uuid='#{row.uuid}']") |> render_click() =~ "News"

      switched = post(s.conn, open(n))
      assert redirected_to(switched) == Routes.path("/admin")
      assert acting_as(switched) == s.oak.uuid
    end

    test "the bell and the inbox", s do
      n = notification(s.anna, s.oak)
      [row] = Notifications.recent_for_user(s.anna.uuid, 5)

      {:ok, bell, _} =
        live_isolated(s.conn, NotificationsBell, session: %{"user_uuid" => s.anna.uuid})

      bell |> element("button[phx-value-uuid='#{row.uuid}']") |> render_click()
      assert_redirect(bell, open(n))

      {:ok, _} = Roles.assign_role(s.anna, "Admin")
      {:ok, inbox, _} = live(s.conn, Routes.path("/admin/notifications"))

      # Not the bell's own row, in the same page.
      inbox
      |> element("button.leading-snug[phx-value-uuid='#{row.uuid}']")
      |> render_click()

      assert_redirect(inbox, open(n))
    end
  end
end
