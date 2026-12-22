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

  test "partition/1 and commercial?/1" do
    for region <- ~w(us-east-1 eu-central-2 ap-southeast-5 il-central-1 mx-central-1) do
      assert Region.partition(region) == "aws"
      assert Region.commercial?(region)
    end

    for {region, partition} <- [
          {"us-gov-east-1", "aws-us-gov"},
          {"cn-northwest-1", "aws-cn"},
          {"eusc-de-east-1", "aws-eusc"},
          {"us-iso-east-1", "aws-iso"},
          {"us-isob-east-1", "aws-iso-b"}
        ] do
      assert Region.partition(region) == partition
      refute Region.commercial?(region)
    end

    # Not a region at all: no partition of its own, and never commercial.
    for bad <- ["", nil, 5, "REGION", "x.evil.com/", "eu-north-1\n"] do
      assert Region.partition(bad) == "aws"
      refute Region.commercial?(bad)
    end
  end

  test "dns_suffix/1 follows the partition" do
    assert Region.dns_suffix("eu-north-1") == "amazonaws.com"
    assert Region.dns_suffix("us-gov-west-1") == "amazonaws.com"
    assert Region.dns_suffix("cn-north-1") == "amazonaws.com.cn"
    assert Region.dns_suffix("eusc-de-east-1") == "amazonaws.eu"
    assert Region.dns_suffix("us-iso-east-1") == "c2s.ic.gov"
    assert Region.dns_suffix("us-isob-east-1") == "sc2s.sgov.gov"
    assert Region.dns_suffix("us-isof-east-1") == "csp.hci.ic.gov"
    assert Region.dns_suffix("eu-isoe-west-1") == "cloud.adc-e.uk"

    # Not a region: the commercial suffix, as partition/1 answers "aws".
    assert Region.dns_suffix("") == "amazonaws.com"
    assert Region.dns_suffix(nil) == "amazonaws.com"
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
