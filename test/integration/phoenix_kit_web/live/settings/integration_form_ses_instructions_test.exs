defmodule PhoenixKitWeb.Live.Settings.IntegrationFormSesInstructionsTest do
  @moduledoc """
  The setup instructions of the Amazon SES connection on the website-wide form:
  the tabs, the CloudShell script that follows the region and the IAM user name,
  and what the re-renders they cause leave alone. No request leaves the node:
  the script is text.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.AWS.SetupScript
  alias PhoenixKit.Integrations
  alias PhoenixKit.Test.AwsHttpRecorder
  alias PhoenixKit.Test.HostDebugLog
  alias PhoenixKit.Test.SESCanned
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Utils.Routes

  @new_path Routes.path("/admin/settings/integrations/new")
  @panel "#integration-setup-instructions"
  @script "#aws-ses-cloudshell-script"
  @swap "#aws-ses-cloudshell-swap-command"
  @name_form "form#aws-ses-user-name-form"
  @key_id "AKIAEXAMPLE123456789"
  @secret "FakeSecretMustNotLeak-0123456789abcdef"

  setup %{conn: conn} do
    {user, _token} = create_admin_user()

    admin_role = Roles.get_role_by_name("Admin")
    {:ok, _} = Permissions.grant_permission(admin_role.uuid, "integrations_system")

    %{conn: log_in_user(conn, user)}
  end

  defp open_new(conn) do
    {:ok, view, _html} = live(conn, @new_path)
    view |> element(~s(button[phx-value-provider="aws_ses"])) |> render_click()
    view
  end

  defp choose_region(view, region) do
    view |> element("select#field-aws_region") |> render_change(%{"aws_region" => region})
  end

  defp type_user_name(view, name) do
    view |> element(@name_form) |> render_change(%{"user_name" => name})
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp document(view), do: view |> render() |> LazyHTML.from_fragment()

  defp text_of(view, selector) do
    view |> document() |> LazyHTML.query(selector) |> LazyHTML.text()
  end

  defp attribute_of(view, selector, attribute) do
    view
    |> document()
    |> LazyHTML.query(selector)
    |> Enum.flat_map(&LazyHTML.attribute(&1, attribute))
  end

  defp user_name_input(view), do: attribute_of(view, "input#aws-ses-user-name", "value")

  defp ids_that_keep_typed_text(view) do
    view
    |> attribute_of(~s([phx-update="ignore"][id]), "id")
    # The temporary admin key form is its own form, with its own wrappers.
    |> Enum.reject(&String.starts_with?(&1, "aws-ses-provision-"))
    |> Enum.sort()
  end

  describe "the form fields" do
    test "the Region select comes before the key and the secret", %{conn: conn} do
      view = open_new(conn)

      assert attribute_of(
               view,
               "#field-access_key, #field-secret_key, #field-aws_region",
               "id"
             ) == ["field-aws_region", "field-access_key", "field-secret_key"]
    end
  end

  describe "the tabs" do
    test "a new connection: CloudShell first, the temporary admin key second, by hand third",
         %{conn: conn} do
      view = open_new(conn)

      assert attribute_of(view, "#{@panel} input[type=radio]", "aria-label") == [
               "CloudShell script (recommended)",
               "Temporary admin key",
               "By hand in the console"
             ]

      assert has_element?(view, "#{@panel} [role=tablist]")

      # The radios keep their own role (and so their checked state); the panels
      # are named by their radio.
      refute has_element?(view, "#{@panel} input[role]")

      assert attribute_of(view, "#{@panel} [role=tabpanel]", "aria-labelledby") == [
               "integration-setup-instructions-0-way-cloudshell",
               "integration-setup-instructions-0-way-admin_provision",
               "integration-setup-instructions-0-way-by_hand"
             ]

      for way <- ["cloudshell", "admin_provision", "by_hand"] do
        assert has_element?(
                 view,
                 "#{@panel} [role=tabpanel]#integration-setup-instructions-0-way-#{way}-panel"
               )
      end

      # The first tab is the open one.
      assert has_element?(view, "input#integration-setup-instructions-0-way-cloudshell[checked]")

      refute has_element?(
               view,
               "input#integration-setup-instructions-0-way-admin_provision[checked]"
             )

      refute has_element?(view, "input#integration-setup-instructions-0-way-by_hand[checked]")
    end

    # What this can see: the radios are marked `phx-update="ignore"` and keep their
    # ids, which is what stops a patch from re-checking the first one. That a
    # checked radio then survives a patch is the browser's (morphdom skips an
    # ignored element), and no test here runs one.
    test "the tab radios are kept out of the patches a re-render sends", %{conn: conn} do
      view = open_new(conn)

      for way <- ["cloudshell", "admin_provision", "by_hand"] do
        assert has_element?(
                 view,
                 ~s(input#integration-setup-instructions-0-way-#{way}[type=radio][phx-update="ignore"])
               )
      end

      before = attribute_of(view, "#{@panel} input[type=radio]", "id")
      choose_region(view, "eu-north-1")
      type_user_name(view, "someone")
      assert attribute_of(view, "#{@panel} input[type=radio]", "id") == before
    end

    test "the by-hand tab keeps the policies, the key step and the deep links", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")

      assert has_element?(view, "#aws-ses-policy-setup-json", "arn:aws:sqs:eu-north-1:")
      assert has_element?(view, "#aws-ses-policy-running-json")

      assert text_of(view, "#{@panel} #integration-setup-instructions-0-way-by_hand-panel") =~
               "Application running outside AWS"

      hrefs = attribute_of(view, "#{@panel} a", "href")
      assert "https://console.aws.amazon.com/iam/home#/users/create" in hrefs
    end
  end

  describe "links" do
    test "carry the chosen region", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")

      hrefs = attribute_of(view, "#{@panel} a", "href")

      assert "https://eu-north-1.console.aws.amazon.com/ses/home?region=eu-north-1#/identities" in hrefs

      assert "https://eu-north-1.console.aws.amazon.com/ses/home?region=eu-north-1#/account" in hrefs
    end

    test "are the global console's without a region", %{conn: conn} do
      view = open_new(conn)

      hrefs = attribute_of(view, "#{@panel} a", "href")

      assert "https://console.aws.amazon.com/ses/home#/identities" in hrefs
      assert "https://console.aws.amazon.com/ses/home#/account" in hrefs
      refute Enum.any?(hrefs, &String.contains?(&1, "{"))
    end

    test "open in a new tab without handing over the opener, and the fixed ones are as specified",
         %{conn: conn} do
      view = open_new(conn)

      links = view |> document() |> LazyHTML.query("#{@panel} a")
      assert length(Enum.to_list(links)) >= 6

      for link <- links do
        assert LazyHTML.attribute(link, "target") == ["_blank"]
        assert LazyHTML.attribute(link, "rel") == ["noopener noreferrer"]
      end

      hrefs = attribute_of(view, "#{@panel} a", "href")

      assert "https://us-east-1.console.aws.amazon.com/cloudshell/home?region=us-east-1" in hrefs

      assert "https://docs.aws.amazon.com/ses/latest/dg/creating-identities.html#verify-domain-procedure" in hrefs

      assert "https://docs.aws.amazon.com/ses/latest/dg/request-production-access.html" in hrefs
      assert "https://docs.aws.amazon.com/ses/latest/dg/regions.html" in hrefs
    end
  end

  describe "the CloudShell script" do
    test "asks for the region first: no script, no swap command", %{conn: conn} do
      view = open_new(conn)

      assert has_element?(view, "#aws-ses-cloudshell-no-region", "Choose the region first")
      refute has_element?(view, @script)
      refute has_element?(view, @swap)
      refute render(view) =~ "bash -s"
    end

    test "appears with the region, with the setup policy and the swap command", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")

      refute has_element?(view, "#aws-ses-cloudshell-no-region")

      script = text_of(view, @script)
      assert script =~ "bash -s <<'PHOENIXKIT'"
      assert script =~ ~s(POLICY_NAME="phoenixkit-ses-setup")
      assert script =~ "arn:aws:sqs:eu-north-1:*:"
      assert script =~ "SetupInfrastructure"

      swap = text_of(view, @swap)
      assert swap =~ ~s(--policy-name "phoenixkit-ses-setup")
      assert swap =~ "ReadDeliveryEvents"
      refute swap =~ "SetupInfrastructure"

      assert text_of(view, "#aws-ses-cloudshell") =~ "earlier key stays active"

      # Back to the prompt: the script goes again.
      choose_region(view, "")
      assert has_element?(view, "#aws-ses-cloudshell-no-region")
      refute has_element?(view, @script)
    end

    test "follows the region", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")
      choose_region(view, "ap-southeast-2")

      script = text_of(view, @script)
      assert script =~ "arn:aws:sqs:ap-southeast-2:*:"
      refute script =~ "eu-north-1"
    end

    test "proposes a user name of the site and the connection", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")

      [name] = user_name_input(view)
      assert name =~ ~r/\Aphoenixkit-ses-[a-z0-9-]+-main\z/
      assert text_of(view, @script) =~ ~s(USER_NAME="#{name}")
      assert SetupScript.valid_user_name?(name)
    end

    test "a saved connection's name is in the proposed user name", %{conn: conn} do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("aws_ses", "Shop EU")

      {:ok, _} =
        Integrations.save_setup(uuid, %{
          "access_key" => @key_id,
          "secret_key" => @secret,
          "aws_region" => "eu-north-1"
        })

      {:ok, view, _html} = live(conn, Routes.path("/admin/settings/integrations/#{uuid}"))

      [name] = user_name_input(view)
      assert name =~ ~r/\Aphoenixkit-ses-.+-shop-eu\z/

      # The script is there at once (the saved region), and holds no key.
      script = text_of(view, @script)
      assert script =~ ~s(USER_NAME="#{name}")
      refute render(view) =~ @secret
      refute script =~ @key_id

      # The name can be edited on a saved connection too.
      type_user_name(view, "edited-user")
      assert text_of(view, @script) =~ ~s(USER_NAME="edited-user")
    end

    test "on a new connection the name a region change carried is used, the secret is not kept",
         %{conn: conn} do
      view = open_new(conn)

      view
      |> element("select#field-aws_region")
      |> render_change(%{
        "aws_region" => "eu-north-1",
        "name" => "Shop EU",
        "access_key" => @key_id,
        "secret_key" => @secret
      })

      assert user_name_input(view) |> hd() =~ ~r/-shop-eu\z/
      assert assigns(view).new_name == ""
      assert assigns(view).ses_connection_name == "Shop EU"
      refute render(view) =~ @secret

      refute inspect(:sys.get_state(view.pid), limit: :infinity, printable_limit: :infinity) =~
               @secret
    end
  end

  describe "the IAM user name" do
    test "an edit changes the script and is shown back", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")

      type_user_name(view, "my-ses.user@example")

      assert user_name_input(view) == ["my-ses.user@example"]
      script = text_of(view, @script)
      assert script =~ ~s(USER_NAME="my-ses.user@example")
      assert text_of(view, @swap) =~ ~s(--user-name "my-ses.user@example")
      refute has_element?(view, "#aws-ses-user-name-fallback")
    end

    test "a name the server would not accept falls back to the proposed one, and says so",
         %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")
      [proposed] = user_name_input(view)

      for bad <- ["bad name", ~s(a"; rm -rf ~; "), "$(id)", String.duplicate("a", 65)] do
        type_user_name(view, bad)

        script = text_of(view, @script)
        assert script =~ ~s(USER_NAME="#{proposed}")
        refute script =~ "rm -rf"
        refute script =~ "$(id)"
        assert has_element?(view, "#aws-ses-user-name-fallback", proposed)
        # What was typed stays in the box, to be corrected.
        assert user_name_input(view) == [String.slice(bad, 0, 200)]
      end
    end

    test "an emptied input means the proposed name, with no warning", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")
      [proposed] = user_name_input(view)

      type_user_name(view, "")

      assert text_of(view, @script) =~ ~s(USER_NAME="#{proposed}")
      refute has_element?(view, "#aws-ses-user-name-fallback")
    end

    test "a typed name survives a region change", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")
      type_user_name(view, "my-user")

      choose_region(view, "eu-west-1")

      assert user_name_input(view) == ["my-user"]
      assert text_of(view, @script) =~ ~s(USER_NAME="my-user")
      assert text_of(view, @script) =~ "arn:aws:sqs:eu-west-1:"
    end

    test "an event of another provider, or without a name, changes nothing", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")
      type_user_name(view, "my-user")

      render_hook(view, "ses_user_name_changed", %{"other" => "x"})
      render_hook(view, "ses_user_name_changed", %{"user_name" => 5})

      assert assigns(view).ses_user_name == "my-user"
    end
  end

  describe "what the re-renders leave alone" do
    test "the typed key, secret and connection name stay in their ignored wrappers", %{conn: conn} do
      view = open_new(conn)
      before = ids_that_keep_typed_text(view)

      assert "aws-ses-access_key-new-new-0" in before
      assert "aws-ses-secret_key-new-new-0" in before
      assert "aws-ses-name-new-new-0" in before

      choose_region(view, "eu-north-1")
      type_user_name(view, "my-user")
      type_user_name(view, "another")
      choose_region(view, "eu-west-1")

      # Same ids: the elements are the same, which is what lets the browser keep
      # what was typed in them.
      assert ids_that_keep_typed_text(view) == before

      # The user name form is outside the connection form: typing there is not
      # the connection form's event, and the form's own inputs are not in it.
      refute has_element?(view, "#{@name_form} input[name=access_key]")
      refute has_element?(view, "form#integration-setup-form #aws-ses-user-name")
    end

    test "no secret reaches the page, the assigns or the log from the script's events",
         %{conn: conn} do
      view = open_new(conn)

      # A plain `capture_log/1` is empty here whatever the event carried: see
      # `PhoenixKit.Test.HostDebugLog`.
      log =
        HostDebugLog.capture(fn ->
          view
          |> element("select#field-aws_region")
          |> render_change(%{
            "aws_region" => "eu-north-1",
            "access_key" => @key_id,
            "secret_key" => @secret
          })

          type_user_name(view, "my-user")
        end)

      # The events were logged with their parameters, the secret's name among
      # them, so this is a log the secret could have been in.
      assert log =~ "ses_user_name_changed"
      assert log =~ "aws_region_changed"
      assert log =~ ~s("secret_key" => "[FILTERED]")
      refute log =~ @secret
      refute render(view) =~ @secret
      refute text_of(view, @script) =~ @secret
      refute text_of(view, @script) =~ @key_id
    end
  end

  describe "the swap command" do
    defp seed(name, key_id, region \\ "eu-north-1") do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("aws_ses", name)

      {:ok, _} =
        Integrations.save_setup(uuid, %{
          "access_key" => key_id,
          "secret_key" => @secret,
          "aws_region" => region
        })

      uuid
    end

    test "on a saved connection finds the user from the saved access key, not from a name",
         %{conn: conn} do
      uuid = seed("Shop EU", @key_id)
      {:ok, view, _html} = live(conn, Routes.path("/admin/settings/integrations/#{uuid}"))

      # The key ID is already in the page (the form shows it), so using it adds
      # nothing the page did not show; the secret is not there.
      assert attribute_of(view, ~s(input[name="access_key"]), "value") == [@key_id]

      swap = text_of(view, @swap)

      assert swap =~
               "USER_NAME=$(aws iam get-access-key-last-used --access-key-id #{@key_id} " <>
                 "--query UserName --output text) && "

      assert swap =~ ~s([ "$USER_NAME" != None ])
      assert swap =~ "&& aws iam put-user-policy"

      assert swap =~ ~s(--user-name "$USER_NAME" --query PolicyNames --output text && )

      # What else gives the key rights is listed too (a hand-made user).
      assert String.ends_with?(
               swap,
               ~s(aws iam list-groups-for-user --user-name "$USER_NAME" --query 'Groups[].GroupName' --output text)
             )

      assert swap =~ ~s(--user-name "$USER_NAME")
      refute swap =~ "--user-name \"phoenixkit-ses-"
      refute render(view) =~ @secret

      # Typing another name for the script does not move the swap: it follows the key.
      type_user_name(view, "other-name")
      assert text_of(view, @swap) == swap
      assert text_of(view, @script) =~ ~s(USER_NAME="other-name")
    end

    test "on a saved connection whose key ID is not shaped like one names the user",
         %{conn: conn} do
      uuid = seed("Shop EU", "not a key; rm -rf ~")
      {:ok, view, _html} = live(conn, Routes.path("/admin/settings/integrations/#{uuid}"))

      swap = text_of(view, @swap)
      refute swap =~ "get-access-key-last-used"
      refute swap =~ "rm -rf"
      assert swap =~ ~r/--user-name "phoenixkit-ses-.+-shop-eu"/
    end

    test "on a new connection names the user the script uses", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")
      type_user_name(view, "my-user")

      swap = text_of(view, @swap)
      refute swap =~ "get-access-key-last-used"
      assert swap =~ ~s(--user-name "my-user")
    end
  end

  describe "what is typed survives Create" do
    test "the IAM user name and the connection name go with the page to the saved connection",
         %{conn: conn} do
      AwsHttpRecorder.install(fn request ->
        SESCanned.answer(request, fn _region -> :sandbox end)
      end)

      view = open_new(conn)

      view
      |> element("select#field-aws_region")
      |> render_change(%{"aws_region" => "eu-west-1", "name" => "Shop EU"})

      type_user_name(view, "my-user")

      view
      |> element(~s(form[phx-submit="save_form"]))
      |> render_submit(%{
        "name" => "Shop EU",
        "access_key" => @key_id,
        "secret_key" => @secret,
        "aws_region" => "eu-west-1"
      })

      assert_patch(view)
      assert is_binary(assigns(view).uuid)

      # The same page, now on the saved connection: nothing was forgotten, so a
      # second run of the script names the user it made.
      assert assigns(view).ses_user_name == "my-user"
      assert assigns(view).ses_connection_name == "Shop EU"
      assert user_name_input(view) == ["my-user"]
      assert text_of(view, @script) =~ ~s(USER_NAME="my-user")
    end

    test "an untouched name input leaves the proposed name the one the page had", %{conn: conn} do
      AwsHttpRecorder.install(fn request ->
        SESCanned.answer(request, fn _region -> :sandbox end)
      end)

      view = open_new(conn)

      view
      |> element("select#field-aws_region")
      |> render_change(%{"aws_region" => "eu-west-1", "name" => "Shop EU"})

      [before] = user_name_input(view)

      view
      |> element(~s(form[phx-submit="save_form"]))
      |> render_submit(%{
        "name" => "Shop EU",
        "access_key" => @key_id,
        "secret_key" => @secret,
        "aws_region" => "eu-west-1"
      })

      assert_patch(view)
      assert user_name_input(view) == [before]
    end
  end

  describe "a connection name typed after the region" do
    test "reaches the server when the input loses focus, as its own value only", %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")
      [before] = user_name_input(view)

      assert has_element?(view, ~s(input#field-name[phx-blur="ses_connection_name_blurred"]))

      view |> element("input#field-name") |> render_blur(%{"value" => "Shop EU"})

      assert assigns(view).ses_connection_name == "Shop EU"
      assert assigns(view).new_name == ""
      [after_blur] = user_name_input(view)
      assert after_blur =~ ~r/-shop-eu\z/
      assert after_blur != before

      # The ignored wrapper of the name keeps its id: what is typed is not touched.
      assert "aws-ses-name-new-new-0" in ids_that_keep_typed_text(view)
    end

    # Test Connection and a refused Create put the typed name into the form's own
    # copy, which no later blur writes: the proposal has to follow the last name.
    test "a rename after Test Connection still reaches the proposed user name", %{conn: conn} do
      AwsHttpRecorder.install(fn request ->
        SESCanned.answer(request, fn _region -> :sandbox end)
      end)

      view = open_new(conn)
      choose_region(view, "eu-north-1")

      view
      |> element("form#integration-setup-form")
      |> render_submit(%{
        "_intent" => "test",
        "name" => "First",
        "access_key" => @key_id,
        "secret_key" => @secret,
        "aws_region" => "eu-north-1"
      })

      assert [first] = user_name_input(view)
      assert first =~ ~r/-first\z/

      view |> element("input#field-name") |> render_blur(%{"value" => "Second"})

      assert [second] = user_name_input(view)
      assert second =~ ~r/-second\z/
      assert text_of(view, @script) =~ ~s(USER_NAME="#{second}")
    end

    test "going back to the providers forgets the names: the next form starts empty", %{
      conn: conn
    } do
      view = open_new(conn)
      choose_region(view, "eu-north-1")
      view |> element("input#field-name") |> render_blur(%{"value" => "Shop EU"})
      type_user_name(view, "my-user")

      render_hook(view, "back_to_providers", %{})
      view |> element(~s(button[phx-value-provider="aws_ses"])) |> render_click()
      choose_region(view, "eu-north-1")

      assert assigns(view).ses_connection_name == nil
      assert assigns(view).ses_user_name == nil
      assert [proposed] = attribute_of(view, "input#aws-ses-user-name", "placeholder")
      refute proposed =~ "shop-eu"
      assert text_of(view, @script) =~ ~s(USER_NAME="#{proposed}")
    end

    test "a blur event with other keys reads none of them", %{conn: conn} do
      view = open_new(conn)

      render_hook(view, "ses_connection_name_blurred", %{
        "name" => "From a form",
        "secret_key" => @secret
      })

      assert assigns(view).ses_connection_name == nil

      refute inspect(:sys.get_state(view.pid), limit: :infinity, printable_limit: :infinity) =~
               @secret
    end

    test "a blank value is not remembered, and a saved connection ignores the event",
         %{conn: conn} do
      view = open_new(conn)
      view |> element("input#field-name") |> render_blur(%{"value" => "   "})
      assert assigns(view).ses_connection_name == nil

      uuid = seed("Saved", @key_id)
      {:ok, edit, _html} = live(conn, Routes.path("/admin/settings/integrations/#{uuid}"))

      refute has_element?(edit, "input#field-name[phx-blur]")
      render_hook(edit, "ses_connection_name_blurred", %{"value" => "Other"})
      assert assigns(edit).ses_connection_name == nil
    end

    test "other providers' name inputs have no blur event", %{conn: conn} do
      {:ok, view, _html} = live(conn, @new_path)
      view |> element(~s(button[phx-value-provider="cloudflare_turnstile"])) |> render_click()

      refute has_element?(view, "input#field-name[phx-blur]")
    end
  end

  describe "the user name input shows what is used" do
    test "the proposed name is its placeholder, and emptying it says which name is used",
         %{conn: conn} do
      view = open_new(conn)
      choose_region(view, "eu-north-1")
      [proposed] = user_name_input(view)

      assert attribute_of(view, "input#aws-ses-user-name", "placeholder") == [proposed]
      refute has_element?(view, "#aws-ses-user-name-using")

      type_user_name(view, "")
      assert has_element?(view, "#aws-ses-user-name-using", "Using #{proposed}")
    end
  end

  describe "the policy notice on the by-hand tab" do
    test "sends the reader to the Region select, not to a save that is not needed", %{conn: conn} do
      view = open_new(conn)
      panel = "#integration-setup-instructions-0-way-by_hand-panel"

      assert text_of(view, panel) =~ "Choose the region above"
      refute text_of(view, panel) =~ "No region is saved"

      choose_region(view, "eu-north-1")
      refute text_of(view, panel) =~ "Choose the region above"
    end
  end
end
