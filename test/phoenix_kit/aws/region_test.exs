defmodule PhoenixKit.AWS.RegionTest do
  use ExUnit.Case, async: true

  alias PhoenixKit.AWS.Region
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
end
