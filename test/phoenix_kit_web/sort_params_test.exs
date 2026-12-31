defmodule PhoenixKitWeb.SortParamsTest do
  use ExUnit.Case, async: true

  alias PhoenixKitWeb.SortParams

  doctest SortParams

  @fields [:name, :email, :inserted_at]

  describe "parse/3" do
    test "reads a valid field and direction" do
      assert SortParams.parse(%{"sort_by" => "email", "sort_dir" => "desc"}, @fields) ==
               %{by: :email, dir: :desc}
    end

    test "falls back to the default for an unknown or missing field" do
      opts = [default: {:inserted_at, :desc}]

      assert SortParams.parse(%{}, @fields, opts) == %{by: :inserted_at, dir: :desc}

      assert SortParams.parse(%{"sort_by" => "hashed_password"}, @fields, opts) ==
               %{by: :inserted_at, dir: :desc}

      assert SortParams.parse(%{"sort_by" => ["name"]}, @fields, opts) ==
               %{by: :inserted_at, dir: :desc}
    end

    test "a bad direction is the default's for the default field, else ascending" do
      opts = [default: {:inserted_at, :desc}]

      assert SortParams.parse(%{"sort_dir" => "sideways"}, @fields, opts).dir == :desc

      assert SortParams.parse(%{"sort_by" => "name", "sort_dir" => "x"}, @fields, opts).dir ==
               :asc
    end

    test "without a default, the first field ascending" do
      assert SortParams.parse(%{}, @fields) == %{by: :name, dir: :asc}
      assert SortParams.parse(%{}, @fields, default: :email) == %{by: :email, dir: :asc}
    end

    test "never makes an atom from a param" do
      param = "sort_params_test_never_an_atom_#{System.unique_integer([:positive])}"
      SortParams.parse(%{"sort_by" => param}, @fields)

      assert_raise ArgumentError, fn -> String.to_existing_atom(param) end
    end

    test "custom param names" do
      assert SortParams.parse(%{"sort" => "email", "dir" => "desc"}, @fields,
               by_key: "sort",
               dir_key: "dir"
             ) == %{by: :email, dir: :desc}
    end

    test "string fields come back as strings" do
      assert SortParams.parse(%{"sort_by" => "ext:42"}, ["name", "ext:42"]) ==
               %{by: "ext:42", dir: :asc}
    end

    test "a map translates the URL word into the field" do
      fields = %{"added" => :inserted_at, "name" => :name}

      assert SortParams.parse(%{"sort_by" => "added"}, fields).by == :inserted_at
      # The first key, sorted, without a default.
      assert SortParams.parse(%{}, fields).by == :inserted_at
    end

    test "a function decides open-ended keys" do
      fields = fn
        "ext:" <> id when byte_size(id) > 0 -> {:ext, id}
        "name" -> :name
        _ -> nil
      end

      assert SortParams.parse(%{"sort_by" => "ext:7"}, fields, default: :name).by == {:ext, "7"}
      assert SortParams.parse(%{"sort_by" => "ext:"}, fields, default: :name).by == :name

      assert_raise ArgumentError, ~r/needs a :default/, fn -> SortParams.parse(%{}, fields) end
    end

    test "a crafted list or map param names no field, tuple fields included" do
      opts = [default: {:inserted_at, :desc}]

      # A nameless field never matches a nameless param through nil == nil.
      assert SortParams.parse(%{"sort_by" => ["name"]}, [{:ext, "7"}, :name], opts) ==
               %{by: :inserted_at, dir: :desc}

      assert SortParams.parse(%{"sort_by" => %{"x" => 1}}, [{:ext, "7"}, :name], opts) ==
               %{by: :inserted_at, dir: :desc}

      assert SortParams.parse(%{"sort_by" => %{"x" => 1}}, %{"added" => :inserted_at}, opts) ==
               %{by: :inserted_at, dir: :desc}
    end
  end

  describe "dir/2" do
    test "accepts strings in any case and atoms" do
      assert SortParams.dir("asc") == :asc
      assert SortParams.dir(" Desc ") == :desc
      assert SortParams.dir(:desc) == :desc
      assert SortParams.dir("up", :desc) == :desc
      assert SortParams.dir(nil) == :asc
    end
  end

  describe "toggle/4" do
    test "flips the active column" do
      assert SortParams.toggle(%{by: :name, dir: :desc}, "name", @fields) == %{
               by: :name,
               dir: :asc
             }
    end

    test "an atom sort and a string click are the same column" do
      assert SortParams.toggle(%{by: "email", dir: :asc}, :email, @fields) ==
               %{by: :email, dir: :desc}
    end

    test "another column starts ascending, or in its own first direction" do
      assert SortParams.toggle(%{by: :name, dir: :desc}, "email", @fields) ==
               %{by: :email, dir: :asc}

      assert SortParams.toggle(%{by: :name, dir: :asc}, "inserted_at", @fields,
               initial_dir: %{inserted_at: :desc}
             ) == %{by: :inserted_at, dir: :desc}

      assert SortParams.toggle(nil, "email", @fields, initial_dir: fn _ -> :desc end) ==
               %{by: :email, dir: :desc}

      assert SortParams.toggle(nil, "email", @fields, initial_dir: :desc).dir == :desc
    end

    test "a click naming no column leaves the sort alone" do
      sort = %{by: :name, dir: :asc}

      assert SortParams.toggle(sort, "password", @fields) == sort
      assert SortParams.toggle(sort, nil, @fields) == sort
      assert SortParams.toggle(sort, %{"evil" => 1}, @fields) == sort
    end

    test "a tuple field matches its own tuple, not the first nameless field" do
      fields = [{:ext, "7"}, {:ext, "8"}, :name]
      sort = %{by: {:ext, "8"}, dir: :asc}

      assert SortParams.toggle(sort, {:ext, "8"}, fields) == %{by: {:ext, "8"}, dir: :desc}
      assert SortParams.toggle(sort, {:ext, "7"}, fields) == %{by: {:ext, "7"}, dir: :asc}
      assert SortParams.toggle(sort, ["ext"], fields) == sort
    end
  end

  describe "map and function fields" do
    test "a header naming the field itself toggles an aliased map field" do
      fields = %{"added" => :inserted_at, "name" => :name}
      sort = SortParams.parse(%{"sort_by" => "added"}, fields)

      assert SortParams.toggle(sort, "inserted_at", fields) == %{by: :inserted_at, dir: :desc}
      assert SortParams.toggle(sort, "added", fields) == %{by: :inserted_at, dir: :desc}
    end

    test "a function field that is not an atom still flips, and to_params says why it can't write it" do
      fields = fn
        "ext:" <> id -> {:ext, id}
        "name" -> :name
        _ -> nil
      end

      sort = SortParams.parse(%{"sort_by" => "ext:7"}, fields, default: :name)
      assert SortParams.toggle(sort, "ext:7", fields) == %{by: {:ext, "7"}, dir: :desc}

      assert_raise ArgumentError, ~r/cannot write/, fn ->
        SortParams.to_params(sort, fields: fields)
      end

      assert SortParams.to_params(sort, fields: %{"ext:7" => {:ext, "7"}})["sort_by"] == "ext:7"

      assert_raise ArgumentError, ~r/cannot write/, fn ->
        SortParams.to_params(sort, fields: %{"name" => :name})
      end
    end

    test "nil params are no params" do
      assert SortParams.parse(nil, @fields) == SortParams.parse(%{}, @fields)
    end
  end

  describe "to_params/2" do
    test "round-trips through parse/3" do
      sort = %{by: :email, dir: :desc}
      assert sort |> SortParams.to_params() |> SortParams.parse(@fields) == sort
    end

    test "uses the map's URL word and custom keys" do
      assert SortParams.to_params(%{by: :inserted_at, dir: :asc},
               fields: %{"added" => :inserted_at},
               by_key: "sort",
               dir_key: "dir"
             ) == %{"sort" => "added", "dir" => "asc"}
    end
  end
end
