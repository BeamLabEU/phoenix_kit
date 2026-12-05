defmodule PhoenixKit.AWS.SESRegionsExtraTest do
  # async: false -- the host's extra regions are application config, which is global.
  use ExUnit.Case, async: false

  alias PhoenixKit.AWS.SESRegions

  setup do
    on_exit(fn -> Application.delete_env(:phoenix_kit, :ses_extra_regions) end)
  end

  test "a host names regions the list lacks: they are listed last, known and named" do
    Application.put_env(:phoenix_kit, :ses_extra_regions, [
      {"us-gov-west-1", "AWS GovCloud (US-West)"},
      "eu-north-2"
    ])

    assert length(SESRegions.list()) == 34

    assert Enum.take(SESRegions.list(), -2) == [
             {"us-gov-west-1", "AWS GovCloud (US-West)"},
             {"eu-north-2", "eu-north-2"}
           ]

    assert SESRegions.known?("us-gov-west-1")
    assert SESRegions.known?("eu-north-2")
    assert SESRegions.name("us-gov-west-1") == "AWS GovCloud (US-West)"
    assert "eu-north-2" in SESRegions.codes()

    # The built-in ones are untouched.
    assert SESRegions.name("eu-central-2") == "Europe (Zurich)"
    refute SESRegions.known?("us-gov-east-1")
  end

  # A region goes into a hostname: nothing malformed gets in through the config.
  test "an entry that is not shaped like a region, or not an entry at all, is ignored" do
    Application.put_env(:phoenix_kit, :ses_extra_regions, [
      {"eu-west-1.evil.example", "Evil"},
      "eu-west-1\n",
      {"us-gov-west-1", :not_a_name},
      nil,
      42
    ])

    assert length(SESRegions.list()) == 32
    refute SESRegions.known?("eu-west-1.evil.example")
    refute SESRegions.known?("us-gov-west-1")
  end

  test "a built-in region named again keeps its own name and is listed once" do
    Application.put_env(:phoenix_kit, :ses_extra_regions, [
      {"eu-west-1", "Mine"},
      "us-gov-west-1",
      "us-gov-west-1"
    ])

    assert SESRegions.name("eu-west-1") == "Europe (Ireland)"
    assert Enum.count(SESRegions.codes(), &(&1 == "eu-west-1")) == 1
    assert Enum.count(SESRegions.codes(), &(&1 == "us-gov-west-1")) == 1
  end

  test "a single entry outside a list works" do
    Application.put_env(:phoenix_kit, :ses_extra_regions, "us-gov-west-1")
    assert SESRegions.known?("us-gov-west-1")
  end
end
