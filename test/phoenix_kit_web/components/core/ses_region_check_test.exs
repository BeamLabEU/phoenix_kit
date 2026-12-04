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
end
