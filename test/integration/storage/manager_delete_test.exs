defmodule PhoenixKit.Modules.Storage.ManagerDeleteTest do
  @moduledoc """
  `Manager.delete_file/2` reports success only when every bucket let the
  object go: answering `:ok` because one bucket did left the object on the
  others with no row naming it.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{Bucket, Manager}

  @buckets_cache :phoenix_kit_buckets_cache

  setup do
    :persistent_term.erase(@buckets_cache)
    on_exit(fn -> :persistent_term.erase(@buckets_cache) end)
    n = System.unique_integer([:positive])
    Repo.update_all(Bucket, set: [enabled: false])

    roots =
      for i <- 1..2 do
        root = Path.join(System.tmp_dir!(), "pk_manager_delete_#{n}_#{i}")
        File.mkdir_p!(root)
        on_exit(fn -> File.rm_rf!(root) end)

        {:ok, _} =
          Storage.create_bucket(%{
            name: "manager-delete-#{n}-#{i}",
            provider: "local",
            endpoint: root,
            enabled: true,
            priority: i
          })

        root
      end

    :persistent_term.erase(@buckets_cache)
    %{roots: roots, n: n}
  end

  test "every bucket deleted: :ok", %{roots: roots} do
    for root <- roots, do: File.write!(Path.join(root, "a.bin"), "x")

    assert Manager.delete_file("a.bin") == :ok
    for root <- roots, do: refute(File.exists?(Path.join(root, "a.bin")))
  end

  test "one bucket that cannot delete makes the whole delete an error naming it",
       %{roots: [ok_root, bad_root], n: n} do
    File.write!(Path.join(ok_root, "b.bin"), "x")
    # A non-empty directory at the key: File.rm/1 fails (as root too).
    File.mkdir_p!(Path.join([bad_root, "b.bin", "inner"]))

    assert Manager.delete_file("b.bin") == {:error, {:partial, ["manager-delete-#{n}-2"]}}
    refute File.exists?(Path.join(ok_root, "b.bin"))
  end

  test "no enabled bucket is not a success" do
    Repo.update_all(Bucket, set: [enabled: false])
    :persistent_term.erase(@buckets_cache)

    assert Manager.delete_file("c.bin") == {:error, :no_buckets}
  end
end
