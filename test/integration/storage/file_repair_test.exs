defmodule PhoenixKit.Modules.Storage.FileRepairTest do
  @moduledoc """
  "Fix all issues": a copy that is gone or whose bytes differ is copied back from
  another bucket's good one, or, when no good copy is left, a size is made again
  from the original; an original with no good copy is reported as unrecoverable
  and nothing is made from it.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.Bucket
  alias PhoenixKit.Modules.Storage.FileInstance
  alias PhoenixKit.Modules.Storage.FileLocation
  alias PhoenixKit.Modules.Storage.FileRepair
  alias PhoenixKit.Modules.Storage.FileReport
  alias PhoenixKit.Modules.Storage.Manager
  alias PhoenixKit.Modules.Storage.ProcessFileJob
  alias PhoenixKit.Modules.Storage.Profiles
  alias PhoenixKit.Modules.Storage.Providers.Local
  alias PhoenixKit.Users.Auth

  @moduletag :tmp_dir
  @buckets_cache :phoenix_kit_buckets_cache

  unless System.find_executable("convert") && System.find_executable("identify"),
    do: @moduletag(skip: "ImageMagick (convert, identify) is not installed")

  setup %{tmp_dir: tmp} do
    :persistent_term.erase(@buckets_cache)
    n = System.unique_integer([:positive])

    # Only this test's buckets: the seeded default one outlasts the test.
    Repo.update_all(Bucket, set: [enabled: false])
    on_exit(fn -> :persistent_term.erase(@buckets_cache) end)

    {:ok, user} =
      Auth.register_user(%{
        "email" => "repair-#{n}@example.com",
        "password" => "ValidPassword123!"
      })

    %{n: n, tmp: tmp, user: user}
  end

  defp bucket!(tmp, name) do
    {:ok, bucket} =
      Storage.create_bucket(%{
        name: "#{name}-#{System.unique_integer([:positive])}",
        provider: "local",
        endpoint: Path.join(tmp, name),
        enabled: true,
        priority: 0
      })

    bucket
  end

  defp upload!(tmp, user) do
    path = Path.join(tmp, "photo-#{System.unique_integer([:positive])}.jpg")

    {_, 0} =
      System.cmd("convert", ["-size", "1200x800", "plasma:fractal", path], stderr_to_stdout: true)

    sha = :sha256 |> :crypto.hash(File.read!(path)) |> Base.encode16(case: :lower)

    file =
      case Storage.store_file_in_buckets(path, "image", user.uuid, sha, "jpg", "photo.jpg") do
        {:ok, file} -> file
        {:ok, file, _} -> file
      end

    :ok =
      ProcessFileJob.perform(%Oban.Job{
        args: %{"file_uuid" => file.uuid, "filename" => "photo.jpg"}
      })

    Storage.get_file(file.uuid)
  end

  defp object(bucket, file, name) do
    instance = Storage.get_file_instance_by_name(file.uuid, name)
    Path.join(Local.root(bucket), instance.file_name)
  end

  defp kinds(actions), do: for(%{name: n, kind: k} <- actions, k != :reconciled, do: {n, k})

  # The upload API recorded an MD5 on the original's row before SHA-256.
  describe "an original row that records an MD5 sum" do
    defp record_md5!(file, bytes) do
      sum = :md5 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

      Repo.update_all(
        from(i in FileInstance,
          where: i.file_uuid == ^file.uuid and i.variant_name == "original"
        ),
        set: [checksum: sum]
      )

      sum
    end

    defp original_results(file),
      do: for(%{name: "original", result: result} <- FileReport.verify(file), do: result)

    test "matches an intact copy, which a repair leaves alone", ctx do
      bucket = bucket!(ctx.tmp, "solo")
      file = upload!(ctx.tmp, ctx.user)
      path = object(bucket, file, "original")
      record_md5!(file, File.read!(path))
      before = File.stat!(path, time: :posix).mtime

      assert original_results(file) == [:ok]
      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert kinds(actions) == []
      assert File.stat!(path, time: :posix).mtime == before
    end

    test "has its MD5 computed only when asked for", ctx do
      bucket = bucket!(ctx.tmp, "solo")
      file = upload!(ctx.tmp, ctx.user)
      key = Storage.get_file_instance_by_name(file.uuid, "original").file_name
      bytes = File.read!(object(bucket, file, "original"))
      md5 = :md5 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

      assert {:ok, read} = Manager.checksum_in(bucket, key)
      refute Map.has_key?(read, :md5)
      assert {:ok, %{md5: ^md5}} = Manager.checksum_in(bucket, key, md5: true)
    end

    test "matches when the sum is written in capitals", ctx do
      bucket = bucket!(ctx.tmp, "solo")
      file = upload!(ctx.tmp, ctx.user)
      sum = record_md5!(file, File.read!(object(bucket, file, "original")))

      Repo.update_all(
        from(i in FileInstance,
          where: i.file_uuid == ^file.uuid and i.variant_name == "original"
        ),
        set: [checksum: String.upcase(sum)]
      )

      assert original_results(file) == [:ok]
      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert kinds(actions) == []
    end

    test "tells a tampered copy from a good one, and copies the good one back", ctx do
      a = bucket!(ctx.tmp, "a")
      b = bucket!(ctx.tmp, "b")
      {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
      file = upload!(ctx.tmp, ctx.user)
      good = File.read!(object(b, file, "original"))
      sum = record_md5!(file, good)
      File.write!(object(a, file, "original"), "tampered")

      tampered = :md5 |> :crypto.hash("tampered") |> Base.encode16(case: :lower)
      assert {:mismatch, sum, tampered} in original_results(file)
      assert :ok in original_results(file)

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert {"original", :restored} in kinds(actions)
      assert File.read!(object(a, file, "original")) == good
    end

    test "finds a good copy that no record names", ctx do
      a = bucket!(ctx.tmp, "a")
      file = upload!(ctx.tmp, ctx.user)
      good = File.read!(object(a, file, "original"))
      record_md5!(file, good)
      other = bucket!(ctx.tmp, "other")
      File.mkdir_p!(Path.dirname(object(other, file, "original")))
      File.write!(object(other, file, "original"), good)
      File.write!(object(a, file, "original"), "tampered")

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      refute {"original", :unrecoverable} in kinds(actions)
      assert File.read!(object(a, file, "original")) == good
    end
  end

  test "one bucket: a deleted size and a tampered size are made again", ctx do
    bucket = bucket!(ctx.tmp, "solo")
    file = upload!(ctx.tmp, ctx.user)
    assert FileReport.all_ok?(FileReport.verify(file))

    File.rm!(object(bucket, file, "medium"))
    File.write!(object(bucket, file, "large"), "tampered")
    refute FileReport.all_ok?(FileReport.verify(file))

    assert {:ok, %{actions: actions, verification: verification}} = FileRepair.repair(file)

    assert {"medium", :regenerated} in kinds(actions)
    assert {"large", :regenerated} in kinds(actions)
    assert FileReport.all_ok?(verification)
    assert FileReport.all_ok?(FileReport.verify(Storage.get_file(file.uuid)))
  end

  test "one bucket: a damaged original has no copy to go back to, and nothing is made from it",
       ctx do
    bucket = bucket!(ctx.tmp, "solo")
    file = upload!(ctx.tmp, ctx.user)

    File.write!(object(bucket, file, "original"), "tampered")

    assert {:ok, %{actions: actions, verification: verification}} = FileRepair.repair(file)

    assert {"original", :unrecoverable} in kinds(actions)
    refute Enum.any?(actions, &(&1.kind == :reconciled))
    refute FileReport.all_ok?(verification)
  end

  test "an original is copied back from a bucket nothing recorded as holding it", ctx do
    a = bucket!(ctx.tmp, "a")
    b = bucket!(ctx.tmp, "b")
    file = upload!(ctx.tmp, ctx.user)

    # One copy, in whichever bucket the upload chose; the same bytes put into the
    # other by hand, with no location row.
    {holder, other} = if File.exists?(object(a, file, "original")), do: {a, b}, else: {b, a}
    source = object(holder, file, "original")
    target = object(other, file, "original")
    File.mkdir_p!(Path.dirname(target))
    File.cp!(source, target)
    File.write!(source, "tampered")

    assert {:ok, %{actions: actions, verification: verification}} = FileRepair.repair(file)

    assert {"original", :restored} in kinds(actions)
    refute Enum.any?(actions, &(&1.kind == :unrecoverable))
    assert File.read!(source) == File.read!(target)
    assert FileReport.all_ok?(verification)
  end

  describe "the trail" do
    import Ecto.Query

    alias PhoenixKit.Activity.Entry
    alias PhoenixKit.Modules.Storage.Audit

    defp entries(action), do: Repo.all(from(e in Entry, where: e.action == ^action))

    test "a repair records each damaged copy against its bucket, and what it did", ctx do
      bucket = bucket!(ctx.tmp, "solo")
      file = upload!(ctx.tmp, ctx.user)

      File.rm!(object(bucket, file, "medium"))
      File.write!(object(bucket, file, "large"), "tampered")

      assert {:ok, _} = FileRepair.repair(file, actor_uuid: ctx.user.uuid)

      damaged = entries("storage.copy.damaged")
      assert length(damaged) == 2
      assert Enum.all?(damaged, &(&1.resource_uuid == to_string(bucket.uuid)))
      assert Enum.all?(damaged, &(&1.actor_uuid == ctx.user.uuid))

      assert %{"medium" => "missing", "large" => "checksum_mismatch"} ==
               Map.new(damaged, &{&1.metadata["rendition"], &1.metadata["problem"]})

      assert Enum.all?(damaged, &(&1.metadata["found_by"] == "repair"))

      assert [repaired] = entries("storage.file.repaired")
      assert repaired.resource_uuid == file.uuid
      assert repaired.metadata["problems_left"] == 0

      assert Enum.sort(Enum.map(repaired.metadata["actions"], & &1["rendition"])) ==
               ["large", "medium"]

      assert %{count: 2, last_at: %DateTime{}} = Audit.damaged_copies(bucket.uuid, 30)
    end

    test "verifying records damage too, but not a healthy file", ctx do
      bucket = bucket!(ctx.tmp, "solo")
      file = upload!(ctx.tmp, ctx.user)

      FileReport.verify(file, audit: [actor_uuid: ctx.user.uuid, found_by: "verify"])
      assert entries("storage.copy.damaged") == []
      assert %{count: 0} = Audit.damaged_copies(bucket.uuid, 30)

      File.rm!(object(bucket, file, "small"))
      FileReport.verify(file, audit: [actor_uuid: ctx.user.uuid, found_by: "verify"])

      assert [entry] = entries("storage.copy.damaged")
      assert entry.metadata["found_by"] == "verify"
      assert entry.metadata["rendition"] == "small"
    end

    test "nothing is written for a repair that had nothing to do", ctx do
      bucket!(ctx.tmp, "solo")
      file = upload!(ctx.tmp, ctx.user)

      assert {:ok, %{actions: actions}} = FileRepair.repair(file, actor_uuid: ctx.user.uuid)
      assert Enum.all?(actions, &(&1.kind == :reconciled))
      assert entries("storage.file.repaired") == []
      assert entries("storage.copy.damaged") == []
    end
  end

  test "a copy that cannot be put right is reported, and the reconciler is not run after it",
       ctx do
    a = bucket!(ctx.tmp, "a")
    b = bucket!(ctx.tmp, "b")

    {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
    file = upload!(ctx.tmp, ctx.user)

    target = object(a, file, "medium")
    File.write!(target, "tampered")
    # Nothing can be written back into the bucket: the restore fails.
    File.chmod!(target, 0o444)
    File.chmod!(Path.dirname(target), 0o555)
    on_exit(fn -> File.chmod(Path.dirname(target), 0o755) end)

    assert File.exists?(object(b, file, "medium"))
    assert {:ok, %{actions: actions, verification: verification}} = FileRepair.repair(file)

    assert {"medium", :failed} in kinds(actions)
    refute Enum.any?(actions, &(&1.kind == :reconciled))
    refute FileReport.all_ok?(verification)
  end

  test "two buckets: a good copy is copied over a bad one, original included", ctx do
    a = bucket!(ctx.tmp, "a")
    b = bucket!(ctx.tmp, "b")

    {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
    file = upload!(ctx.tmp, ctx.user)
    assert FileReport.all_ok?(FileReport.verify(file))
    assert length(FileReport.verify(file)) > 2

    File.write!(object(a, file, "original"), "tampered")
    File.rm!(object(b, file, "medium"))

    assert {:ok, %{actions: actions, verification: verification}} = FileRepair.repair(file)

    assert {"original", :restored} in kinds(actions)
    assert {"medium", :restored} in kinds(actions)
    refute Enum.any?(actions, &(&1.kind in [:regenerated, :unrecoverable]))
    assert FileReport.all_ok?(verification)
  end

  test "an unrecorded original is checked before it is adopted or used", ctx do
    bucket = bucket!(ctx.tmp, "solo")
    file = upload!(ctx.tmp, ctx.user)
    original = Storage.get_file_instance_by_name(file.uuid, "original")
    File.write!(object(bucket, file, "original"), "tampered")
    Repo.delete_all(from(l in FileLocation, where: l.file_instance_uuid == ^original.uuid))

    assert {:ok, %{actions: actions}} = FileRepair.repair(file)
    assert {"original", :unrecoverable} in kinds(actions)
    refute Enum.any?(actions, &(&1.kind in [:recorded, :reconciled]))
  end

  test "a disabled bucket's damaged object is left untouched", ctx do
    a = bucket!(ctx.tmp, "a")
    bucket!(ctx.tmp, "b")
    {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
    file = upload!(ctx.tmp, ctx.user)
    target = object(a, file, "medium")
    File.write!(target, "tampered")
    # The UI blocks disabling a referenced bucket. A disabled legacy/configured
    # bucket can still have location rows and must stay a read-only source.
    Repo.update_all(from(b in Bucket, where: b.uuid == ^a.uuid), set: [enabled: false])
    :persistent_term.erase(@buckets_cache)

    assert {:ok, %{actions: actions}} = FileRepair.repair(file)
    assert File.read!(target) == "tampered"
    refute Enum.any?(actions, &(&1.kind == :reconciled))
  end

  test "repair reloads the edit state before changing anything", ctx do
    bucket!(ctx.tmp, "solo")
    file = upload!(ctx.tmp, ctx.user)

    Repo.update_all(from(f in Storage.File, where: f.uuid == ^file.uuid),
      set: [edit_state: "pending"]
    )

    assert FileRepair.repair(file) == {:error, :edit_in_progress}
  end

  test "a repair does not change another file's shared rendition key", ctx do
    bucket = bucket!(ctx.tmp, "solo")
    file = upload!(ctx.tmp, ctx.user)

    {:ok, other} =
      Auth.register_user(%{
        "email" => "repair-copy-#{ctx.n}@example.com",
        "password" => "ValidPassword123!"
      })

    assert {:ok, clone, :duplicate} =
             Storage.store_file_in_buckets(
               object(bucket, file, "original"),
               "image",
               other.uuid,
               file.file_checksum,
               "jpg",
               "copy.jpg"
             )

    shared = Storage.get_file_instance_by_name(clone.uuid, "medium")
    assert shared.file_name == Storage.get_file_instance_by_name(file.uuid, "medium").file_name
    File.write!(object(bucket, file, "medium"), "tampered")

    assert {:ok, %{verification: verification}} = FileRepair.repair(file)
    assert FileReport.all_ok?(verification)
    refute Storage.get_file_instance_by_name(file.uuid, "medium").file_name == shared.file_name
    assert File.read!(Path.join(Local.root(bucket), shared.file_name)) == "tampered"
    assert Storage.get_file_instance_by_name(clone.uuid, "medium").file_name == shared.file_name
  end

  test "a repair cannot run while the reconciler holds the file lock", ctx do
    bucket!(ctx.tmp, "solo")
    file = upload!(ctx.tmp, ctx.user)
    until = NaiveDateTime.utc_now() |> NaiveDateTime.add(300) |> NaiveDateTime.truncate(:second)

    # Another reconciler's lease on the file (V228).
    Repo.update_all(from(f in Storage.File, where: f.uuid == ^file.uuid),
      set: [reconcile_lock_token: Ecto.UUID.generate(), reconcile_locked_until: until]
    )

    assert FileRepair.repair(file) == {:error, :busy}

    Repo.update_all(from(f in Storage.File, where: f.uuid == ^file.uuid),
      set: [reconcile_lock_token: nil, reconcile_locked_until: nil]
    )

    assert {:ok, _} = FileRepair.repair(file)
  end

  test "repeated unsuccessful repairs do not claim permanent repair entries", ctx do
    bucket = bucket!(ctx.tmp, "solo")
    file = upload!(ctx.tmp, ctx.user)
    File.write!(object(bucket, file, "original"), "tampered")

    for _ <- 1..2 do
      assert {:ok, %{actions: actions}} = FileRepair.repair(file, actor_uuid: ctx.user.uuid)
      assert {"original", :unrecoverable} in kinds(actions)
    end

    refute Repo.exists?(
             from(e in PhoenixKit.Activity.Entry,
               where: e.action == "storage.file.repaired" and e.resource_uuid == ^file.uuid
             )
           )
  end

  test "a file whose original is gone is not reported as intact", ctx do
    bucket!(ctx.tmp, "solo")
    file = upload!(ctx.tmp, ctx.user)

    Repo.delete_all(
      from(i in FileInstance, where: i.file_uuid == ^file.uuid and i.variant_name == "original")
    )

    assert {:ok, %{actions: actions, verification: verification, problems_left: left}} =
             FileRepair.repair(file)

    assert FileReport.all_ok?(verification), "the sizes that are there are fine"
    assert {"original", :unrecoverable} in kinds(actions)
    assert left >= 1
  end

  test "what the reconciler alone made is in the trail", ctx do
    bucket!(ctx.tmp, "solo")
    file = upload!(ctx.tmp, ctx.user)

    # A size whose record is gone: nothing to verify, only to make.
    Repo.delete_all(
      from(i in FileInstance, where: i.file_uuid == ^file.uuid and i.variant_name == "small")
    )

    assert {:ok, %{actions: actions, problems_left: 0}} =
             FileRepair.repair(file, actor_uuid: ctx.user.uuid)

    assert {"small", :made} in kinds(actions)

    entry =
      Repo.one!(
        from(e in PhoenixKit.Activity.Entry,
          where: e.action == "storage.file.repaired" and e.resource_uuid == ^file.uuid
        )
      )

    assert [%{"rendition" => "small", "kind" => "made"}] = entry.metadata["actions"]
  end

  test "an unreadable copy prevents an original from being declared unrecoverable", ctx do
    a = bucket!(ctx.tmp, "a")
    b = bucket!(ctx.tmp, "b")
    {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
    file = upload!(ctx.tmp, ctx.user)
    File.write!(object(a, file, "original"), "tampered")
    unreadable = object(b, file, "original")
    File.chmod!(unreadable, 0o000)

    try do
      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert {"original", :unreadable} in kinds(actions)
      refute {"original", :unrecoverable} in kinds(actions)
      refute Enum.any?(actions, &(&1.kind == :reconciled))
    after
      File.chmod!(unreadable, 0o644)
    end
  end
end
