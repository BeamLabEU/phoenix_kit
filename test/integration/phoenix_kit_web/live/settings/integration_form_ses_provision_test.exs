defmodule PhoenixKitWeb.Live.Settings.IntegrationFormSesProvisionTest do
  @moduledoc """
  The "Temporary admin key" way of the Amazon SES instructions on the website-wide
  connection form: the tab, the form, and what a run does (IAM user and key, the
  connection saved, the admin key deleted) with canned IAM, STS and SES answers
  through the recorder. Every key and secret here is made up.
  """

  # async: false -- the recorder swaps the global ExAws HTTP client.
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Integrations
  alias PhoenixKit.Integrations.Providers
  alias PhoenixKit.Test.AwsHttpRecorder
  alias PhoenixKit.Test.IamCanned
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Live.Integrations.SESSetupScriptState

  @new_path Routes.path("/admin/settings/integrations/new")
  @panel "#integration-setup-instructions"
  @form "form#aws-ses-provision-form"
  @region "eu-north-1"
  @old_key_id "AKIAOLDSAVEDKEY00001"
  @old_secret "OldSavedSecretMustNotLeak-0123456789"

  setup %{conn: conn} do
    {user, _token} = create_admin_user()

    admin_role = Roles.get_role_by_name("Admin")
    {:ok, _} = Permissions.grant_permission(admin_role.uuid, "integrations_system")

    %{conn: log_in_user(conn, user)}
  end

  # --- helpers -----------------------------------------------------------------------

  defp install(overrides \\ %{}) do
    AwsHttpRecorder.install(fn request -> IamCanned.answer(request, overrides) end)
  end

  defp open_new(conn) do
    {:ok, view, _html} = live(conn, @new_path)
    view |> element(~s(button[phx-value-provider="aws_ses"])) |> render_click()
    view
  end

  defp open_saved(conn, region \\ "eu-west-1") do
    {:ok, %{uuid: uuid}} = Integrations.add_connection("aws_ses", "Shop EU")

    {:ok, _} =
      Integrations.save_setup(uuid, %{
        "access_key" => @old_key_id,
        "secret_key" => @old_secret,
        "aws_region" => region,
        "custom_note" => "keep me"
      })

    {:ok, view, _html} = live(conn, Routes.path("/admin/settings/integrations/#{uuid}"))
    {uuid, view}
  end

  # Answers like `install/1`, but the first call `gate?` picks stops until the test
  # sends `:open` to the task that made it: `{:gate, task}` says it is waiting. A
  # DeleteAccessKey sends `:admin_key_delete_asked` as it arrives.
  defp install_gate(gate?, overrides \\ %{}) do
    test_pid = self()
    {:ok, once} = Agent.start_link(fn -> true end)

    AwsHttpRecorder.install(fn request ->
      if IamCanned.action(request) == "DeleteAccessKey",
        do: send(test_pid, :admin_key_delete_asked)

      if gate?.(request) and Agent.get_and_update(once, &{&1, false}) do
        send(test_pid, {:gate, self()})
        receive do: (:open -> :ok)
      end

      IamCanned.answer(request, overrides)
    end)
  end

  # The first call to SES: the task that waits for the new key to work.
  defp ses_call?(request),
    do:
      IamCanned.action(request) == nil and String.contains?(elem(request, 1), "/v2/email/account")

  defp choose_region(view, region) do
    view |> element("select#field-aws_region") |> render_change(%{"aws_region" => region})
  end

  defp fields(overrides \\ %{}) do
    Map.merge(
      %{
        "admin_access_key_id" => IamCanned.admin_key_id(),
        "admin_secret_password" => IamCanned.admin_secret(),
        "admin_session_token_password" => "",
        "user_name" => "",
        "connection_name" => "Amazon SES",
        "delete_admin_key" => "true"
      },
      overrides
    )
  end

  # An override of `:drop` leaves the field out (a saved connection has no name field).
  defp submit(view, overrides \\ %{}) do
    params = overrides |> fields() |> Map.reject(fn {_key, value} -> value == :drop end)
    view |> form(@form, params) |> render_submit()
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp provision(view), do: assigns(view).provision

  # Waits until the run is over, however many tasks it chains.
  defp settle(view, rounds \\ 6) do
    render_async(view, 10_000)

    if rounds > 0 and provision(view).running?,
      do: settle(view, rounds - 1),
      else: render(view)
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

  defp requests(acc \\ []) do
    receive do
      {:aws_http, method, url, headers, body} -> requests([{method, url, headers, body} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp actions(requests), do: requests |> Enum.map(&IamCanned.action/1) |> Enum.reject(&is_nil/1)

  defp ses_connections do
    Enum.filter(Integrations.list_connections("aws_ses"), &(&1.data["provider"] == "aws_ses"))
  end

  defp connection(uuid) do
    {:ok, %{data: data}} = Integrations.get_integration_by_uuid(uuid, :system)
    data
  end

  # The whole process state. `data` is the saved connection (every edit page holds
  # its decrypted key, to mask it in the form): the new secret is allowed there and
  # nowhere else, the admin ones nowhere.
  defp everything(view, without \\ []) do
    state = :sys.get_state(view.pid)
    state = update_in(state.socket.assigns, &Map.drop(&1, without))
    inspect(state, limit: :infinity, printable_limit: :infinity)
  end

  # `inspect/2` honours the `Inspect` derives of the key structs, which print the key
  # ID only: a struct left in an assign would pass that check. The raw term does not
  # hide anything, so the secrets are searched for in its binary form, as the strings
  # they are.
  defp refute_raw_secrets(view, without \\ []) do
    state = :sys.get_state(view.pid)
    state = update_in(state.socket.assigns, &Map.drop(&1, without))
    binary = :erlang.term_to_binary(state)

    for secret <- [IamCanned.admin_secret(), IamCanned.admin_token(), IamCanned.new_secret()] do
      assert :binary.match(binary, secret) == :nomatch, "a secret is in the socket's state"
    end
  end

  # Under supervisord the standard output of the node goes to the log file. What the
  # page process (and the tasks it starts, which inherit this) writes to its group
  # leader is collected here; `capture_io` of the test process would not hear it.
  defp divert_io(view) do
    {:ok, io} = StringIO.open("")
    Process.group_leader(view.pid, io)
    io
  end

  defp refute_secrets(text, except \\ []) do
    for secret <- IamCanned.secrets(), secret not in except do
      refute text =~ secret, "a secret is in the text"
    end
  end

  # --- the way ---------------------------------------------------------------------------

  describe "the tab" do
    test "is the second of three, between CloudShell and by hand", %{conn: conn} do
      view = open_new(conn)

      assert attribute_of(view, "#{@panel} input[type=radio]", "aria-label") == [
               "CloudShell script (recommended)",
               "Temporary admin key",
               "By hand in the console"
             ]

      assert has_element?(
               view,
               "#{@panel} [role=tabpanel]#integration-setup-instructions-0-way-admin_provision-panel"
             )

      assert has_element?(view, "input#integration-setup-instructions-0-way-cloudshell[checked]")

      assert has_element?(
               view,
               ~s(input#integration-setup-instructions-0-way-admin_provision[phx-update="ignore"])
             )
    end

    test "walks through the temporary user with deep links, and warns plainly", %{conn: conn} do
      view = open_new(conn)
      panel = "#integration-setup-instructions-0-way-admin_provision-panel"

      hrefs = attribute_of(view, "#{panel} a", "href")
      assert "https://console.aws.amazon.com/iam/home#/users/create" in hrefs

      assert "https://console.aws.amazon.com/iam/home#/users/details/phoenixkit-setup-temp?section=security_credentials" in hrefs

      text = text_of(view, panel)
      assert text =~ "phoenixkit-setup-temp"
      assert text =~ "IAMFullAccess"

      assert text_of(view, "#aws-ses-provision-warning") =~ "as strong as an admin key"
      assert text_of(view, "#aws-ses-provision-warning") =~ "root user"
    end

    test "lists the permissions of a narrower key, copyable", %{conn: conn} do
      view = open_new(conn)

      permissions = text_of(view, "#aws-ses-provision-permissions-list")

      for action <- ~w(iam:GetUser iam:ListUserTags iam:CreateUser iam:TagUser iam:PutUserPolicy
                       iam:ListAccessKeys iam:CreateAccessKey iam:DeleteAccessKey) do
        assert permissions =~ action
      end

      assert has_element?(
               view,
               ~s(button[data-pk-copy-from="aws-ses-provision-permissions-list"])
             )
    end

    test "is not on a form for personal connections, and that form ignores the event" do
      assert Enum.map(
               Providers.instructions_for(Providers.get("aws_ses"), :personal),
               &Map.get(&1, :ways)
             )
             |> Enum.reject(&is_nil/1)
             |> List.flatten()
             |> Enum.map(& &1.key) == [:cloudshell, :by_hand]
    end
  end

  describe "the form" do
    test "is its own form outside the connection form, with no phx-change", %{conn: conn} do
      view = open_new(conn)

      assert has_element?(view, @form)
      assert has_element?(view, ~s(#{@form}[phx-submit="provision_ses"]))
      refute has_element?(view, "#{@form}[phx-change]")
      refute has_element?(view, "#integration-setup-form #aws-ses-provision-form")
      refute has_element?(view, "#aws-ses-provision-form form")
    end

    test "hides the secrets and names them so Phoenix's parameter filter covers them", %{
      conn: conn
    } do
      view = open_new(conn)

      assert has_element?(view, ~s(#{@form} input[name="admin_access_key_id"][type="text"]))

      assert has_element?(
               view,
               ~s(#{@form} input[name="admin_secret_password"][type="password"][autocomplete="new-password"])
             )

      assert has_element?(
               view,
               ~s(#{@form} input[name="admin_session_token_password"][type="password"])
             )

      # Nothing is rendered back: no value on the secret fields.
      refute has_element?(view, ~s(#{@form} input[name="admin_secret_password"][value]))
    end

    test "asks password managers to keep out, besides autocomplete", %{conn: conn} do
      view = open_new(conn)

      for field <- ~w(admin-key-id admin-secret admin-token) do
        assert has_element?(
                 view,
                 ~s(#{@form} input#aws-ses-provision-#{field}[data-1p-ignore][data-lpignore="true"])
               )
      end
    end

    test "the connection name box keeps its id when the proposed IAM user name changes",
         %{conn: conn} do
      view = open_new(conn)
      choose_region(view, @region)

      name_box = ~s(#{@form} div[id^="aws-ses-provision-name-"])
      user_box = ~s(#{@form} div[id^="aws-ses-provision-user-"])
      [name_before] = attribute_of(view, name_box, "id")
      [user_before] = attribute_of(view, user_box, "id")

      # The proposed IAM user name follows the name typed for the script.
      view
      |> element("form#aws-ses-user-name-form")
      |> render_change(%{"user_name" => "another-user"})

      # What is typed in the connection name survives (the box is the same element);
      # the IAM user name takes the new proposal.
      assert attribute_of(view, name_box, "id") == [name_before]
      refute attribute_of(view, user_box, "id") == [user_before]
      assert name_before =~ ~r/\Aaws-ses-provision-name-\d+-\d+\z/
    end

    test "the key is deleted afterwards unless the box is cleared", %{conn: conn} do
      view = open_new(conn)

      assert has_element?(
               view,
               ~s(#{@form} input[type="checkbox"][name="delete_admin_key"][checked])
             )

      assert text_of(view, @form) =~ "Delete this admin key when the setup is done"
    end

    test "a new connection offers its name and the proposed user name", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, @region)

      assert attribute_of(view, "#{@form} input[name=connection_name]", "value") == ["Amazon SES"]

      # The proposal is made from the name this form offers, not from the script's
      # `main`: it is the user a run with these defaults makes, and the one the saved
      # page proposes afterwards. The input itself is empty: the name follows the
      # connection name that is submitted.
      [placeholder] = attribute_of(view, "#{@form} input[name=user_name]", "placeholder")
      assert placeholder =~ ~r/\Aphoenixkit-ses-[a-z0-9-]+-amazon-ses\z/
      assert attribute_of(view, "#{@form} input[name=user_name]", "value") == []
    end

    test "a name typed in the connection form is the one offered here", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, @region)
      view |> element("input#field-name") |> render_blur(%{"value" => "Shop EU"})

      assert attribute_of(view, "#{@form} input[name=connection_name]", "value") == ["Shop EU"]
      [placeholder] = attribute_of(view, "#{@form} input[name=user_name]", "placeholder")
      assert placeholder =~ ~r/-shop-eu\z/
    end

    test "follows the user name typed for the script", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, @region)

      view
      |> element("form#aws-ses-user-name-form")
      |> render_change(%{"user_name" => "my-ses-user"})

      assert attribute_of(view, "#{@form} input[name=user_name]", "value") == ["my-ses-user"]
    end

    test "waits for the region: read-only, and the button stays disabled until it is chosen",
         %{conn: conn} do
      view = open_new(conn)

      assert has_element?(view, "#aws-ses-provision-no-region")
      assert has_element?(view, "#aws-ses-provision-submit[disabled]")
      refute has_element?(view, "#{@form} select")

      choose_region(view, @region)

      refute has_element?(view, "#aws-ses-provision-no-region")
      refute has_element?(view, "#aws-ses-provision-submit[disabled]")
      assert text_of(view, "#aws-ses-provision-region") =~ @region
      refute has_element?(view, "#{@form} input[name=aws_region]")
    end

    test "a saved connection warns that the key is replaced and asks no connection name",
         %{conn: conn} do
      {_uuid, view} = open_saved(conn)

      assert text_of(view, "#aws-ses-provision-replace") =~
               "replaces the key this connection uses now"

      assert text_of(view, "#aws-ses-provision-replace") =~ "stays active in AWS"

      assert text_of(view, "#aws-ses-provision-replace") =~
               "puts the setup policy back over a narrowed running policy"

      assert text_of(view, "#aws-ses-provision-replace") =~ @old_key_id

      # Which IAM user holds the old key is not known: the list of users is the link.
      assert attribute_of(view, "#aws-ses-provision-users-link", "href") == [
               "https://console.aws.amazon.com/iam/home#/users"
             ]

      refute has_element?(view, "#{@form} input[name=connection_name]")
      refute render(view) =~ @old_secret
    end
  end

  # --- a run -----------------------------------------------------------------------------

  describe "a new connection" do
    test "makes the user and key, saves the connection, then deletes the admin key", %{conn: conn} do
      test_pid = self()

      AwsHttpRecorder.install(fn request ->
        # The admin key is deleted after the connection is saved, not before.
        if IamCanned.action(request) == "DeleteAccessKey" do
          saved? =
            Enum.any?(ses_connections(), fn c ->
              c.data["access_key"] == IamCanned.new_key_id()
            end)

          send(test_pid, {:saved_when_deleting, saved?})
        end

        IamCanned.answer(request)
      end)

      view = open_new(conn)
      choose_region(view, @region)
      # The page of the event itself: the run has started, nothing has come back.
      html = submit(view)
      assert html =~ "Asking AWS to make the user and the key"

      html = settle(view)
      assert_receive {:saved_when_deleting, true}

      # The connection: the key, the secret, the region; named as asked.
      assert [connection] = ses_connections()
      assert connection.name == "Amazon SES"
      data = connection.data
      assert data["access_key"] == IamCanned.new_key_id()
      assert data["secret_key"] == IamCanned.new_secret()
      assert data["aws_region"] == @region
      assert data["status"] == "connected"

      # The page moved to the saved connection, which shows the placeholder, not the secret.
      assert_patched(view, Routes.path("/admin/settings/integrations/#{connection.uuid}"))
      refute html =~ IamCanned.new_secret()

      assert has_element?(view, "#aws-ses-provision-done")
      assert text_of(view, "#aws-ses-provision-done") =~ "phoenixkit-ses-"

      # The key this tab saved holds the setup policy, as the script's does: the
      # command that narrows it is shown here too, finding the user by the new key.
      assert text_of(view, "#aws-ses-provision-swap-command") =~
               "get-access-key-last-used --access-key-id #{IamCanned.new_key_id()} "

      assert text_of(view, "#aws-ses-provision-admin-deleted") =~ "The temporary key is deleted."
      assert text_of(view, "#aws-ses-provision-admin-deleted") =~ "phoenixkit-setup-temp"

      assert "https://console.aws.amazon.com/iam/home#/users/details/phoenixkit-setup-temp?section=security_credentials" in attribute_of(
               view,
               "#aws-ses-provision-admin-user-link",
               "href"
             )

      refute has_element?(view, "#aws-ses-provision-admin-key-warning")
      refute has_element?(view, "#aws-ses-provision-copy-box")

      # Order of calls: the key is made, the admin key goes (the connection is
      # saved by then, see `:saved_when_deleting`), and only then is SES asked for
      # the new key: the admin key does not stay active through that wait.
      calls = requests()
      position = fn matcher -> Enum.find_index(calls, matcher) end
      created = position.(&(IamCanned.action(&1) == "CreateAccessKey"))
      asked = position.(&String.contains?(elem(&1, 1), "email.eu-north-1.amazonaws.com"))
      deleted = position.(&(IamCanned.action(&1) == "DeleteAccessKey"))

      assert created < deleted and deleted < asked

      # The user is named after the connection, not after the script's `main`.
      get_user = Enum.find(calls, &(IamCanned.action(&1) == "GetUser"))

      assert IamCanned.params(get_user)["UserName"] =~
               ~r/\Aphoenixkit-ses-[a-z0-9-]+-amazon-ses\z/

      iam = actions(calls)

      assert Enum.take(iam, 6) ==
               ~w(GetCallerIdentity GetUser CreateUser PutUserPolicy ListAccessKeys CreateAccessKey)

      assert Enum.count(iam, &(&1 == "DeleteAccessKey")) == 1
      refute provision(view).running?
    end

    test "the admin form is cleared by rendering it anew", %{conn: conn} do
      install()
      view = open_new(conn)
      choose_region(view, @region)

      [before_id] = attribute_of(view, ~s(#{@form} [id^="aws-ses-provision-secrets-"]), "id")
      submit(view)
      settle(view)
      [after_id] = attribute_of(view, ~s(#{@form} [id^="aws-ses-provision-secrets-"]), "id")

      assert before_id != after_id
    end

    test "with the box cleared the admin key is kept, and the page says to delete it now",
         %{conn: conn} do
      install()
      view = open_new(conn)
      choose_region(view, @region)
      submit(view, %{"delete_admin_key" => "false"})
      settle(view)

      refute "DeleteAccessKey" in actions(requests())
      assert [_connection] = ses_connections()

      assert text_of(view, "#aws-ses-provision-admin-key-warning") =~
               "Delete the temporary admin key now"

      assert has_element?(view, "#aws-ses-provision-admin-key-warning.alert-warning")
      refute has_element?(view, "#aws-ses-provision-admin-deleted")
    end

    test "a deletion that fails is reported, and the connection stays saved", %{conn: conn} do
      install(%{"DeleteAccessKey" => IamCanned.error(403, "AccessDenied", "no")})
      view = open_new(conn)
      choose_region(view, @region)
      submit(view)
      settle(view)

      assert [connection] = ses_connections()
      assert connection.data["access_key"] == IamCanned.new_key_id()

      warning = text_of(view, "#aws-ses-provision-admin-key-warning")
      assert warning =~ "Delete the temporary admin key now"
      assert warning =~ "could not"
      refute has_element?(view, "#aws-ses-provision-admin-deleted")
      assert has_element?(view, "#aws-ses-provision-done")
    end

    test "waits for a key AWS does not know yet, then goes on", %{conn: conn} do
      {:ok, counter} = Agent.start_link(fn -> 0 end)

      AwsHttpRecorder.install(fn request ->
        case IamCanned.action(request) do
          nil ->
            if String.contains?(elem(request, 1), "/v2/email/account") and
                 Agent.get_and_update(counter, &{&1, &1 + 1}) == 0,
               do:
                 {403, ~s({"message":"bad"}),
                  [{"x-amzn-ErrorType", "UnrecognizedClientException"}]},
               else: IamCanned.answer(request)

          _ ->
            IamCanned.answer(request)
        end
      end)

      view = open_new(conn)
      choose_region(view, @region)
      submit(view)
      settle(view)

      refute has_element?(view, "#aws-ses-provision-not-ready")
      assert has_element?(view, "#aws-ses-provision-admin-deleted")
    end

    test "a refused name or a blank form starts nothing", %{conn: conn} do
      install()
      view = open_new(conn)
      choose_region(view, @region)

      submit(view, %{"connection_name" => "  "})
      assert has_element?(view, "#aws-ses-provision-error", "connection name")

      submit(view, %{"user_name" => "bad name!"})
      assert has_element?(view, "#aws-ses-provision-error", "not allowed")

      submit(view, %{"admin_secret_password" => ""})
      assert has_element?(view, "#aws-ses-provision-error", "Enter the admin Access Key ID")

      assert requests() == []
      assert ses_connections() == []
    end

    test "without a region nothing is asked of AWS", %{conn: conn} do
      install()
      view = open_new(conn)

      # The button is disabled; a hand-made submit is refused by the server too.
      render_hook(view, "provision_ses", fields())

      assert has_element?(view, "#aws-ses-provision-error", "Choose the region first")
      assert requests() == []
      refute provision(view).running?
    end
  end

  describe "errors" do
    setup %{conn: conn} do
      view = open_new(conn)
      choose_region(view, @region)
      %{view: view}
    end

    test "a root key is refused, nothing is made or saved", %{view: view} do
      install(%{
        "GetCallerIdentity" => {200, IamCanned.caller_xml("arn:aws:iam::123456789012:root")}
      })

      submit(view)
      settle(view)

      assert has_element?(view, "#aws-ses-provision-error", "root user's key")
      assert actions(requests()) == ["GetCallerIdentity"]
      assert ses_connections() == []

      # The site made no change with it, and it is the root key that is to go: not a "temporary
      # admin key" the form could have made.
      assert text_of(view, "#aws-ses-provision-root-key") =~ "Delete this root access key"

      assert attribute_of(view, "#aws-ses-provision-root-key-link", "href") == [
               "https://console.aws.amazon.com/iam/home#/security_credentials"
             ]

      refute has_element?(view, "#aws-ses-provision-admin-key-warning")
    end

    test "a bad admin key", %{view: view} do
      install(%{"GetCallerIdentity" => IamCanned.error(403, "InvalidClientTokenId", "x")})
      submit(view)
      settle(view)

      assert has_element?(view, "#aws-ses-provision-error", "does not accept this admin key")
      assert ses_connections() == []

      # AWS did not take the key: there is nothing to delete.
      refute has_element?(view, "#aws-ses-provision-admin-key-warning")
    end

    test "someone else's user is not touched", %{view: view} do
      install(%{
        "GetUser" => {200, IamCanned.user_xml("anyone")},
        "ListUserTags" => {200, IamCanned.tags_xml([])}
      })

      submit(view, %{"user_name" => "anyone"})
      settle(view)

      assert text_of(view, "#aws-ses-provision-error") =~ "anyone"
      assert text_of(view, "#aws-ses-provision-error") =~ "not made by PhoenixKit"
      refute "PutUserPolicy" in actions(requests())
      assert ses_connections() == []
      assert_admin_key_warned(view)
    end

    test "two keys: says so and links to that user's keys", %{view: view} do
      install(%{"ListAccessKeys" => {200, IamCanned.keys_xml(2)}})
      submit(view, %{"user_name" => "full-user"})
      settle(view)

      assert text_of(view, "#aws-ses-provision-error") =~ "full-user"
      assert text_of(view, "#aws-ses-provision-error") =~ "two access keys"

      assert attribute_of(view, "#aws-ses-provision-keys-link", "href") == [
               "https://console.aws.amazon.com/iam/home#/users/details/full-user?section=security_credentials"
             ]

      refute "CreateAccessKey" in actions(requests())
      assert_admin_key_warned(view)
    end

    test "a refused action names it", %{view: view} do
      install(%{
        "PutUserPolicy" => IamCanned.error(403, "AccessDenied", "User: arn is not authorized")
      })

      submit(view)
      settle(view)

      assert text_of(view, "#aws-ses-provision-error") =~ "iam:PutUserPolicy"
      assert ses_connections() == []
      assert_admin_key_warned(view)
    end

    test "a 500 on the key is answered once, nothing is saved and the admin key stays",
         %{view: view} do
      install(%{"CreateAccessKey" => {500, "<Error>boom</Error>"}})
      submit(view)
      settle(view)

      iam = actions(requests())
      assert Enum.count(iam, &(&1 == "CreateAccessKey")) == 1
      refute "DeleteAccessKey" in iam
      assert ses_connections() == []
      assert has_element?(view, "#aws-ses-provision-error", "AWS answered with an error")
      assert has_element?(view, "#aws-ses-provision-keys-link")
      assert_admin_key_warned(view)
    end

    test "a lost connection says so, and the admin key stays", %{view: view} do
      AwsHttpRecorder.install(fn request ->
        case IamCanned.action(request) do
          "PutUserPolicy" -> {:error, :timeout}
          _ -> IamCanned.answer(request)
        end
      end)

      submit(view)
      settle(view)

      assert has_element?(view, "#aws-ses-provision-error", "Could not reach AWS")
      assert ses_connections() == []
      assert_admin_key_warned(view)
    end

    test "a region outside the SES list is refused before AWS is asked", %{conn: conn} do
      install()
      {_uuid, view} = open_saved(conn, "us-gov-west-1")

      submit(view, %{"connection_name" => :drop})

      assert text_of(view, "#aws-ses-provision-error") =~
               "only the regions of the SES region list"

      refute has_element?(view, "#aws-ses-provision-admin-key-warning")
      refute provision(view).running?
      assert requests() == []
    end

    # The list can be extended by the host; the partition cannot. IAM and STS are
    # asked in the commercial partition, so a GovCloud region is refused by what
    # it is, whether or not the list holds it.
    test "a GovCloud region the host added to the list is still refused", %{conn: conn} do
      Application.put_env(:phoenix_kit, :ses_extra_regions, [
        {"us-gov-west-1", "AWS GovCloud (US-West)"}
      ])

      on_exit(fn -> Application.delete_env(:phoenix_kit, :ses_extra_regions) end)

      install()
      {_uuid, view} = open_saved(conn, "us-gov-west-1")

      submit(view, %{"connection_name" => :drop})

      assert has_element?(view, "#aws-ses-provision-error")
      refute provision(view).running?
      assert requests() == []
    end

    # One IAM user per connection: a second connection made with the defaults of
    # this form, under another name, must not take the first one's user (its policy
    # would be replaced with the second region's).
    test "two connection names give two IAM users", %{conn: conn} do
      for {name, suffix} <- [{"Shop EU", "shop-eu"}, {"Shop US", "shop-us"}] do
        install()
        view = open_new(conn)
        choose_region(view, @region)
        submit(view, %{"connection_name" => name})
        settle(view)

        get_user = Enum.find(requests(), &(IamCanned.action(&1) == "GetUser"))
        assert IamCanned.params(get_user)["UserName"] =~ ~r/-#{suffix}\z/
      end
    end

    test "a user name typed in this form is the one used, whatever the connection is called",
         %{conn: conn} do
      install()
      view = open_new(conn)
      choose_region(view, @region)
      submit(view, %{"connection_name" => "Shop EU", "user_name" => "my-own-user"})
      settle(view)

      get_user = Enum.find(requests(), &(IamCanned.action(&1) == "GetUser"))
      assert IamCanned.params(get_user)["UserName"] == "my-own-user"
    end

    # The derivation is deterministic, so the offered default name of a second
    # connection would derive the first one's user and replace its policy.
    test "a second connection with the same name is refused before AWS is asked", %{conn: conn} do
      install()
      view = open_new(conn)
      choose_region(view, @region)
      submit(view)
      settle(view)
      assert [_one] = ses_connections()

      view = open_new(conn)
      choose_region(view, @region)
      submit(view)

      assert text_of(view, "#aws-ses-provision-error") =~ "must not share one user"
      refute provision(view).running?
      assert [_one] = ses_connections()
      assert Enum.count(actions(requests()), &(&1 == "CreateAccessKey")) == 1
    end

    test "a typed user name that another connection's name derives is refused too", %{conn: conn} do
      install()
      view = open_new(conn)
      choose_region(view, @region)
      submit(view, %{"connection_name" => "Shop EU"})
      settle(view)
      assert [_one] = ses_connections()

      view = open_new(conn)
      choose_region(view, @region)

      submit(view, %{
        "connection_name" => "Other",
        "user_name" => SESSetupScriptState.default_user_name("Shop EU")
      })

      assert text_of(view, "#aws-ses-provision-error") =~ "must not share one user"
      refute provision(view).running?
      assert [_one] = ses_connections()
    end

    test "an Access Key ID that is not shaped like one is refused before AWS is asked", %{
      conn: conn
    } do
      install()
      view = open_new(conn)
      choose_region(view, @region)

      # The secret pasted into the ID box.
      submit(view, %{"admin_access_key_id" => IamCanned.admin_secret()})

      assert text_of(view, "#aws-ses-provision-error") =~ "Enter the admin Access Key ID"
      refute provision(view).running?
      assert requests() == []
      refute_raw_secrets(view)
    end

    test "going back to the providers forgets what the last run said", %{conn: conn} do
      install()
      view = open_new(conn)
      choose_region(view, @region)
      submit(view, %{"admin_access_key_id" => ""})
      assert has_element?(view, "#aws-ses-provision-error")

      render_hook(view, "back_to_providers", %{})
      view |> element(~s(button[phx-value-provider="aws_ses"])) |> render_click()

      refute has_element?(view, "#aws-ses-provision-error")
      assert provision(view).outcome == nil
    end

    # A temporary key (ASIA...) expires on its own and cannot be deleted: nothing is
    # tried, nothing is claimed, and the page does not say "delete it now".
    test "a temporary admin key is not deleted and not warned about", %{view: view} do
      install(%{"ListAccessKeys" => {200, IamCanned.keys_xml(2)}})

      submit(view, %{
        "admin_access_key_id" => "ASIAFAKETEMPKEY00001",
        "admin_session_token_password" => IamCanned.admin_token()
      })

      settle(view)

      assert has_element?(view, "#aws-ses-provision-error", "two access keys")
      refute has_element?(view, "#aws-ses-provision-admin-key-warning")
    end
  end

  # The admin key was accepted and the run stopped before the connection was saved:
  # the key is still active, and the page says so.
  defp assert_admin_key_warned(view) do
    assert has_element?(view, "#aws-ses-provision-admin-key-warning.alert-warning")

    assert text_of(view, "#aws-ses-provision-admin-key-warning") =~
             "Delete the temporary admin key now"

    refute "DeleteAccessKey" in actions(requests())
  end

  describe "a temporary (ASIA) admin key, run to the end" do
    for {delete?, label} <- [{"true", "with the box on"}, {"false", "with the box cleared"}] do
      test "is not deleted #{label}, and the page says it expires on its own", %{conn: conn} do
        install()
        view = open_new(conn)
        choose_region(view, @region)

        submit(view, %{
          "admin_access_key_id" => "ASIAFAKETEMPKEY00001",
          "admin_session_token_password" => IamCanned.admin_token(),
          "delete_admin_key" => unquote(delete?)
        })

        settle(view)

        refute "DeleteAccessKey" in actions(requests())
        assert [_connection] = ses_connections()
        assert has_element?(view, "#aws-ses-provision-done")
        assert text_of(view, "#aws-ses-provision-admin-expires") =~ "expire on their own"
        refute has_element?(view, "#aws-ses-provision-admin-deleted")
        refute has_element?(view, "#aws-ses-provision-admin-key-warning")
      end
    end
  end

  describe "a saved connection" do
    test "replaces only the key, the secret and the region", %{conn: conn} do
      install()
      {uuid, view} = open_saved(conn)
      choose_region(view, @region)
      submit(view, %{"connection_name" => :drop})
      settle(view)

      data = connection(uuid)
      assert data["access_key"] == IamCanned.new_key_id()
      assert data["secret_key"] == IamCanned.new_secret()
      assert data["aws_region"] == @region

      # Nothing else of the connection moved.
      assert data["name"] == "Shop EU"
      assert data["provider"] == "aws_ses"
      assert data["custom_note"] == "keep me"

      assert [_] = Enum.filter(ses_connections(), &(&1.uuid == uuid))
      assert has_element?(view, "#aws-ses-provision-admin-deleted")
      refute render(view) =~ IamCanned.new_secret()
    end

    test "a save that fails shows the key once, keeps the admin key, and clears the box on the next event",
         %{conn: conn} do
      {uuid, view} = open_saved(conn)

      # The connection goes while the key is being made: the save has nowhere to go.
      AwsHttpRecorder.install(fn request ->
        if IamCanned.action(request) == "CreateAccessKey",
          do: Integrations.remove_connection(uuid)

        IamCanned.answer(request)
      end)

      choose_region(view, @region)
      submit(view, %{"connection_name" => :drop})
      html = settle(view)

      assert has_element?(view, "#aws-ses-provision-save-failed")
      assert has_element?(view, "#aws-ses-provision-copy-box")
      assert text_of(view, "#aws-ses-provision-copy-box") =~ "Copy it now"
      assert text_of(view, "#aws-ses-provision-copy-text") =~ IamCanned.new_key_id()
      assert text_of(view, "#aws-ses-provision-copy-text") =~ IamCanned.new_secret()

      # The admin key stays, and the page says so.
      refute "DeleteAccessKey" in actions(requests())
      assert has_element?(view, "#aws-ses-provision-admin-key-warning")
      refute provision(view).running?

      # The new secret is rendered only here, and never the admin's.
      refute_secrets(html, [IamCanned.new_secret(), URI.encode_www_form(IamCanned.new_secret())])

      # The box holds the struct, whose `inspect` hides the secret: the raw term shows it
      # (so the raw search below can tell something).
      raw = :erlang.term_to_binary(:sys.get_state(view.pid))
      assert :binary.match(raw, IamCanned.new_secret()) != :nomatch

      # The next event clears the box.
      assert has_element?(view, "#aws-ses-provision-copy-box")
      render_click(view, "dismiss", %{})

      refute has_element?(view, "#aws-ses-provision-copy-box")
      refute render(view) =~ IamCanned.new_secret()
      refute everything(view) =~ IamCanned.new_secret()
      refute_raw_secrets(view)
    end
  end

  # --- guards ----------------------------------------------------------------------------

  describe "the handler" do
    test "does nothing for another provider", %{conn: conn} do
      install()
      {:ok, view, _html} = live(conn, @new_path)
      view |> element(~s(button[phx-value-provider="openai"])) |> render_click()

      render_hook(view, "provision_ses", fields())

      refute provision(view).running?
      assert provision(view).outcome == nil
      assert requests() == []
    end

    test "does nothing before a provider is chosen", %{conn: conn} do
      install()
      {:ok, view, _html} = live(conn, @new_path)

      render_hook(view, "provision_ses", fields())

      assert requests() == []
      assert provision(view).outcome == nil
    end

    test "is not there on the personal form, which ignores the event", %{conn: conn} do
      install()
      {:ok, _} = Providers.put_personal_enabled(["aws_ses"])
      admin_role = Roles.get_role_by_name("Admin")
      {:ok, _} = Permissions.grant_permission(admin_role.uuid, "integrations")
      {:ok, view, _html} = live(conn, Routes.path("/profile/settings/integrations/new"))
      view |> element(~s(button[phx-value-provider="aws_ses"])) |> render_click()

      refute has_element?(view, "#aws-ses-provision-form")
      refute has_element?(view, "[id*=admin_provision]")

      render_hook(view, "provision_ses", fields())

      assert Process.alive?(view.pid)
      assert requests() == []
    end

    test "a forged disconnect on a non-OAuth page wipes nothing", %{conn: conn} do
      install()
      {uuid, view} = open_saved(conn)
      before = connection(uuid)

      render_hook(view, "disconnect_account", %{})

      assert connection(uuid) == before
      refute render(view) =~ "Account disconnected"
    end
  end

  describe "while a run goes" do
    test "both forms are disabled, and the connection form refuses to save", %{conn: conn} do
      test_pid = self()

      {:ok, once} = Agent.start_link(fn -> true end)

      AwsHttpRecorder.install(fn request ->
        if IamCanned.action(request) == "GetCallerIdentity" and
             Agent.get_and_update(once, &{&1, false}) do
          send(test_pid, {:blocked, self()})
          receive do: (:go -> :ok)
        end

        IamCanned.answer(request)
      end)

      view = open_new(conn)
      choose_region(view, @region)
      submit(view)
      assert_receive {:blocked, task}, 5_000

      assert has_element?(view, "#{@form} fieldset[disabled]")
      assert text_of(view, "#aws-ses-provision-keep-open") =~ "Keep this page open"

      # While the key is made, a closed page ends the run without saving; once the
      # connection is saved the note is no longer true, and it is gone.
      assert text_of(view, "#aws-ses-provision-closed-note") =~ "tries to delete the new key"
      assert has_element?(view, "#aws-ses-provision-submit[disabled]")
      assert has_element?(view, "#integration-setup-form button[type=submit][disabled]")

      # A second click, and Create on the connection form, do nothing.
      submit(view)

      view
      |> element("#integration-setup-form")
      |> render_submit(%{
        "name" => "Duplicate",
        "access_key" => "AKIAX",
        "secret_key" => "x",
        "aws_region" => @region
      })

      assert ses_connections() == []

      send(task, :go)
      settle(view)

      assert [_one] = ses_connections()
      # One run: the provisioning's identity call, then the connection check's.
      assert Enum.count(actions(requests()), &(&1 == "CreateAccessKey")) == 1
      refute has_element?(view, "#{@form} fieldset[disabled]")
      refute has_element?(view, "#aws-ses-provision-keep-open")
      refute has_element?(view, "#aws-ses-provision-closed-note")
    end

    test "the SES panel's events do nothing mid-run, and the run saves what it started with",
         %{conn: conn} do
      test_pid = self()
      {:ok, once} = Agent.start_link(fn -> true end)

      AwsHttpRecorder.install(fn request ->
        if IamCanned.action(request) == "GetCallerIdentity" and
             Agent.get_and_update(once, &{&1, false}) do
          send(test_pid, {:blocked, self()})
          receive do: (:go -> :ok)
        end

        IamCanned.answer(request)
      end)

      view = open_new(conn)
      choose_region(view, @region)
      submit(view)
      assert_receive {:blocked, task}, 5_000

      # The run fixed its region and user name at start: changes mid-run are refused.
      choose_region(view, "eu-west-1")
      assert assigns(view).aws_region == @region

      render_hook(view, "ses_user_name_changed", %{"user_name" => "typed-name"})
      assert assigns(view).ses_user_name == nil

      render_hook(view, "ses_connection_name_blurred", %{"value" => "Renamed"})
      assert assigns(view).ses_connection_name == nil

      send(task, :go)
      settle(view)

      assert [connection] = ses_connections()
      assert connection.data["aws_region"] == @region
    end

    test "finishing after the operator went back to the picker moves no page", %{conn: conn} do
      test_pid = self()
      {:ok, once} = Agent.start_link(fn -> true end)

      AwsHttpRecorder.install(fn request ->
        if IamCanned.action(request) == "GetCallerIdentity" and
             Agent.get_and_update(once, &{&1, false}) do
          send(test_pid, {:blocked, self()})
          receive do: (:go -> :ok)
        end

        IamCanned.answer(request)
      end)

      view = open_new(conn)
      choose_region(view, @region)
      submit(view)
      assert_receive {:blocked, task}, 5_000

      render_hook(view, "back_to_providers", %{})
      assert assigns(view).selected_provider == nil

      send(task, :go)
      settle(view)

      # The connection is still created — the run started on this form — but the
      # answer must not rip the operator out of the picker they went back to.
      assert [_one] = ses_connections()
      assert assigns(view).name == nil
      assert assigns(view)[:uuid] == nil
      assert assigns(view).selected_provider == nil
    end
  end

  # --- a page that goes away ------------------------------------------------------------

  describe "a run whose page goes away" do
    test "the admin key is already deleted when the wait for the new key begins, page or no page",
         %{conn: conn} do
      install_gate(&ses_call?/1)
      view = open_new(conn)
      choose_region(view, @region)
      submit(view)
      assert_receive {:gate, task}, 10_000

      # The connection is already saved, and the admin key is gone before SES is
      # asked anything: a restart during the wait leaves no admin key behind.
      assert [_one] = ses_connections()
      refute task == view.pid
      assert_received :admin_key_delete_asked

      # What a closed tab, a reconnect or a crash of the page does to a linked task.
      # (The test is linked to the page too: it must not go down with it.)
      Process.flag(:trap_exit, true)
      ref = Process.monitor(view.pid)
      Process.exit(view.pid, {:shutdown, :closed})
      assert_receive {:DOWN, ^ref, :process, _pid, _reason}

      task_ref = Process.monitor(task)
      send(task, :open)
      assert_receive {:DOWN, ^task_ref, :process, _pid, _reason}, 10_000

      # The task finished its wait on its own. The admin key was asked to go once,
      # and nothing is asked after the task: no connection check without a page.
      calls = actions(requests())
      assert List.last(calls) == "DeleteAccessKey"
      assert Enum.count(calls, &(&1 == "DeleteAccessKey")) == 1
      refute_receive {:aws_http, _method, _url, _headers, _body}, 300
    end

    # The page dies while AWS is asked for the user and the key. The first task is
    # not waiting for anything the page could still use: it ends the run itself.
    defp close_page_during_first_task(conn, fields \\ %{}, overrides \\ %{}) do
      install_gate(&(IamCanned.action(&1) == "GetCallerIdentity"), overrides)
      view = open_new(conn)
      choose_region(view, @region)
      io = divert_io(view)

      log =
        capture_log([level: :debug], fn ->
          submit(view, fields)
          assert_receive {:gate, task}, 10_000
          refute task == view.pid

          Process.flag(:trap_exit, true)
          page = Process.monitor(view.pid)
          Process.exit(view.pid, {:shutdown, :closed})
          assert_receive {:DOWN, ^page, :process, _pid, _reason}

          task_ref = Process.monitor(task)
          send(task, :open)
          assert_receive {:DOWN, ^task_ref, :process, ^task, _reason}, 10_000
        end)

      refute_secrets(log)
      refute_secrets(StringIO.flush(io))
      requests()
    end

    test "closing the page while the key is made deletes that key, then the admin key",
         %{conn: conn} do
      requests = close_page_during_first_task(conn)

      deletions = Enum.filter(requests, &(IamCanned.action(&1) == "DeleteAccessKey"))
      assert [{_, _, new_headers, _} = new_key, admin_key] = deletions

      # The new key, named with its user and signed by the admin key ...
      params = IamCanned.params(new_key)
      assert params["AccessKeyId"] == IamCanned.new_key_id()
      assert params["UserName"] =~ "phoenixkit-ses-"

      assert Enum.any?(new_headers, fn {_k, v} ->
               v =~ "Credential=#{IamCanned.admin_key_id()}/"
             end)

      # ... then the admin key itself, naming no user. Nothing else follows.
      assert IamCanned.params(admin_key)["AccessKeyId"] == IamCanned.admin_key_id()
      refute Map.has_key?(IamCanned.params(admin_key), "UserName")
      assert List.last(requests) == admin_key
      assert ses_connections() == []
    end

    # The run stopped after AWS took the admin key, and the page that would have said
    # "delete it now" is gone: the task deletes the admin key itself.
    for {label, overrides} <- [
          {"someone else's user",
           %{
             "GetUser" => {200, IamCanned.user_xml("x")},
             "ListUserTags" => {200, IamCanned.tags_xml([])}
           }},
          {"two keys already", %{"ListAccessKeys" => {200, IamCanned.keys_xml(2)}}},
          {"a refused action", %{"PutUserPolicy" => IamCanned.error(403, "AccessDenied", "no")}},
          {"an AWS error", %{"PutUserPolicy" => IamCanned.error(409, "LimitExceeded", "quota")}},
          {"a lost connection", %{"ListAccessKeys" => {:error, :timeout}}}
        ] do
      test "a run that fails with #{label} after the page closed still deletes the admin key",
           %{conn: conn} do
        requests = close_page_during_first_task(conn, %{}, unquote(Macro.escape(overrides)))

        deletions = Enum.filter(requests, &(IamCanned.action(&1) == "DeleteAccessKey"))
        assert [admin_key] = deletions
        assert IamCanned.params(admin_key)["AccessKeyId"] == IamCanned.admin_key_id()
        refute Map.has_key?(IamCanned.params(admin_key), "UserName")
        assert ses_connections() == []
      end
    end

    test "such a failure with the box cleared deletes nothing", %{conn: conn} do
      requests =
        close_page_during_first_task(
          conn,
          %{"delete_admin_key" => "false"},
          %{"ListAccessKeys" => {200, IamCanned.keys_xml(2)}}
        )

      refute "DeleteAccessKey" in actions(requests)
    end

    # A key AWS refuses is not an active admin key, and a root key is never deleted
    # by the site (the page says to delete it by hand).
    for {label, overrides} <- [
          {"a bad admin key",
           %{"GetCallerIdentity" => IamCanned.error(403, "InvalidClientTokenId", "x")}},
          {"a root key",
           %{"GetCallerIdentity" => {200, IamCanned.caller_xml("arn:aws:iam::123456789012:root")}}}
        ] do
      test "#{label} with the page gone deletes nothing", %{conn: conn} do
        requests = close_page_during_first_task(conn, %{}, unquote(Macro.escape(overrides)))

        refute "DeleteAccessKey" in actions(requests)
      end
    end

    test "with the box cleared, only the new key is deleted", %{conn: conn} do
      requests = close_page_during_first_task(conn, %{"delete_admin_key" => "false"})

      deletions = Enum.filter(requests, &(IamCanned.action(&1) == "DeleteAccessKey"))
      assert [only] = deletions
      assert IamCanned.params(only)["AccessKeyId"] == IamCanned.new_key_id()
      assert ses_connections() == []
    end

    test "going Back to a new form during the wait does not crash the page, and no check runs",
         %{conn: conn} do
      install_gate(&ses_call?/1)
      view = open_new(conn)
      choose_region(view, @region)
      submit(view)
      assert_receive {:gate, task}, 10_000

      # The connection is saved: the page may close now, so the note says nothing of it.
      assert has_element?(view, "#aws-ses-provision-keep-open")
      refute has_element?(view, "#aws-ses-provision-closed-note")

      render_patch(view, @new_path)
      send(task, :open)
      settle(view)

      assert_receive :admin_key_delete_asked
      refute provision(view).running?
      assert {:done, %{admin: :deleted}} = provision(view).outcome
      assert assigns(view).uuid == nil
      refute assigns(view).testing

      # No connection check on a page that shows no connection.
      assert List.last(actions(requests())) == "DeleteAccessKey"
      assert [connection] = ses_connections()
      assert connection.data["access_key"] == IamCanned.new_key_id()
    end

    test "Back to a new form while the key is made: the saved connection still gets it",
         %{conn: conn} do
      install_gate(&(IamCanned.action(&1) == "GetCallerIdentity"))
      {uuid, view} = open_saved(conn)
      choose_region(view, @region)
      submit(view, %{"connection_name" => :drop})
      assert_receive {:gate, task}, 10_000
      refute task == view.pid

      render_patch(view, @new_path)
      send(task, :open)
      settle(view)

      # The connection the run started on, not the page that is shown now.
      data = connection(uuid)
      assert data["access_key"] == IamCanned.new_key_id()
      assert data["secret_key"] == IamCanned.new_secret()
      assert data["aws_region"] == @region
      assert data["name"] == "Shop EU"
      assert data["custom_note"] == "keep me"

      # The page does not say the save failed, and shows nothing of that connection.
      assert {:done, %{admin: :deleted}} = provision(view).outcome
      assert provision(view).copy == nil
      assert assigns(view).uuid == nil
      assert assigns(view).data == %{}
      refute assigns(view).error
    end
  end

  # --- secrets ---------------------------------------------------------------------------

  describe "secrets" do
    # LiveView logs the event at debug level: the parameter filter is what is
    # under test. The console handler stays quiet; `capture_log` hears everything.
    setup do
      previous = Logger.level()
      %{level: console_level} = :logger.get_handler_config(:default) |> elem(1)
      Logger.configure(level: :debug)
      :logger.set_handler_config(:default, :level, :emergency)

      on_exit(fn ->
        Logger.configure(level: previous)
        :logger.set_handler_config(:default, :level, console_level)
      end)
    end

    test "a whole run leaves no secret in the log, the page, the socket, or the activity log",
         %{conn: conn} do
      install()
      view = open_new(conn)
      choose_region(view, @region)
      io = divert_io(view)

      log =
        capture_log([level: :debug], fn ->
          submit(view, %{"admin_session_token_password" => IamCanned.admin_token()})
          settle(view)
        end)

      refute_secrets(log)
      refute_secrets(StringIO.flush(io))
      refute_secrets(render(view))
      refute_secrets(everything(view, [:data]))
      refute_raw_secrets(view, [:data])

      # LiveView logged the event; the filter hid the secret fields.
      assert log =~ "provision_ses"
      assert log =~ ~s("admin_secret_password" => "[FILTERED]")
      assert log =~ ~s("admin_session_token_password" => "[FILTERED]")

      # The saved secret is in the database, as it must be, and nowhere else.
      assert [%{data: %{"secret_key" => secret}}] = ses_connections()
      assert secret == IamCanned.new_secret()

      entries = repo().all(from e in Entry, where: e.action == "integration.ses_key_issued")
      assert [entry] = entries
      assert entry.metadata["access_key_id"] == IamCanned.new_key_id()
      assert entry.metadata["description"] =~ "IAM user phoenixkit-ses-"

      assert entry.metadata["description"] =~
               "created, access key #{IamCanned.new_key_id()} created"

      refute_secrets(inspect(entry.metadata))
    end

    test "a raise inside the HTTP client is an unexpected stop, with no secret anywhere",
         %{conn: conn} do
      AwsHttpRecorder.install(fn {_m, _url, headers, body} = request ->
        if IamCanned.action(request) == "CreateAccessKey",
          do: raise("failed #{inspect(headers)} #{body} #{IamCanned.admin_secret()}"),
          else: IamCanned.answer(request)
      end)

      view = open_new(conn)
      choose_region(view, @region)
      io = divert_io(view)

      log =
        capture_log([level: :debug], fn ->
          submit(view, %{"admin_session_token_password" => IamCanned.admin_token()})
          settle(view)
        end)

      refute_secrets(log)
      refute_secrets(StringIO.flush(io))
      refute_secrets(render(view))
      refute_secrets(everything(view, [:data]))
      refute_raw_secrets(view, [:data])
      assert has_element?(view, "#aws-ses-provision-error", "stopped unexpectedly")
      assert ses_connections() == []
      assert has_element?(view, "#aws-ses-provision-admin-key-warning")
    end

    test "a crash inside the second task still says nothing, and does not claim the admin key deleted",
         %{conn: conn} do
      AwsHttpRecorder.install(fn {_m, _url, headers, body} = request ->
        if IamCanned.action(request) == "DeleteAccessKey",
          do:
            raise(
              "failed #{inspect(headers)} #{body} #{IamCanned.new_secret()} #{IamCanned.admin_secret()}"
            ),
          else: IamCanned.answer(request)
      end)

      view = open_new(conn)
      choose_region(view, @region)
      io = divert_io(view)

      log =
        capture_log([level: :debug], fn ->
          submit(view, %{"admin_session_token_password" => IamCanned.admin_token()})
          settle(view)
        end)

      refute_secrets(log)
      refute_secrets(StringIO.flush(io))
      refute_secrets(render(view))
      refute_secrets(everything(view, [:data]))
      refute_raw_secrets(view, [:data])

      # The connection is saved; the admin key is reported as not deleted.
      assert [_] = ses_connections()
      assert has_element?(view, "#aws-ses-provision-admin-key-warning")
      refute has_element?(view, "#aws-ses-provision-admin-deleted")
    end
  end

  defp repo, do: PhoenixKit.RepoHelper.repo()
end
