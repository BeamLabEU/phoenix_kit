defmodule PhoenixKitWeb.Live.Integrations.MyIntegrationFormSesInstructionsTest do
  @moduledoc """
  The setup instructions of the Amazon SES connection on the PERSONAL form: the
  CloudShell and by-hand tabs, the script with the sending policy (it names no
  regional resource, so it needs no region), and the IAM user name.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Integrations.Providers
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Utils.Routes

  @new_path Routes.path("/profile/settings/integrations/new") <> "?provider=aws_ses"
  @panel "details:has(#aws-ses-cloudshell)"
  @script "#aws-ses-cloudshell-script"
  @name_form "form#aws-ses-user-name-form"
  @personal_setting "personal_integration_providers"

  setup %{conn: conn} do
    {user, _token} = create_admin_user()

    admin_role = Roles.get_role_by_name("Admin")
    {:ok, _} = Permissions.grant_permission(admin_role.uuid, "integrations")
    {:ok, _} = Providers.put_personal_enabled(["aws_ses"])

    on_exit(fn ->
      Repo.delete_all(from s in PhoenixKit.Settings.Setting, where: s.key == ^@personal_setting)
      PhoenixKit.Cache.invalidate(:settings, @personal_setting)
    end)

    %{conn: log_in_user(conn, user)}
  end

  defp document(view), do: view |> render() |> LazyHTML.from_fragment()

  defp text_of(view, selector),
    do: view |> document() |> LazyHTML.query(selector) |> LazyHTML.text()

  defp attribute_of(view, selector, attribute) do
    view
    |> document()
    |> LazyHTML.query(selector)
    |> Enum.flat_map(&LazyHTML.attribute(&1, attribute))
  end

  test "the tabs are CloudShell and by hand, the second with the sending policy only", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, @new_path)

    assert attribute_of(view, "#{@panel} input[type=radio]", "aria-label") == [
             "CloudShell script (recommended)",
             "By hand in the console"
           ]

    assert has_element?(view, "#aws-ses-policy-sending-json")
    refute has_element?(view, "#aws-ses-policy-setup-json")
    refute render(view) =~ "SetupInfrastructure"
  end

  test "the Region select comes before the key and the secret", %{conn: conn} do
    {:ok, view, _html} = live(conn, @new_path)

    assert attribute_of(
             view,
             "#field-access_key, #field-secret_key, #field-aws_region",
             "id"
           ) == ["field-aws_region", "field-access_key", "field-secret_key"]
  end

  test "the script is there without a region: the sending policy, its own policy name, no swap",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @new_path)

    refute has_element?(view, "#aws-ses-cloudshell-no-region")
    refute has_element?(view, "#aws-ses-cloudshell-swap-command")

    script = text_of(view, @script)
    assert script =~ "bash -s <<'PHOENIXKIT'"
    assert script =~ ~s(POLICY_NAME="phoenixkit-ses-sending")
    assert script =~ "ses:SendRawEmail"
    refute script =~ "sqs:"
    refute script =~ "SetupInfrastructure"
  end

  test "choosing the region moves the links, not the script", %{conn: conn} do
    {:ok, view, _html} = live(conn, @new_path)
    before = text_of(view, @script)

    view |> element("select#field-aws_region") |> render_change(%{"aws_region" => "eu-north-1"})

    assert text_of(view, @script) == before
    # A personal key is never narrowed from here: no swap command, region or not.
    refute has_element?(view, "#aws-ses-cloudshell-swap-command")

    assert "https://eu-north-1.console.aws.amazon.com/ses/home?region=eu-north-1#/identities" in attribute_of(
             view,
             "#{@panel} a",
             "href"
           )
  end

  test "the user name: edit, fallback, and survival of a region change", %{conn: conn} do
    {:ok, view, _html} = live(conn, @new_path)

    view |> element(@name_form) |> render_change(%{"user_name" => "my-user"})
    assert text_of(view, @script) =~ ~s(USER_NAME="my-user")
    assert attribute_of(view, "input#aws-ses-user-name", "value") == ["my-user"]

    view |> element("select#field-aws_region") |> render_change(%{"aws_region" => "eu-west-1"})
    assert text_of(view, @script) =~ ~s(USER_NAME="my-user")

    view |> element(@name_form) |> render_change(%{"user_name" => "bad name"})
    refute text_of(view, @script) =~ "bad name"
    assert has_element?(view, "#aws-ses-user-name-fallback")
  end

  test "the tabs' radios and the credential wrappers keep their ids through the re-renders",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @new_path)

    ignored = fn ->
      view |> attribute_of(~s([phx-update="ignore"][id]), "id") |> Enum.sort()
    end

    before = ignored.()
    assert Enum.any?(before, &String.contains?(&1, "-way-cloudshell"))
    assert "aws-ses-secret_key-new-new-0" in before

    view |> element("select#field-aws_region") |> render_change(%{"aws_region" => "eu-west-1"})
    view |> element(@name_form) |> render_change(%{"user_name" => "x"})

    assert ignored.() == before
  end

  test "a connection name typed after the region reaches the server on blur, as its value only",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @new_path)
    assigns = fn -> :sys.get_state(view.pid).socket.assigns end

    assert has_element?(view, ~s(input#field-name[phx-blur="ses_connection_name_blurred"]))

    view |> element("input#field-name") |> render_blur(%{"value" => "Shop EU"})

    assert assigns.().ses_connection_name == "Shop EU"
    assert assigns.().new_name == ""
    assert hd(attribute_of(view, "input#aws-ses-user-name", "value")) =~ ~r/-shop-eu\z/

    render_hook(view, "ses_connection_name_blurred", %{"name" => "x", "secret_key" => "s3cret"})
    assert assigns.().ses_connection_name == "Shop EU"
  end

  test "the user name input has the proposed name as placeholder and says which is used when emptied",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @new_path)
    [proposed] = attribute_of(view, "input#aws-ses-user-name", "value")

    assert attribute_of(view, "input#aws-ses-user-name", "placeholder") == [proposed]

    view |> element(@name_form) |> render_change(%{"user_name" => ""})
    assert has_element?(view, "#aws-ses-user-name-using", "Using #{proposed}")
  end
end
