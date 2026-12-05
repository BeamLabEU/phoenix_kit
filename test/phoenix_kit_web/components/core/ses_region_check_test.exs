defmodule PhoenixKitWeb.Components.Core.SESRegionCheckTest do
  use ExUnit.Case, async: true

  alias PhoenixKitWeb.Components.Core.SESRegionCheck

  defp result(status, error, account \\ nil),
    do: %{region: "eu-west-1", status: status, account: account, error: error}

  describe "status_label/1" do
    test "a region AWS did not answer is told apart from one with no answer at all" do
      plain = SESRegionCheck.status_label(result(:no_answer, :unreachable))
      busy = SESRegionCheck.status_label(result(:no_answer, :throttled))
      aws = SESRegionCheck.status_label(result(:no_answer, {:aws, "InternalFailure"}))

      assert plain == "No answer"
      assert busy == "No answer (AWS busy, try again)"
      assert aws == "No answer (AWS error)"
      assert length(Enum.uniq([plain, busy, aws])) == 3
    end

    test "the other statuses keep their words, and an inferred one says so" do
      assert SESRegionCheck.status_label(result(:production, nil, %{exact?: true})) ==
               "Production"

      assert SESRegionCheck.status_label(result(:sandbox, nil, %{exact?: false})) ==
               "Sandbox (probably)"

      assert SESRegionCheck.status_label(result(:denied, nil)) == "Access denied"
    end
  end

  describe "the table" do
    import Phoenix.LiveViewTest, only: [render_component: 2]

    @account %{
      production?: true,
      sending_enabled?: true,
      enforcement: "HEALTHY",
      max_24h: 50_000.0,
      max_rate: 14.0,
      sent_24h: 0.0,
      verified: [],
      verified_truncated?: false,
      verified_read?: true,
      exact?: true
    }

    defp table(results) do
      render_component(&SESRegionCheck.region_check/1,
        probe: %{results: results, error: nil, notice: nil, auto_selected: nil},
        probing: false
      )
    end

    test "an account under review is production, with a link to where AWS says why" do
      html = table([result(:production, nil, %{@account | enforcement: "PROBATION"})])

      assert html =~ "badge-success"
      refute html =~ "Paused"
      assert html =~ "Under review by AWS: open the account dashboard"
      assert html =~ "https://eu-west-1.console.aws.amazon.com/ses/home?region=eu-west-1#/account"
    end

    test "a denied row says what was refused and that sending may still work" do
      html = table([result(:denied, :access_denied)])

      assert html =~ "This key may not read the SES account here"
      assert html =~ "Sending may still work."
      refute html =~ "does not allow SES here"
    end

    test "identities the key may not list are said to be unreadable, not absent" do
      html = table([result(:production, nil, %{@account | verified_read?: false})])
      assert html =~ "Not readable with this key"

      refute table([result(:production, nil, @account)]) =~ "Not readable with this key"
    end
  end
end
