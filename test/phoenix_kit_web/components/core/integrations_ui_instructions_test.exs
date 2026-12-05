defmodule PhoenixKitWeb.Components.Core.IntegrationsUIInstructionsTest do
  @moduledoc """
  `setup_instructions/1` picks its sections by `scope`. A caller that names no
  scope is a personal page (the surface that predates the site/personal split),
  so it must not show the sections written for the admin.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias PhoenixKitWeb.Components.Core.IntegrationsUI

  @provider %{
    instructions: [
      %{title: "For the admin", scopes: [:system], steps: [{"admin step", nil}]},
      %{title: "For the user", scopes: [:personal], steps: [{"user step", nil}]},
      %{title: "For everyone", steps: [{"shared step", nil}]}
    ]
  }

  test "no scope means the personal sections" do
    html = render_component(&IntegrationsUI.setup_instructions/1, provider: @provider)

    assert html =~ "For the user"
    assert html =~ "For everyone"
    refute html =~ "For the admin"
  end

  test "the system scope shows the admin sections instead" do
    html =
      render_component(&IntegrationsUI.setup_instructions/1,
        provider: @provider,
        scope: :system
      )

    assert html =~ "For the admin"
    assert html =~ "For everyone"
    refute html =~ "For the user"
  end

  test "renders no card when every section is for the other surface" do
    provider = %{instructions: [%{title: "Admin only", scopes: [:system], steps: []}]}

    html = render_component(&IntegrationsUI.setup_instructions/1, provider: provider)

    refute html =~ "<details"
    refute html =~ "Admin only"
  end

  describe "a section with policies" do
    alias PhoenixKit.Integrations.Providers

    test "the site form of Amazon SES shows the setup and the running policy" do
      html =
        render_component(&IntegrationsUI.setup_instructions/1,
          provider: Providers.get("aws_ses"),
          scope: :system,
          region: "eu-north-1"
        )

      assert html =~ ~s(id="aws-ses-policy-setup")
      assert html =~ ~s(id="aws-ses-policy-running")
      refute html =~ ~s(id="aws-ses-policy-sending")

      assert html =~ "SetupInfrastructure"
      assert html =~ "arn:aws:sqs:eu-north-1:*:"
      assert html =~ "-email-queue"
      refute html =~ "&lt;region&gt;"
    end

    test "a personal connection gets the sending policy only" do
      html =
        render_component(&IntegrationsUI.setup_instructions/1,
          provider: Providers.get("aws_ses"),
          scope: :personal
        )

      assert html =~ ~s(id="aws-ses-policy-sending")
      refute html =~ ~s(id="aws-ses-policy-setup")
      refute html =~ "SetupInfrastructure"
      refute html =~ "sqs:"
    end

    test "with no region saved the placeholder stays and the reader is told" do
      html =
        render_component(&IntegrationsUI.setup_instructions/1,
          provider: Providers.get("aws_ses"),
          scope: :system
        )

      assert html =~ "arn:aws:sqs:&lt;region&gt;:*:"
      # The forms have the Region select: the reader is sent there.
      assert html =~ "Choose the region above"
      refute html =~ "No region is saved"
    end

    test "the policies on their own, with no region select to point at, keep the saved-region advice" do
      html =
        render_component(&IntegrationsUI.aws_ses_policies/1, policies: [:setup], region: nil)

      assert html =~ "No region is saved"
      refute html =~ "Choose the region above"
    end

    test "the instructions name no permission that nothing calls" do
      html =
        render_component(&IntegrationsUI.setup_instructions/1,
          provider: Providers.get("aws_ses"),
          scope: :system,
          region: "eu-north-1"
        )

      for stale <- [
            "ListQueues",
            "ListTopics",
            "ListConfigurationSets",
            "DescribeRegions",
            "ses:*"
          ] do
        refute html =~ stale
      end
    end

    test "saved names and an id of the caller's replace the derived ones" do
      html =
        render_component(&IntegrationsUI.aws_ses_policies/1,
          policies: [:running],
          region: "eu-north-1",
          id: "account-1-policy",
          names: %{
            queue: "old-email-queue",
            dlq: "old-email-dlq",
            topic: "old-email-events",
            configuration_set: "old-emailing"
          }
        )

      assert html =~ ~s(id="account-1-policy-running")
      assert html =~ "arn:aws:sqs:eu-north-1:*:old-email-queue"
      refute html =~ "SetupInfrastructure"
    end
  end

  describe "ways" do
    alias PhoenixKit.Integrations.Providers

    @ways_provider %{
      instructions: [
        %{
          title: "Get a key",
          ways: [
            %{key: :first, title: "First way", steps: [{"first step", nil}]},
            %{key: :admin, title: "Admin way", scopes: [:system], steps: [{"admin step", nil}]},
            %{key: :user, title: "User way", scopes: [:personal], steps: [{"user step", nil}]}
          ]
        },
        %{
          title: "Only admins",
          scopes: [:system],
          ways: [%{key: :x, title: "X", scopes: [:system]}]
        },
        %{title: "Admin ways only", ways: [%{key: :y, title: "Y", scopes: [:system]}]}
      ]
    }

    test "instructions_for/2 filters the ways by their own scopes, and drops a section left with none" do
      titles = fn scope ->
        for section <- Providers.instructions_for(@ways_provider, scope),
            do: {section.title, Enum.map(section.ways, & &1.key)}
      end

      assert titles.(:system) == [
               {"Get a key", [:first, :admin]},
               {"Only admins", [:x]},
               {"Admin ways only", [:y]}
             ]

      assert titles.(:personal) == [{"Get a key", [:first, :user]}]
    end

    test "a section with steps is untouched" do
      provider = %{instructions: [%{title: "Plain", steps: [{"a step", nil}]}]}

      assert Providers.instructions_for(provider, :system) ==
               [%{title: "Plain", steps: [{"a step", nil}]}]
    end

    test "are rendered as tabs, the first checked, the steps of each in its panel" do
      html =
        render_component(&IntegrationsUI.setup_instructions/1,
          id: "panel",
          provider: @ways_provider,
          scope: :system
        )

      doc = LazyHTML.from_fragment(html)

      assert doc
             |> LazyHTML.query(~s(input[type=radio]))
             |> Enum.flat_map(&LazyHTML.attribute(&1, "aria-label")) ==
               ["First way", "Admin way", "X", "Y"]

      # The radios keep their own role; each panel is named by its radio.
      assert LazyHTML.query(doc, "input[role]") |> Enum.count() == 0

      assert doc
             |> LazyHTML.query(~s([role=tabpanel]))
             |> Enum.flat_map(&LazyHTML.attribute(&1, "aria-labelledby")) ==
               ["panel-0-way-first", "panel-0-way-admin", "panel-1-way-x", "panel-2-way-y"]

      assert LazyHTML.query(doc, "input#panel-0-way-first[checked]") |> Enum.count() == 1
      assert LazyHTML.query(doc, "input#panel-0-way-admin[checked]") |> Enum.count() == 0
      assert LazyHTML.query(doc, "#panel-0-way-first-panel") |> LazyHTML.text() =~ "first step"
      assert LazyHTML.query(doc, "#panel-0-way-admin-panel") |> LazyHTML.text() =~ "admin step"
      refute html =~ "user step"
    end

    test "a way's component that nothing renders leaves its panel empty, not broken" do
      provider = %{
        instructions: [
          %{title: "T", ways: [%{key: :later, title: "Later", component: :not_built}]}
        ]
      }

      html =
        render_component(&IntegrationsUI.setup_instructions/1,
          provider: provider,
          scope: :system,
          provision: %{state: :idle}
        )

      assert html =~ "Later"
      refute html =~ "aws-ses-cloudshell"
      refute html =~ "aws-ses-provision"
    end

    test "the temporary admin key form needs the state of a form that handles it" do
      provider = %{
        instructions: [
          %{title: "T", ways: [%{key: :admin, title: "Admin", component: :admin_provision}]}
        ]
      }

      # A page that has no state for it (the personal form) renders nothing.
      html =
        render_component(&IntegrationsUI.setup_instructions/1, provider: provider, scope: :system)

      assert html =~ "Admin"
      refute html =~ "aws-ses-provision-form"

      provision = %{
        running?: false,
        stage: nil,
        attempt: 0,
        pending: nil,
        outcome: nil,
        copy: nil,
        edit?: false,
        saved_key_id: nil,
        default_connection_name: "Amazon SES"
      }

      html =
        render_component(&IntegrationsUI.setup_instructions/1,
          provider: provider,
          scope: :system,
          region: "eu-north-1",
          provision: provision
        )

      assert html =~ ~s(id="aws-ses-provision-form")
    end
  end

  describe "links of Amazon SES" do
    alias PhoenixKit.Integrations.Providers

    defp hrefs(opts) do
      assigns = Keyword.merge([provider: Providers.get("aws_ses"), scope: :system], opts)

      (&IntegrationsUI.setup_instructions/1)
      |> render_component(assigns)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a")
      |> Enum.flat_map(&LazyHTML.attribute(&1, "href"))
    end

    test "carry a valid region" do
      hrefs = hrefs(region: "ap-southeast-2")

      assert "https://ap-southeast-2.console.aws.amazon.com/ses/home?region=ap-southeast-2#/identities" in hrefs

      assert "https://ap-southeast-2.console.aws.amazon.com/ses/home?region=ap-southeast-2#/account" in hrefs
    end

    test "are clean without one and with a malformed one" do
      for region <- [nil, "", "x.evil.com/", "eu-north-1\n", "EU-NORTH-1", "eu north", "../x"] do
        hrefs = hrefs(region: region)

        assert "https://console.aws.amazon.com/ses/home#/identities" in hrefs, inspect(region)
        assert "https://console.aws.amazon.com/ses/home#/account" in hrefs, inspect(region)

        refute Enum.any?(hrefs, &(String.contains?(&1, "{") or String.contains?(&1, "evil"))),
               inspect(region)

        refute Enum.any?(
                 Enum.filter(hrefs, &String.contains?(&1, "/ses/home")),
                 &String.contains?(&1, "region=")
               ),
               inspect(region)
      end
    end

    test "the fixed ones do not depend on the region" do
      for region <- [nil, "eu-north-1"] do
        hrefs = hrefs(region: region)

        assert "https://us-east-1.console.aws.amazon.com/cloudshell/home?region=us-east-1" in hrefs
        assert "https://console.aws.amazon.com/iam/home#/users/create" in hrefs
      end
    end

    test "every link opens in a new tab with rel noopener noreferrer" do
      html =
        render_component(&IntegrationsUI.setup_instructions/1,
          provider: Providers.get("aws_ses"),
          scope: :system,
          region: "eu-north-1"
        )

      links = html |> LazyHTML.from_fragment() |> LazyHTML.query("a")
      assert Enum.count(links) >= 6

      for link <- links do
        assert LazyHTML.attribute(link, "target") == ["_blank"]
        assert LazyHTML.attribute(link, "rel") == ["noopener noreferrer"]
      end
    end
  end

  describe "the script of Amazon SES" do
    alias PhoenixKit.AWS.SetupScript
    alias PhoenixKit.Integrations.Providers

    defp render_ses(opts) do
      render_component(
        &IntegrationsUI.setup_instructions/1,
        Keyword.merge([provider: Providers.get("aws_ses"), scope: :system], opts)
      )
    end

    test "without a script the tab says to choose the region first" do
      html = render_ses(region: nil, script: nil)

      assert html =~ "Choose the region first"
      refute html =~ "aws-ses-cloudshell-script"
    end

    test "with one it is shown with a copy button, the swap command and the name input" do
      html =
        render_ses(
          region: "eu-north-1",
          script: "echo hello",
          swap: "echo swap",
          user_name: "my-user"
        )

      doc = LazyHTML.from_fragment(html)

      assert LazyHTML.query(doc, "pre#aws-ses-cloudshell-script") |> LazyHTML.text() ==
               "echo hello"

      assert LazyHTML.query(doc, "pre#aws-ses-cloudshell-swap-command") |> LazyHTML.text() ==
               "echo swap"

      assert html =~ ~s(data-pk-copy-from="aws-ses-cloudshell-script")
      assert html =~ ~s(data-pk-copy-from="aws-ses-cloudshell-swap-command")

      # Under the command: what it replaces, and what to do with a policy by hand.
      assert LazyHTML.query(doc, "#aws-ses-cloudshell-swap-note") |> LazyHTML.text() =~
               "This replaces the inline policy phoenixkit-ses-setup."

      assert LazyHTML.query(doc, "input#aws-ses-user-name") |> LazyHTML.attribute("value") == [
               "my-user"
             ]

      refute html =~ "Choose the region first"
    end

    test "the swap command says it assumes the project title has not changed" do
      html = render_ses(region: "eu-north-1", script: "echo hello", swap: "echo swap")

      assert html
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("#aws-ses-cloudshell-swap-note")
             |> LazyHTML.text() =~ "has not changed since Setup Infrastructure"
    end

    test "the names given are the ones of every policy on the panel: setup, running and by hand" do
      names = %{
        queue: "given-email-queue",
        dlq: "given-email-dlq",
        topic: "given-email-events",
        configuration_set: "given-emailing"
      }

      html = render_ses(region: "eu-north-1", script: "echo hello", names: names)

      doc = LazyHTML.from_fragment(html)

      for kind <- ["setup", "running"] do
        text = doc |> LazyHTML.query("#aws-ses-policy-#{kind}-json") |> LazyHTML.text()
        assert text =~ "arn:aws:sqs:eu-north-1:*:given-email-queue", kind
        assert text =~ "arn:aws:sqs:eu-north-1:*:given-email-dlq", kind
      end
    end

    test "the script is shown as text: markup in it is escaped" do
      html = render_ses(region: "eu-north-1", script: "<script>alert(1)</script>")

      refute html =~ "<script>alert(1)</script>"
      assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    end

    test "no swap, no note about it" do
      refute render_ses(region: "eu-north-1", script: "echo hello", swap: nil) =~
               "aws-ses-cloudshell-swap-note"
    end

    test "the by-hand steps name the inline policy, the name the swap replaces" do
      system = render_ses(scope: :system, region: "eu-north-1")
      personal = render_ses(scope: :personal)

      assert system =~ "inline policy named <code"
      assert system =~ "phoenixkit-ses-setup"
      assert personal =~ "phoenixkit-ses-sending"

      for provider <- [Providers.get("aws_ses")],
          {scope, name} <- [
            system: SetupScript.policy_name(:system),
            personal: SetupScript.policy_name(:personal)
          ] do
        by_hand =
          provider
          |> Providers.instructions_for(scope)
          |> Enum.flat_map(&Map.get(&1, :ways, []))
          |> Enum.find(&(&1.key == :by_hand))

        assert Enum.any?(by_hand.steps, fn {step, _} -> step =~ "named `#{name}`" end)
      end
    end

    test "a personal connection has CloudShell and by hand, no swap" do
      html = render_ses(scope: :personal, script: "echo hello")

      assert html =~ "CloudShell script (recommended)"
      assert html =~ "By hand in the console"
      refute html =~ "aws-ses-cloudshell-swap"
    end

    test "other providers show no script" do
      html =
        render_component(&IntegrationsUI.setup_instructions/1,
          provider: Providers.get("cloudflare_turnstile"),
          scope: :system
        )

      refute html =~ "aws-ses-cloudshell"
      refute html =~ ~s(type="radio")
    end
  end

  describe "the ways of every provider" do
    alias PhoenixKit.Integrations.Providers

    test "no two ways kept for a surface share a key (the key makes the tab's DOM id)" do
      for provider <- Providers.all(), scope <- [:system, :personal] do
        for %{ways: ways} <- Providers.instructions_for(provider, scope) do
          keys = Enum.map(ways, & &1.key)
          assert keys == Enum.uniq(keys), "#{provider.key} #{scope}: #{inspect(keys)}"
        end
      end
    end
  end

  describe "the user name input" do
    alias PhoenixKit.Integrations.Providers

    defp name_panel(opts) do
      (&IntegrationsUI.setup_instructions/1)
      |> render_component(
        Keyword.merge(
          [
            provider: Providers.get("aws_ses"),
            scope: :system,
            region: "eu-north-1",
            script: "echo"
          ],
          opts
        )
      )
      |> LazyHTML.from_fragment()
    end

    test "has the proposed name as its placeholder" do
      doc = name_panel(user_name: "mine", user_name_default: "phoenixkit-ses-x-main")

      assert LazyHTML.query(doc, "input#aws-ses-user-name") |> LazyHTML.attribute("placeholder") ==
               ["phoenixkit-ses-x-main"]

      assert LazyHTML.query(doc, "#aws-ses-user-name-using") |> Enum.count() == 0
    end

    test "says which name is used when it is emptied" do
      doc = name_panel(user_name: "  ", user_name_default: "phoenixkit-ses-x-main")

      assert LazyHTML.query(doc, "#aws-ses-user-name-using") |> LazyHTML.text() =~
               "Using phoenixkit-ses-x-main"
    end
  end
end
