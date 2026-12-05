defmodule PhoenixKitWeb.Live.Integrations.MyIntegrationFormAwsRegionTest do
  @moduledoc """
  The Amazon SES region select and "Check regions" on the PERSONAL connection
  form, which has its own `save_new` / `save` events and its own render call
  site. Canned AWS answers reach it through the recorder.
  """

  # async: false -- the recorder swaps the global ExAws HTTP client.
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.AWS.SESRegions
  alias PhoenixKit.Integrations
  alias PhoenixKit.Integrations.Providers
  alias PhoenixKit.Test.AwsHttpRecorder
  alias PhoenixKit.Test.HostDebugLog
  alias PhoenixKit.Test.SESCanned
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Utils.Routes

  @new_path Routes.path("/profile/settings/integrations/new")
  @form "form#personal-integration-setup-form"
  @personal_setting "personal_integration_providers"
  @key_id "AKIAEXAMPLE123456789"
  @secret "FakeSecretMustNotLeak-0123456789abcdef"

  setup %{conn: conn} do
    {user, _token} = create_admin_user()

    admin_role = Roles.get_role_by_name("Admin")
    {:ok, _} = Permissions.grant_permission(admin_role.uuid, "integrations")

    # Users are offered a provider only once a site admin ticks it.
    {:ok, _} = Providers.put_personal_enabled(["aws_ses"])

    on_exit(fn ->
      Repo.delete_all(from s in PhoenixKit.Settings.Setting, where: s.key == ^@personal_setting)
      PhoenixKit.Cache.invalidate(:settings, @personal_setting)
    end)

    %{conn: log_in_user(conn, user), user: user}
  end

  defp scenarios(map, default \\ :sandbox) do
    AwsHttpRecorder.install(fn request ->
      SESCanned.answer(request, fn region -> Map.get(map, region, default) end)
    end)
  end

  defp owner(user), do: {:user, user.uuid}

  defp seed(user, region) do
    {:ok, %{uuid: uuid}} =
      Integrations.add_connection("aws_ses", "my ses", user.uuid, owner: owner(user))

    {:ok, _} =
      Integrations.save_setup(
        uuid,
        %{"access_key" => @key_id, "secret_key" => @secret, "aws_region" => region},
        user.uuid,
        owner: owner(user)
      )

    uuid
  end

  defp saved(user, uuid) do
    {:ok, row} = Integrations.get_integration_by_uuid(uuid, owner(user))
    row
  end

  defp open_new(conn) do
    {:ok, view, _html} = live(conn, @new_path <> "?provider=aws_ses")
    view
  end

  defp open_edit(conn, uuid) do
    {:ok, view, _html} = live(conn, Routes.path("/profile/settings/integrations/#{uuid}"))
    view
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp probe_params(overrides \\ %{}) do
    Map.merge(
      %{
        "_intent" => "probe_regions",
        "name" => "typed name",
        "access_key" => @key_id,
        "secret_key" => @secret,
        "aws_region" => ""
      },
      overrides
    )
  end

  defp count_requests(count \\ 0) do
    receive do
      {:aws_http, _method, _url, _headers, _body} -> count_requests(count + 1)
    after
      0 -> count
    end
  end

  test "the region is a required select with the SES regions", %{conn: conn} do
    view = open_new(conn)

    assert has_element?(
             view,
             ~s(select#field-aws_region[required][phx-change="aws_region_changed"] option[value=""][selected])
           )

    for region <- SESRegions.codes() do
      assert has_element?(view, ~s(select#field-aws_region option[value="#{region}"]))
    end

    assert has_element?(view, ~s(button#aws-ses-check-regions[name="_intent"][formnovalidate]))
  end

  test "the credential fieldsets are ignored on re-render, with ids of the mode and connection",
       %{conn: conn, user: user} do
    ids = fn view ->
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s([phx-update="ignore"][id^="aws-ses-"]))
      |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))
      |> Enum.sort()
    end

    assert ids.(open_new(conn)) == [
             "aws-ses-access_key-new-new-0",
             "aws-ses-name-new-new-0",
             "aws-ses-secret_key-new-new-0"
           ]

    uuid = seed(user, "eu-central-1")

    assert ids.(open_edit(conn, uuid)) == [
             "aws-ses-access_key-edit-#{uuid}-0",
             "aws-ses-name-edit-#{uuid}-0",
             "aws-ses-secret_key-edit-#{uuid}-0"
           ]
  end

  test "a successful save renews the fieldsets; Check regions does not", %{conn: conn, user: user} do
    scenarios(%{})
    uuid = seed(user, "eu-central-1")
    view = open_edit(conn, uuid)

    ids = fn ->
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s([phx-update="ignore"][id^="aws-ses-"]))
      |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))
      |> Enum.sort()
    end

    before = ids.()
    view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
    render_async(view, 5_000)
    assert ids.() == before

    view
    |> element(@form)
    |> render_submit(%{
      "name" => "my ses",
      "access_key" => @key_id,
      "secret_key" => "a-new-typed-secret",
      "aws_region" => "eu-central-1"
    })

    assert ids.() == [
             "aws-ses-access_key-edit-#{uuid}-1",
             "aws-ses-name-edit-#{uuid}-1",
             "aws-ses-secret_key-edit-#{uuid}-1"
           ]

    refute render(view) =~ "a-new-typed-secret"
    assert has_element?(view, ~s(input[name="secret_key"][value=""]))
  end

  test "the Connection Name is ignored too: wrapper id of mode, connection and generation",
       %{conn: conn, user: user} do
    view = open_new(conn)

    assert has_element?(
             view,
             ~s(div#aws-ses-name-new-new-0[phx-update="ignore"] input#field-name[name="name"])
           )

    scenarios(%{})
    uuid = seed(user, "eu-central-1")
    view = open_edit(conn, uuid)
    assert has_element?(view, ~s(div#aws-ses-name-edit-#{uuid}-0[phx-update="ignore"]))

    view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
    render_async(view, 5_000)
    assert has_element?(view, ~s(div#aws-ses-name-edit-#{uuid}-0))

    view
    |> element(@form)
    |> render_submit(%{
      "name" => "renamed",
      "access_key" => @key_id,
      "secret_key" => "",
      "aws_region" => "eu-central-1"
    })

    assert saved(user, uuid).name == "renamed"
    assert has_element?(view, ~s(div#aws-ses-name-edit-#{uuid}-1[phx-update="ignore"]))
  end

  test "Create refuses a region that is empty, unknown or malformed; the saved one survives Save",
       %{conn: conn, user: user} do
    view = open_new(conn)
    before = length(Integrations.list_connections("aws_ses", owner: owner(user)))

    for {bad, message} <- [
          {"", "Choose a region."},
          {"mars-north-1", "That is not an Amazon SES region. Choose one from the list."},
          {"x.evil.com:8443#", "That is not an Amazon SES region. Choose one from the list."}
        ] do
      html =
        render_submit(
          element(view, @form),
          %{
            "name" => "hand made",
            "access_key" => @key_id,
            "secret_key" => @secret,
            "aws_region" => bad
          }
        )

      assert html =~ message
      assert length(Integrations.list_connections("aws_ses", owner: owner(user))) == before
    end

    scenarios(%{})
    legacy = seed(user, "us-gov-west-1")
    edit = open_edit(conn, legacy)

    edit
    |> element(@form)
    |> render_submit(%{
      "name" => "legacy renamed",
      "access_key" => @key_id,
      "secret_key" => "",
      "aws_region" => "us-gov-west-1"
    })

    assert saved(user, legacy).name == "legacy renamed"

    edit
    |> element(@form)
    |> render_submit(%{
      "name" => "should not rename",
      "access_key" => @key_id,
      "secret_key" => "",
      "aws_region" => "mars-north-1"
    })

    assert saved(user, legacy).name == "legacy renamed"
    assert saved(user, legacy).data["aws_region"] == "us-gov-west-1"
  end

  test "choosing a region moves the policies and keeps nothing else", %{conn: conn} do
    view = open_new(conn)

    html =
      view
      |> element("select#field-aws_region")
      |> render_change(%{"aws_region" => "eu-north-1", "secret_key" => @secret})

    assert assigns(view).aws_region == "eu-north-1"
    assert assigns(view).form_values == %{}
    refute html =~ @secret

    view |> element("select#field-aws_region") |> render_change(%{"aws_region" => "no good"})
    assert assigns(view).aws_region == "eu-north-1"
  end

  describe "Check regions on a new connection" do
    test "shows the statuses and creates nothing", %{conn: conn, user: user} do
      scenarios(%{"eu-west-3" => :production, "ap-east-2" => :not_enabled})

      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)

      assert has_element?(view, "#aws-region-row-eu-west-3", "Production")
      assert has_element?(view, "#aws-region-row-ap-east-2", "Not enabled")
      assert has_element?(view, "#aws-region-row-us-east-1", "Sandbox")

      # The one production region with a verified domain is chosen.
      assert assigns(view).aws_region == "eu-west-3"
      assert has_element?(view, "#aws-ses-region-check-auto", "eu-west-3")

      assert Integrations.list_connections("aws_ses", owner: owner(user)) == []
    end

    test "a blank secret has nothing saved to fall back on", %{conn: conn} do
      scenarios(%{})
      view = open_new(conn)

      view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))

      assert has_element?(view, "#aws-ses-region-check-error", "secret access key")
      assert count_requests() == 0
    end

    test "a Test on /new does not keep the typed secret in the LiveView state", %{
      conn: conn,
      user: user
    } do
      scenarios(%{})
      view = open_new(conn)

      view
      |> element(@form)
      |> render_submit(
        probe_params(%{"_intent" => "test", "name" => "", "aws_region" => "eu-central-1"})
      )

      assert Integrations.list_connections("aws_ses", owner: owner(user)) == []

      refute inspect(:sys.get_state(view.pid), limit: :infinity, printable_limit: :infinity) =~
               @secret

      refute Map.has_key?(assigns(view).form_values, "secret_key")
      assert assigns(view).form_values["access_key"] == @key_id
    end

    test "neither the log, the page nor the state holds the secret", %{conn: conn} do
      scenarios(%{"ap-east-2" => :server_error})
      view = open_new(conn)

      log =
        HostDebugLog.capture(fn ->
          view |> element(@form) |> render_submit(probe_params())
          render_async(view, 5_000)
        end)

      # The submit was logged with its parameters, the secret filtered.
      assert log =~ ~s("_intent" => "probe_regions")
      assert log =~ ~s("secret_key" => "[FILTERED]")
      refute log =~ @secret
      refute render(view) =~ @secret

      refute inspect(:sys.get_state(view.pid), limit: :infinity, printable_limit: :infinity) =~
               @secret
    end
  end

  describe "Check regions on a saved connection" do
    test "never saves or renames", %{conn: conn, user: user} do
      scenarios(%{})
      uuid = seed(user, "eu-central-1")
      before = saved(user, uuid)
      view = open_edit(conn, uuid)

      view
      |> element(@form)
      |> render_submit(
        probe_params(%{
          "name" => "another name",
          "secret_key" => "",
          "aws_region" => "eu-north-1"
        })
      )

      render_async(view, 5_000)

      after_probe = saved(user, uuid)
      assert after_probe.name == before.name
      assert after_probe.data == before.data
      assert has_element?(view, "#aws-ses-region-check-table")
    end

    test "a blank secret is the saved one only for the saved key ID", %{conn: conn, user: user} do
      scenarios(%{})
      view = open_edit(conn, seed(user, "eu-central-1"))

      view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
      render_async(view, 5_000)
      assert has_element?(view, "#aws-ses-region-check-table")
      assert count_requests() > 1

      :sys.replace_state(view.pid, fn state ->
        put_in(state.socket.assigns.region_probe_ready_at, nil)
      end)

      view
      |> element(@form)
      |> render_submit(
        probe_params(%{"secret_key" => "", "access_key" => "AKIAOTHEROTHEROTHER12"})
      )

      assert has_element?(view, "#aws-ses-region-check-error", "type the secret too")
      assert count_requests() == 0
    end

    test "a saved region the list lacks survives a rename-only save", %{conn: conn, user: user} do
      scenarios(%{})
      uuid = seed(user, "us-gov-west-1")
      view = open_edit(conn, uuid)

      assert has_element?(
               view,
               ~s(select#field-aws_region option[value="us-gov-west-1"][selected]),
               "us-gov-west-1 (saved)"
             )

      view
      |> element(@form)
      |> render_submit(%{
        "name" => "renamed",
        "access_key" => @key_id,
        "secret_key" => "",
        "aws_region" => "us-gov-west-1"
      })

      row = saved(user, uuid)
      assert row.name == "renamed"
      assert row.data["aws_region"] == "us-gov-west-1"
    end

    test "inside the cooldown it only says so", %{conn: conn, user: user} do
      scenarios(%{})
      view = open_edit(conn, seed(user, "eu-central-1"))

      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)
      assert count_requests() > 0

      view |> element(@form) |> render_submit(probe_params())
      assert has_element?(view, "#aws-ses-region-check-cooldown")
      assert count_requests() == 0
    end
  end
end
