defmodule PhoenixKit.Utils.JsonTest do
  use ExUnit.Case, async: true

  alias PhoenixKit.Utils.Json

  describe "encode_pretty!/1" do
    test "indents nested maps and lists with 2 spaces" do
      assert Json.encode_pretty!(%{"a" => 1}) == "{\n  \"a\": 1\n}"

      assert Json.encode_pretty!(%{"a" => [1, 2]}) ==
               "{\n  \"a\": [\n    1,\n    2\n  ]\n}"
    end

    test "renders empty maps and lists compactly, not as multi-line" do
      assert Json.encode_pretty!(%{}) == "{}"
      assert Json.encode_pretty!([]) == "[]"

      assert Json.encode_pretty!(%{"empty" => %{}, "list" => []}) ==
               "{\n  \"empty\": {},\n  \"list\": []\n}"
    end

    test "output round-trips through JSON.decode!/1 back to the original term" do
      term = %{
        "path" => "/about",
        "nested" => %{"a" => 1, "b" => [1, "two", nil, true, %{"c" => 3.5}]},
        "empty_list" => [],
        "empty_map" => %{}
      }

      assert term |> Json.encode_pretty!() |> JSON.decode!() == term
    end

    test "atom keys are stringified, matching JSON.encode!/1's own behavior" do
      assert Json.encode_pretty!(%{key: "value"}) == "{\n  \"key\": \"value\"\n}"
    end

    test "a struct is written by its encoder" do
      assert Json.encode_pretty!(%{"on" => ~D[2026-01-02], "sum" => Decimal.new("1.50")}) ==
               "{\n  \"on\": \"2026-01-02\",\n  \"sum\": \"1.50\"\n}"
    end
  end

  describe "encode/1" do
    test "answers the JSON" do
      assert Json.encode(%{"a" => nil}) == {:ok, ~s({"a":null})}
    end

    test "answers an error for what JSON cannot carry, however deep" do
      for bad <- [<<255>>, {1, 2}, self(), URI.parse("/a")] do
        assert {:error, %_{}} = Json.encode(%{"a" => [bad]})
      end
    end
  end

  describe "encode_html_safe!/1" do
    test "no string can close the script tag, and the value is unchanged" do
      value = %{"</script><!--" => "a & b\u2028\u2029"}
      json = Json.encode_html_safe!(value)

      refute json =~ ~r/[<>&\x{2028}\x{2029}]/u
      assert JSON.decode!(json) == value
    end
  end
end
