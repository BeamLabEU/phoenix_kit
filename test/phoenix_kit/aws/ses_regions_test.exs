defmodule PhoenixKit.AWS.SESRegionsTest do
  use ExUnit.Case, async: true

  alias PhoenixKit.AWS.SESRegions
  alias PhoenixKit.Integrations.Validators

  test "lists the 32 regions with an SES endpoint, each once" do
    assert length(SESRegions.list()) == 32
    assert SESRegions.codes() == Enum.map(SESRegions.list(), &elem(&1, 0))
    assert SESRegions.codes() == Enum.uniq(SESRegions.codes())
  end

  test "every code is shaped like a region and every region has a name" do
    for {code, name} <- SESRegions.list() do
      assert Validators.valid_aws_region?(code)
      assert is_binary(name) and name != ""
    end
  end

  test "name/1 and known?/1" do
    assert SESRegions.name("eu-central-2") == "Europe (Zurich)"
    assert SESRegions.name("sa-east-1") == "South America (São Paulo)"
    assert SESRegions.name("us-gov-west-1") == nil
    assert SESRegions.name(nil) == nil

    assert SESRegions.known?("il-central-1")
    refute SESRegions.known?("us-gov-west-1")
    refute SESRegions.known?("eu-central-2.evil.com")
    refute SESRegions.known?(nil)
  end
end
