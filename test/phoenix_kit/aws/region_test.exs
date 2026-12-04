defmodule PhoenixKit.AWS.RegionTest do
  use ExUnit.Case, async: true

  alias PhoenixKit.AWS.Region

  doctest PhoenixKit.AWS.Region
  alias PhoenixKit.Integrations.Validators

  test "valid?/1 accepts region shapes, sovereign prefixes included" do
    for good <- ~w(us-east-1 ap-southeast-3 il-central-1 us-gov-west-1 eusc-de-east-1) do
      assert Region.valid?(good), good
    end
  end

  test "valid?/1 refuses anything else, a trailing newline included" do
    for bad <- [
          "",
          "eu central",
          "EU-CENTRAL-1",
          "x.evil.com:8443#",
          "eu-central-",
          "eu-central-1\n",
          nil,
          1
        ] do
      refute Region.valid?(bad), inspect(bad)
    end
  end

  test "Validators.valid_aws_region?/1 is the same check" do
    for region <- ["eu-central-2", "eu-central-2\n", "", nil] do
      assert Validators.valid_aws_region?(region) == Region.valid?(region)
    end
  end

  test "console_host/1 and region_query/1 carry only a valid region" do
    assert Region.console_host("eu-north-1") == "eu-north-1.console.aws.amazon.com"
    assert Region.region_query("eu-north-1") == "?region=eu-north-1"

    for bad <- ["", nil, 5, "x.evil.com/", "eu-north-1\n", "EU-NORTH-1", "eu north", "a@b-1"] do
      assert Region.console_host(bad) == "console.aws.amazon.com", inspect(bad)
      assert Region.region_query(bad) == "", inspect(bad)
    end
  end
end
