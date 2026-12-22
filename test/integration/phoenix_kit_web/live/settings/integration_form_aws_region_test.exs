defmodule PhoenixKitWeb.Live.Settings.IntegrationFormAwsRegionTest do
  @moduledoc """
  The Amazon SES region select and the "Check regions" button on the website-wide
  connection form. Canned AWS answers reach the form through the recorder: no
  request leaves the node.
  """

  # async: false -- the recorder swaps the global ExAws HTTP client.
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.AWS.SESRegions
  alias PhoenixKit.Integrations
  alias PhoenixKit.Test.AwsHttpRecorder
  alias PhoenixKit.Test.HostDebugLog
  alias PhoenixKit.Test.SESCanned
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Utils.Routes

  @new_path Routes.path("/admin/settings/integrations/new")
  @form ~s(form[phx-submit="save_form"])
  @key_id "AKIAEXAMPLE123456789"
  @secret "FakeSecretMustNotLeak-0123456789abcdef"

  setup %{conn: conn} do
    {user, _token} = create_admin_user()

    admin_role = Roles.get_role_by_name("Admin")
    {:ok, _} = Permissions.grant_permission(admin_role.uuid, "integrations_system")

    %{conn: log_in_user(conn, user)}
  end

  defp scenarios(map, default \\ :sandbox) do
    AwsHttpRecorder.install(fn request ->
      SESCanned.answer(request, fn region -> Map.get(map, region, default) end)
    end)
  end

  defp seed(region, secret \\ @secret, key_id \\ @key_id) do
    {:ok, %{uuid: uuid}} = Integrations.add_connection("aws_ses", "prod ses")

    {:ok, _} =
      Integrations.save_setup(uuid, %{
        "access_key" => key_id,
        "secret_key" => secret,
        "aws_region" => region
      })

    uuid
  end

  defp saved(uuid) do
    {:ok, row} = Integrations.get_integration_by_uuid(uuid, :system)
    row
  end

  defp open_new(conn) do
    {:ok, view, _html} = live(conn, @new_path)
    view |> element(~s(button[phx-value-provider="aws_ses"])) |> render_click()
    view
  end

  defp open_edit(conn, uuid) do
    {:ok, view, _html} = live(conn, Routes.path("/admin/settings/integrations/#{uuid}"))
    view
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp option_values(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("select#field-aws_region option")
    |> Enum.flat_map(&LazyHTML.attribute(&1, "value"))
  end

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

  describe "the region field" do
    test "is a required select that starts on an empty prompt, never a guess", %{conn: conn} do
      view = open_new(conn)

      assert has_element?(
               view,
               ~s(select#field-aws_region[name="aws_region"][required][phx-change="aws_region_changed"])
             )

      assert has_element?(view, ~s(select#field-aws_region option[value=""][selected]))
      refute has_element?(view, ~s(input[name="aws_region"]))

      # The prompt, then every SES region, in the documented order.
      assert option_values(view) == [""] ++ SESRegions.codes()
    end

    test "the Check regions button works with the region still empty; Create does not", %{
      conn: conn
    } do
      view = open_new(conn)

      assert has_element?(view, ~s(button#aws-ses-check-regions[name="_intent"][formnovalidate]))
      # Create keeps the browser's own required-field check.
      assert has_element?(
               view,
               ~s{button[type="submit"]:not([name]):not([formnovalidate])},
               "Create Connection"
             )
    end

    test "a saved region the list lacks stays selectable as '(saved)', and a rename keeps it", %{
      conn: conn
    } do
      scenarios(%{})
      uuid = seed("us-gov-west-1")
      view = open_edit(conn, uuid)

      assert has_element?(
               view,
               ~s(select#field-aws_region option[value="us-gov-west-1"][selected]),
               "us-gov-west-1 (saved)"
             )

      view
      |> element(@form)
      |> render_submit(%{
        "name" => "renamed ses",
        "access_key" => @key_id,
        "secret_key" => "",
        "aws_region" => "us-gov-west-1"
      })

      row = saved(uuid)
      assert row.name == "renamed ses"
      assert row.data["aws_region"] == "us-gov-west-1"
      assert row.data["secret_key"] == @secret
    end

    test "a saved region the list has is selected, with no '(saved)' option", %{conn: conn} do
      view = open_edit(conn, seed("eu-central-2"))

      assert has_element?(
               view,
               ~s(select#field-aws_region option[value="eu-central-2"][selected])
             )

      refute has_element?(view, "select#field-aws_region option", "(saved)")
    end
  end

  describe "the typed key and secret survive the form's re-renders" do
    # LiveView patches every non-focused input back to what the server rendered,
    # and the typed key must not be rendered back. `phx-update="ignore"` keeps the
    # browser's text; whether it does is the browser's to show (checked on the
    # stand), what is pinned here is the markup that asks for it.
    defp ignored_ids(view) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s([phx-update="ignore"][id^="aws-ses-"]))
      |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))
      # The temporary admin key form is its own form, with its own wrappers.
      |> Enum.reject(&String.starts_with?(&1, "aws-ses-provision-"))
      |> Enum.sort()
    end

    test "the two credential fieldsets are ignored, with ids of the mode and connection", %{
      conn: conn
    } do
      view = open_new(conn)

      assert ignored_ids(view) == [
               "aws-ses-access_key-new-new-0",
               "aws-ses-name-new-new-0",
               "aws-ses-secret_key-new-new-0"
             ]

      assert has_element?(
               view,
               ~s(fieldset#aws-ses-access_key-new-new-0 input[name="access_key"])
             )

      assert has_element?(
               view,
               ~s(fieldset#aws-ses-secret_key-new-new-0 input[name="secret_key"])
             )

      # The region is re-rendered normally: its choice comes from the server.
      refute has_element?(view, ~s(fieldset[phx-update="ignore"] select))

      uuid = seed("eu-central-1")
      edit = open_edit(conn, uuid)

      assert ignored_ids(edit) == [
               "aws-ses-access_key-edit-#{uuid}-0",
               "aws-ses-name-edit-#{uuid}-0",
               "aws-ses-secret_key-edit-#{uuid}-0"
             ]

      other = open_edit(conn, seed("eu-north-1"))
      assert ignored_ids(other) != ignored_ids(edit)
    end

    test "Create moves the page to the saved connection, and the fieldsets become new elements",
         %{conn: conn} do
      scenarios(%{})
      view = open_new(conn)

      assert ignored_ids(view) == [
               "aws-ses-access_key-new-new-0",
               "aws-ses-name-new-new-0",
               "aws-ses-secret_key-new-new-0"
             ]

      view
      |> element(@form)
      |> render_submit(%{
        "name" => "created",
        "access_key" => @key_id,
        "secret_key" => @secret,
        "aws_region" => "eu-west-1"
      })

      # Create patches the same LiveView to the edit URL.
      assert_patch(view)
      uuid = assigns(view).uuid
      assert is_binary(uuid)

      assert ignored_ids(view) == [
               "aws-ses-access_key-edit-#{uuid}-0",
               "aws-ses-name-edit-#{uuid}-0",
               "aws-ses-secret_key-edit-#{uuid}-0"
             ]

      # The saved secret is masked again, not echoed.
      refute render(view) =~ @secret
      assert render(view) =~ "A secret is already configured"
    end

    test "a successful save renders the fieldsets anew, so a typed secret gives way to the placeholder",
         %{conn: conn} do
      scenarios(%{})
      uuid = seed("eu-central-1")
      view = open_edit(conn, uuid)
      before = ignored_ids(view)

      view
      |> element(@form)
      |> render_submit(%{
        "name" => "prod ses",
        "access_key" => @key_id,
        "secret_key" => "a-new-typed-secret",
        "aws_region" => "eu-central-1"
      })

      assert saved(uuid).data["secret_key"] == "a-new-typed-secret"

      assert ignored_ids(view) == [
               "aws-ses-access_key-edit-#{uuid}-1",
               "aws-ses-name-edit-#{uuid}-1",
               "aws-ses-secret_key-edit-#{uuid}-1"
             ]

      assert ignored_ids(view) != before

      html = render(view)
      refute html =~ "a-new-typed-secret"

      assert has_element?(
               view,
               ~s(fieldset#aws-ses-secret_key-edit-#{uuid}-1 input[name="secret_key"][value=""][placeholder^="A secret is already configured"])
             )
    end

    test "Check regions, a region change, a Test and a failed save keep the fieldsets", %{
      conn: conn
    } do
      scenarios(%{})
      uuid = seed("eu-central-1")
      view = open_edit(conn, uuid)
      before = ignored_ids(view)

      view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
      render_async(view, 5_000)
      assert ignored_ids(view) == before

      view |> element("select#field-aws_region") |> render_change(%{"aws_region" => "eu-north-1"})
      assert ignored_ids(view) == before

      view
      |> element(@form)
      |> render_submit(%{
        "_intent" => "probe_regions",
        "access_key" => "",
        "secret_key" => ""
      })

      assert ignored_ids(view) == before

      # A save that fails (no name) keeps what was typed, so does not renew them.
      view
      |> element(@form)
      |> render_submit(%{
        "name" => " ",
        "access_key" => @key_id,
        "secret_key" => "typed-but-refused",
        "aws_region" => "eu-central-1"
      })

      assert assigns(view).error
      assert ignored_ids(view) == before
      assert saved(uuid).data["secret_key"] == @secret
    end

    test "a failed Create keeps no typed secret in the form's state", %{conn: conn} do
      view = open_new(conn)

      view
      |> element(@form)
      |> render_submit(%{
        "name" => " ",
        "access_key" => @key_id,
        "secret_key" => @secret,
        "aws_region" => "eu-central-1"
      })

      assert has_element?(view, "div.alert-error")
      assert assigns(view).uuid == nil

      refute inspect(:sys.get_state(view.pid), limit: :infinity, printable_limit: :infinity) =~
               @secret

      # What else was typed is still kept, for the page that patches back.
      assert assigns(view).form_values["access_key"] == @key_id
    end

    # `render/1` honours `phx-update="ignore"`, so it cannot see a secret echoed
    # into the key fieldsets: the state is what is asserted.
    test "a Test on /new does not keep the typed secret in the LiveView state", %{conn: conn} do
      scenarios(%{})
      view = open_new(conn)

      view
      |> element(@form)
      |> render_submit(
        probe_params(%{"_intent" => "test", "name" => "", "aws_region" => "eu-central-1"})
      )

      assert count_requests() > 0
      assert assigns(view).uuid == nil

      refute inspect(:sys.get_state(view.pid), limit: :infinity, printable_limit: :infinity) =~
               @secret

      refute Map.has_key?(assigns(view).form_values, "secret_key")
      assert assigns(view).form_values["access_key"] == @key_id
    end

    test "other providers' fields are not ignored", %{conn: conn} do
      {:ok, view, _html} = live(conn, @new_path)
      view |> element(~s(button[phx-value-provider="smtp"])) |> render_click()

      assert ignored_ids(view) == []
    end

    test "a Test with a blank key shows its error outside the ignored fieldsets", %{conn: conn} do
      view = open_new(conn)

      html =
        view
        |> element(@form)
        |> render_submit(%{
          "_intent" => "test",
          "name" => "",
          "access_key" => "",
          "secret_key" => "",
          "aws_region" => "eu-west-1"
        })

      assert html =~ "Test failed"
      assert has_element?(view, "div.alert-error", "Incomplete credentials")
      refute has_element?(view, ~s(fieldset[phx-update="ignore"] .alert))
      # The browser's own required-field check still guards Save.
      assert has_element?(
               view,
               ~s(fieldset#aws-ses-access_key-new-new-0 input[name="access_key"][required])
             )

      assert has_element?(
               view,
               ~s(fieldset#aws-ses-secret_key-new-new-0 input[name="secret_key"][required])
             )
    end
  end

  describe "the Connection Name is ignored too, so a rename is not reverted by a re-render" do
    test "the name input sits in the ignored wrapper; other providers have none", %{conn: conn} do
      view = open_new(conn)

      assert has_element?(
               view,
               ~s(div#aws-ses-name-new-new-0[phx-update="ignore"] input#field-name[name="name"])
             )

      {:ok, smtp, _html} = live(conn, @new_path)
      smtp |> element(~s(button[phx-value-provider="smtp"])) |> render_click()
      refute has_element?(smtp, ~s(div[id^="aws-ses-name"]))
      assert has_element?(smtp, "input#field-name")
    end

    test "a save renews the name wrapper; Check regions and a region change do not", %{
      conn: conn
    } do
      scenarios(%{})
      uuid = seed("eu-central-1")
      view = open_edit(conn, uuid)
      assert has_element?(view, ~s(div#aws-ses-name-edit-#{uuid}-0[phx-update="ignore"]))

      view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
      render_async(view, 5_000)
      view |> element("select#field-aws_region") |> render_change(%{"aws_region" => "eu-north-1"})
      assert has_element?(view, ~s(div#aws-ses-name-edit-#{uuid}-0))

      view
      |> element(@form)
      |> render_submit(%{
        "name" => "renamed ses",
        "access_key" => @key_id,
        "secret_key" => "",
        "aws_region" => "eu-north-1"
      })

      assert saved(uuid).name == "renamed ses"
      assert has_element?(view, ~s(div#aws-ses-name-edit-#{uuid}-1[phx-update="ignore"]))
      refute has_element?(view, ~s(div#aws-ses-name-edit-#{uuid}-0))
    end
  end

  describe "a save is held to a region of the list" do
    defp connection_count, do: length(Integrations.list_connections("aws_ses"))

    test "Create refuses an empty, unknown or malformed region and saves nothing", %{conn: conn} do
      view = open_new(conn)
      before = connection_count()

      for bad <- ["", "  ", "mars-north-1", "us-gov-west-1", "x.evil.com:8443#", nil] do
        params = %{"name" => "hand made", "access_key" => @key_id, "secret_key" => @secret}
        params = if bad, do: Map.put(params, "aws_region", bad), else: params

        view |> element(@form) |> render_submit(params)

        assert has_element?(view, "div.alert-error")
        refute has_element?(view, ~s([phx-update="ignore"] .alert))
        assert assigns(view).uuid == nil
        assert connection_count() == before
      end
    end

    test "Create accepts a region of the list", %{conn: conn} do
      scenarios(%{})
      view = open_new(conn)

      view
      |> element(@form)
      |> render_submit(%{
        "name" => "listed",
        "access_key" => @key_id,
        "secret_key" => @secret,
        "aws_region" => "ap-southeast-5"
      })

      assert is_binary(assigns(view).uuid)
      assert saved(assigns(view).uuid).data["aws_region"] == "ap-southeast-5"
    end

    # The list is as old as the release: a host on GovCloud, or in a region AWS
    # opened since, names it in its config and creates the connection.
    test "Create accepts a region the host added to the list, and offers it", %{conn: conn} do
      Application.put_env(:phoenix_kit, :ses_extra_regions, [
        {"us-gov-west-1", "AWS GovCloud (US-West)"}
      ])

      on_exit(fn -> Application.delete_env(:phoenix_kit, :ses_extra_regions) end)

      scenarios(%{})
      view = open_new(conn)

      assert has_element?(view, ~s(select#field-aws_region option[value="us-gov-west-1"]))

      view
      |> element(@form)
      |> render_submit(%{
        "name" => "govcloud",
        "access_key" => @key_id,
        "secret_key" => @secret,
        "aws_region" => "us-gov-west-1"
      })

      assert is_binary(assigns(view).uuid)
      assert saved(assigns(view).uuid).data["aws_region"] == "us-gov-west-1"
    end

    test "Save refuses an unknown region, with no rename either; the saved region survives a rename",
         %{conn: conn} do
      scenarios(%{})
      uuid = seed("eu-central-1")
      view = open_edit(conn, uuid)

      view
      |> element(@form)
      |> render_submit(%{
        "name" => "should not rename",
        "access_key" => @key_id,
        "secret_key" => "",
        "aws_region" => "mars-north-1"
      })

      assert has_element?(view, "div.alert-error")
      row = saved(uuid)
      assert row.name == "prod ses"
      assert row.data["aws_region"] == "eu-central-1"

      legacy = seed("us-gov-west-1")
      view = open_edit(conn, legacy)

      view
      |> element(@form)
      |> render_submit(%{
        "name" => "legacy renamed",
        "access_key" => @key_id,
        "secret_key" => "",
        "aws_region" => "us-gov-west-1"
      })

      refute has_element?(view, "div.alert-error")
      assert saved(legacy).name == "legacy renamed"
      assert saved(legacy).data["aws_region"] == "us-gov-west-1"

      # Another region than the saved and the listed ones is refused even then.
      view
      |> element(@form)
      |> render_submit(%{
        "name" => "legacy renamed again",
        "access_key" => @key_id,
        "secret_key" => "",
        "aws_region" => "us-gov-east-1"
      })

      assert has_element?(view, "div.alert-error")
      assert saved(legacy).name == "legacy renamed"
    end
  end

  describe "Test connection on a saved connection" do
    # In the edit form the button saves (and then tests), so it is held to the
    # region guard like Save. Only the dry run on /new is exempt.
    test "with an unknown region is refused and the saved region stays", %{conn: conn} do
      scenarios(%{})
      uuid = seed("eu-central-1")
      view = open_edit(conn, uuid)

      view
      |> element(@form)
      |> render_submit(%{
        "_intent" => "test",
        "name" => "prod ses",
        "access_key" => @key_id,
        "secret_key" => "",
        "aws_region" => "not-a-region-1"
      })

      assert has_element?(view, "div.alert-error", "not an Amazon SES region")
      assert saved(uuid).data["aws_region"] == "eu-central-1"
    end
  end

  describe "aws_region_changed" do
    test "reads only the region: the policies follow it, nothing else is kept", %{conn: conn} do
      view = open_new(conn)

      log =
        HostDebugLog.capture(fn ->
          view
          |> element("select#field-aws_region")
          |> render_change(%{
            "aws_region" => "eu-north-1",
            "access_key" => @key_id,
            "secret_key" => @secret,
            "name" => "typed name"
          })
        end)

      html = render(view)
      assert log =~ "aws_region_changed"
      assert log =~ ~s("secret_key" => "[FILTERED]")
      refute log =~ @secret

      refute inspect(:sys.get_state(view.pid), limit: :infinity, printable_limit: :infinity) =~
               @secret

      assert assigns(view).aws_region == "eu-north-1"
      assert assigns(view).form_values == %{}
      assert assigns(view).new_name == ""
      refute html =~ @secret
      refute html =~ @key_id
      assert has_element?(view, "#aws-ses-policy-setup-json", "arn:aws:sqs:eu-north-1:")
      assert has_element?(view, ~s(select#field-aws_region option[value="eu-north-1"][selected]))
    end

    test "a malformed region is refused and the choice stays", %{conn: conn} do
      view = open_new(conn)
      view |> element("select#field-aws_region") |> render_change(%{"aws_region" => "eu-west-1"})

      for bad <- ["x.evil.com:8443#", "EU-WEST-1", "eu west 1", "../../etc", 5] do
        view |> element("select#field-aws_region") |> render_change(%{"aws_region" => bad})
        assert assigns(view).aws_region == "eu-west-1"
      end
    end

    test "a region padded with blanks is taken trimmed", %{conn: conn} do
      view = open_new(conn)

      view
      |> element("select#field-aws_region")
      |> render_change(%{"aws_region" => "  eu-west-1\n"})

      assert assigns(view).aws_region == "eu-west-1"
    end

    test "choosing the prompt again empties the choice; an event without a region changes nothing",
         %{conn: conn} do
      view = open_new(conn)
      view |> element("select#field-aws_region") |> render_change(%{"aws_region" => "eu-west-1"})

      render_hook(view, "aws_region_changed", %{"other" => "x"})
      assert assigns(view).aws_region == "eu-west-1"

      view
      |> element("select#field-aws_region")
      |> render_change(%{"aws_region" => "", "secret_key" => @secret, "name" => "typed"})

      assert assigns(view).aws_region == ""
      assert assigns(view).form_values == %{}
      assert assigns(view).new_name == ""
    end
  end

  describe "Check regions on a new connection" do
    test "shows each region's status and saves nothing", %{conn: conn} do
      scenarios(%{
        "eu-central-1" => :production,
        "eu-north-1" => :paused,
        "ap-east-2" => :not_enabled,
        "af-south-1" => :denied,
        "me-south-1" => :server_error,
        "sa-east-1" => :old_policy_production
      })

      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      html = render_async(view, 5_000)

      assert has_element?(view, "#aws-region-row-eu-central-1", "Production")
      assert has_element?(view, "#aws-region-row-eu-central-1", "example.com")
      assert has_element?(view, "#aws-region-row-eu-central-1", "50,000/day, 14/s")
      assert has_element?(view, "#aws-region-row-eu-north-1", "Paused")
      assert has_element?(view, "#aws-region-row-eu-north-1 a[href*=\"eu-north-1.console.aws\"]")
      assert has_element?(view, "#aws-region-row-ap-east-2", "Not enabled")
      assert has_element?(view, "#aws-region-row-ap-east-2", "seconds old")
      assert has_element?(view, "#aws-region-row-af-south-1", "Access denied")
      assert has_element?(view, "#aws-region-row-me-south-1", "No answer")
      assert has_element?(view, "#aws-region-row-sa-east-1", "Production (probably)")
      assert has_element?(view, "#aws-ses-region-check-inexact")

      sandbox =
        ~s(#aws-region-row-us-east-1 a[href="https://us-east-1.console.aws.amazon.com/ses/home?region=us-east-1#/account"])

      assert has_element?(view, "#aws-region-row-us-east-1", "Sandbox")
      assert has_element?(view, sandbox, "Request production access")

      refute html =~ @secret

      # Nothing was created, renamed or saved, and the typed name is not a row.
      assert Integrations.list_connections("aws_ses") == []
      assert assigns(view).uuid == nil
    end

    test "production regions come first in the select once a check has run", %{conn: conn} do
      scenarios(%{"sa-east-1" => :production, "ap-south-1" => :production})

      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)

      assert ["", "ap-south-1", "sa-east-1" | rest] = option_values(view)
      assert rest == Enum.reject(SESRegions.codes(), &(&1 in ["ap-south-1", "sa-east-1"]))

      assert has_element?(
               view,
               ~s(select#field-aws_region option[value="sa-east-1"]),
               "South America (São Paulo) · Production · example.com, me@example.net"
             )
    end

    test "the one production region with a verified domain is chosen, and it says so", %{
      conn: conn
    } do
      scenarios(%{"eu-west-3" => :production})

      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)

      assert assigns(view).aws_region == "eu-west-3"
      assert has_element?(view, ~s(select#field-aws_region option[value="eu-west-3"][selected]))
      assert has_element?(view, "#aws-ses-region-check-auto", "eu-west-3")
    end

    test "a lone production region with no verified identity is not chosen", %{conn: conn} do
      scenarios(%{"eu-west-3" => :production_no_identities})

      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)

      assert has_element?(view, "#aws-ses-region-check-table")
      assert assigns(view).aws_region == ""
      refute has_element?(view, "#aws-ses-region-check-auto")
    end

    test "a list of identities cut at the page limit says so; a whole one does not", %{conn: conn} do
      scenarios(%{"eu-west-3" => :production_many_identities})

      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)

      assert has_element?(view, "#aws-ses-region-check-truncated", "first 5000")

      scenarios(%{"eu-west-3" => :production})
      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)

      assert has_element?(view, "#aws-ses-region-check-table")
      refute has_element?(view, "#aws-ses-region-check-truncated")
    end

    test "only the first domains and their count are kept in the form's state", %{conn: conn} do
      scenarios(%{"eu-west-3" => :production_six_domains})

      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)

      account =
        Enum.find_value(assigns(view).region_probe.results, fn
          %{region: "eu-west-3", account: account} -> account
          _other -> nil
        end)

      assert account.verified == ["d1.example.com", "d2.example.com", "d3.example.com"]
      assert account.verified_count == 6

      # The row reads as it did with the whole list, and the one region with a
      # verified domain is still chosen.
      assert has_element?(
               view,
               ~s(select#field-aws_region option[value="eu-west-3"]),
               "d1.example.com, d2.example.com, d3.example.com +3 more"
             )

      assert assigns(view).aws_region == "eu-west-3"
    end

    test "nothing is chosen when several regions qualify, or when one was chosen already", %{
      conn: conn
    } do
      scenarios(%{"eu-west-3" => :production, "eu-west-2" => :production})
      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)
      assert assigns(view).aws_region == ""
      refute has_element?(view, "#aws-ses-region-check-auto")

      scenarios(%{"eu-west-3" => :production})
      view = open_new(conn)
      view |> element("select#field-aws_region") |> render_change(%{"aws_region" => "us-east-2"})
      view |> element(@form) |> render_submit(probe_params(%{"aws_region" => "us-east-2"}))
      render_async(view, 5_000)
      assert assigns(view).aws_region == "us-east-2"
    end

    test "a key AWS rejects is said so, with one call", %{conn: conn} do
      AwsHttpRecorder.install(fn _request ->
        {403,
         "<ErrorResponse><Error><Type>Sender</Type><Code>InvalidClientTokenId</Code><Message>x</Message></Error></ErrorResponse>"}
      end)

      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)

      assert has_element?(view, "#aws-ses-region-check-error", "does not accept this key")
      refute has_element?(view, "#aws-ses-region-check-table")
      assert count_requests() == 1
      # A rejected key cost one call, so it does not start the cooldown.
      assert assigns(view).region_probe_ready_at == nil
    end

    test "a blank key ID or secret asks for it and calls nothing", %{conn: conn} do
      scenarios(%{})
      view = open_new(conn)

      view |> element(@form) |> render_submit(probe_params(%{"access_key" => " "}))
      assert has_element?(view, "#aws-ses-region-check-error", "access key ID")

      view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
      assert has_element?(view, "#aws-ses-region-check-error", "secret access key")

      assert count_requests() == 0
    end

    test "neither the log, the page nor the form's state holds the secret", %{conn: conn} do
      scenarios(%{"eu-west-3" => :production, "ap-east-2" => :server_error})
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
    test "never saves or renames, whatever the form holds", %{conn: conn} do
      scenarios(%{})
      uuid = seed("eu-central-1")
      before = saved(uuid)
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

      after_probe = saved(uuid)
      assert after_probe.name == before.name
      assert after_probe.data == before.data
      assert count_requests() > 0
      assert length(Integrations.list_connections("aws_ses")) == 1
    end

    test "a blank secret is the saved one while the key ID is the saved one", %{conn: conn} do
      scenarios(%{})
      view = open_edit(conn, seed("eu-central-1"))

      view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
      render_async(view, 5_000)

      assert has_element?(view, "#aws-ses-region-check-table")
      assert count_requests() > 1
      refute render(view) =~ @secret
    end

    test "a different key ID with a blank secret asks to type the secret, and calls nothing", %{
      conn: conn
    } do
      scenarios(%{})
      view = open_edit(conn, seed("eu-central-1"))

      html =
        view
        |> element(@form)
        |> render_submit(
          probe_params(%{"secret_key" => "", "access_key" => "AKIAOTHEROTHEROTHER12"})
        )

      assert has_element?(view, "#aws-ses-region-check-error", "type the secret too")
      refute has_element?(view, "#aws-ses-region-check-table")
      assert count_requests() == 0
      refute html =~ @secret
    end

    test "a typed secret wins over the saved one", %{conn: conn} do
      scenarios(%{})
      view = open_edit(conn, seed("eu-central-1"))

      view
      |> element(@form)
      |> render_submit(
        probe_params(%{"secret_key" => "typed-instead", "access_key" => "AKIAOTHEROTHEROTHER12"})
      )

      render_async(view, 5_000)
      assert has_element?(view, "#aws-ses-region-check-table")
    end
  end

  describe "pressing Check regions again" do
    test "while one runs, nothing more starts", %{conn: conn} do
      test_pid = self()

      AwsHttpRecorder.install(fn {_method, url, _headers, _body} = request ->
        if String.contains?(url, "://sts.") do
          send(test_pid, {:held, self()})

          receive do
            :release -> :ok
          end
        end

        SESCanned.answer(request, fn _region -> :sandbox end)
      end)

      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())
      assert_receive {:held, task}, 2_000
      assert assigns(view).region_probing?
      assert has_element?(view, "button#aws-ses-check-regions[disabled]")

      view |> element(@form) |> render_submit(probe_params())
      refute_receive {:held, _other}, 100

      send(task, :release)
      render_async(view, 5_000)
      refute assigns(view).region_probing?

      # One check: one STS call, and one GetAccount per region.
      assert count_requests() == 1 + 2 * 32
    end

    test "inside the 30 seconds after one, it only says so; after them it runs again", %{
      conn: conn
    } do
      scenarios(%{})
      view = open_new(conn)

      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)
      first = count_requests()
      assert first > 0

      view |> element(@form) |> render_submit(probe_params())
      assert has_element?(view, "#aws-ses-region-check-cooldown")
      # The earlier result stays on screen.
      assert has_element?(view, "#aws-ses-region-check-table")
      assert count_requests() == 0

      :sys.replace_state(view.pid, fn state ->
        put_in(
          state.socket.assigns.region_probe_ready_at,
          System.monotonic_time(:millisecond) - 1
        )
      end)

      view |> element(@form) |> render_submit(probe_params())
      render_async(view, 5_000)
      assert count_requests() == first
      refute has_element?(view, "#aws-ses-region-check-cooldown")
    end

    # The cooldown is the page's own: a reload would start another 65 requests
    # at once, and a refused key never set it. The limiter counts per person.
    test "checks are limited per person across pages, a refused key included", %{conn: conn} do
      previous = Application.get_env(:phoenix_kit, PhoenixKit.Users.RateLimiter)
      Application.put_env(:phoenix_kit, PhoenixKit.Users.RateLimiter, aws_region_check_limit: 2)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:phoenix_kit, PhoenixKit.Users.RateLimiter, previous),
          else: Application.delete_env(:phoenix_kit, PhoenixKit.Users.RateLimiter)
      end)

      # AWS refuses the key: one STS call, and no cooldown on the page.
      AwsHttpRecorder.install(fn _request ->
        {403, ~s(<ErrorResponse><Error><Code>InvalidClientTokenId</Code></Error></ErrorResponse>)}
      end)

      for _ <- 1..2 do
        view = open_new(conn)
        view |> element(@form) |> render_submit(probe_params())
        render_async(view, 5_000)
        refute has_element?(view, "#aws-ses-region-check-limit")
      end

      assert count_requests() > 0

      # A fresh page of the same person: refused before anything is sent.
      view = open_new(conn)
      view |> element(@form) |> render_submit(probe_params())

      assert has_element?(view, "#aws-ses-region-check-limit", "Too many checks")
      refute assigns(view).region_probing?
      assert count_requests() == 0
    end

    test "a patch to the same page (handle_params) neither drops a running check nor its cooldown",
         %{conn: conn} do
      test_pid = self()

      AwsHttpRecorder.install(fn {_method, url, _headers, _body} = request ->
        if String.contains?(url, "://sts.") do
          send(test_pid, {:held, self()})

          receive do
            :release -> :ok
          end
        end

        SESCanned.answer(request, fn _region -> :sandbox end)
      end)

      uuid = seed("eu-central-1")
      path = Routes.path("/admin/settings/integrations/#{uuid}")
      view = open_edit(conn, uuid)

      view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
      assert_receive {:held, task}, 2_000
      assert assigns(view).region_probing?

      render_patch(view, path)
      assert assigns(view).region_probing?
      assert has_element?(view, "button#aws-ses-check-regions[disabled]")

      # Still one check: the press after the patch starts nothing.
      view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
      refute_receive {:held, _other}, 100

      send(task, :release)
      render_async(view, 5_000)
      refute assigns(view).region_probing?
      ready_at = assigns(view).region_probe_ready_at
      assert is_integer(ready_at)
      _ = count_requests()

      render_patch(view, path)
      assert assigns(view).region_probe_ready_at == ready_at

      view |> element(@form) |> render_submit(probe_params(%{"secret_key" => ""}))
      assert has_element?(view, "#aws-ses-region-check-cooldown")
      assert count_requests() == 0
    end
  end
end
