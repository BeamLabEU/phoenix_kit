defmodule PhoenixKit.Integration.Storage.ObjectStatusTest do
  @moduledoc """
  A bucket that cannot answer is not a bucket that lost the object:
  `Manager.object_status/2` says `:present`, `:absent` or `{:unknown, _}`, and
  a repair writes nothing and gives nothing up on an unknown.
  """
  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{Bucket, FileRepair, FileReport, Manager, Profiles}
  alias PhoenixKit.Modules.Storage.Providers.Local
  alias PhoenixKit.Users.Auth
  alias PhoenixKitWeb.Live.Modules.Storage.ErrorText

  @moduletag :tmp_dir
  @buckets_cache :phoenix_kit_buckets_cache

  # A minimal S3: HEAD of an object and of the bucket answer what the test
  # says, and each request is told to the test.
  defmodule StubS3 do
    @moduledoc false
    import Plug.Conn

    def init(answers), do: answers

    def call(conn, {answers, test}) do
      ["pk" | parts] = conn.path_info
      what = if parts == [], do: :bucket, else: :object
      send(test, {:s3, what})

      case {conn.method, Agent.get(answers, &Map.fetch!(&1, what))} do
        {"HEAD", 200} -> conn |> put_resp_header("content-length", "1") |> send_resp(200, "")
        {"HEAD", status} -> send_resp(conn, status, "")
        _ -> send_resp(conn, 405, "")
      end
    end
  end

  setup %{tmp_dir: tmp} do
    :persistent_term.erase(@buckets_cache)
    n = System.unique_integer([:positive])

    # Only this test's buckets: the seeded default one outlasts the test.
    Repo.update_all(Bucket, set: [enabled: false])

    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    on_exit(fn -> :persistent_term.erase(@buckets_cache) end)

    {:ok, user} =
      Auth.register_user(%{
        "email" => "status-#{n}@example.com",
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

    :persistent_term.erase(@buckets_cache)
    bucket
  end

  defp record_a_file_in!(bucket, ctx) do
    {:ok, file} =
      Repo.insert(%Storage.File{
        original_file_name: "x.bin",
        file_name: "x.bin",
        file_path: "x",
        mime_type: "application/octet-stream",
        file_type: "document",
        ext: "bin",
        file_checksum: "x",
        user_file_checksum: "status-#{ctx.n}",
        size: 1,
        user_uuid: ctx.user.uuid,
        status: "active"
      })

    instance =
      Repo.insert!(%Storage.FileInstance{
        file_uuid: file.uuid,
        variant_name: "original",
        file_name: "x/x",
        mime_type: "application/octet-stream",
        ext: "bin",
        checksum: "x",
        size: 1,
        processing_status: "completed"
      })

    Repo.insert!(%Storage.FileLocation{
      path: "x/x",
      status: "active",
      priority: 0,
      file_instance_uuid: instance.uuid,
      bucket_uuid: bucket.uuid
    })
  end

  describe "a local bucket" do
    setup ctx do
      bucket = bucket!(ctx.tmp, "disk")
      root = Local.root(bucket)
      File.mkdir_p!(Path.join(root, "a"))
      File.write!(Path.join(root, "a/object"), "bytes")
      %{bucket: bucket, root: root}
    end

    test "has the object, or has not", %{bucket: bucket, root: root} do
      assert Manager.object_status(bucket, "a/object") == :present
      assert Manager.object_status(bucket, "a/other") == :absent
      assert Manager.object_status(bucket, "b/other") == :absent
      # A file where a folder of the key should be.
      assert Manager.object_status(bucket, "a/object/deeper") == :absent

      File.write!(Path.join(root, "kept"), "x")
      File.rm_rf!(Path.join(root, "a"))
      assert Manager.object_status(bucket, "a/object") == :absent
    end

    # A new bucket's folder is made by the first write.
    test "cannot answer without a folder that records say holds files", ctx do
      %{bucket: bucket, root: root} = ctx
      File.rm_rf!(root)
      assert Manager.object_status(bucket, "a/object") == :absent

      record_a_file_in!(bucket, ctx)
      assert {:unknown, :no_folder} = Manager.object_status(bucket, "a/object")
    end

    test "cannot answer when its folder is a file", %{bucket: bucket, root: root} do
      File.rm_rf!(root)
      File.write!(root, "not a folder")
      assert {:unknown, :not_a_folder} = Manager.object_status(bucket, "a/object")
    end

    # A mount point with no disk on it, unless nothing was ever put there.
    test "cannot answer from an empty folder that records say holds files", ctx do
      %{bucket: bucket, root: root} = ctx
      File.rm_rf!(root)
      File.mkdir_p!(root)
      assert Manager.object_status(bucket, "a/object") == :absent

      record_a_file_in!(bucket, ctx)
      assert {:unknown, :empty_folder} = Manager.object_status(bucket, "a/object")

      File.write!(Path.join(root, "anything"), "x")
      assert Manager.object_status(bucket, "a/object") == :absent
    end

    test "cannot answer when the file system does not", %{bucket: bucket} do
      assert {:unknown, :enametoolong} =
               Manager.object_status(bucket, "a/" <> String.duplicate("k", 300))
    end

    test "says in the log why it cannot answer", %{bucket: bucket, root: root} do
      File.rm_rf!(root)
      File.write!(root, "not a folder")

      assert capture_log(fn -> Manager.object_status(bucket, "a/object") end) =~ "not_a_folder"
    end

    # `rm` of a missing path "succeeds" on a disk that is not mounted.
    test "does not take a delete for done on a disk that is not there", ctx do
      %{bucket: bucket, root: root} = ctx
      File.rm_rf!(root)
      # A new bucket has no folder yet, and nothing to leave behind.
      assert Manager.delete_from_bucket(bucket, "a/object") == :ok

      record_a_file_in!(bucket, ctx)
      assert {:error, _} = Manager.delete_from_bucket(bucket, "a/object")

      File.mkdir_p!(root)
      assert {:error, _} = Manager.delete_from_bucket(bucket, "a/object")

      File.write!(Path.join(root, "anything"), "x")
      assert Manager.delete_from_bucket(bucket, "a/object") == :ok
    end

    test "keeps the boolean answer", %{bucket: bucket, root: root} do
      assert Manager.holds?(bucket, "a/object")
      File.rm_rf!(root)
      refute Manager.holds?(bucket, "a/object")
    end
  end

  describe "a cloud bucket" do
    setup do
      answers = start_supervised!({Agent, fn -> %{object: 200, bucket: 200} end})

      server =
        start_supervised!(
          {Bandit,
           plug: {StubS3, {answers, self()}}, ip: {127, 0, 0, 1}, port: 0, startup_log: false}
        )

      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

      bucket = %Bucket{
        name: "stub",
        provider: "s3",
        bucket_name: "pk",
        region: "us-east-1",
        endpoint: "http://127.0.0.1:#{port}",
        access_key_id: "test-key",
        secret_access_key: "test-secret"
      }

      answer = fn object, of_bucket ->
        Agent.update(answers, fn _ -> %{object: object, bucket: of_bucket} end)
      end

      %{bucket: bucket, answer: answer}
    end

    test "has the object, or has not", %{bucket: bucket, answer: answer} do
      assert Manager.object_status(bucket, "key") == :present
      answer.(404, 200)
      assert Manager.object_status(bucket, "key") == :absent
    end

    test "cannot answer when it fails, refuses or is not there", ctx do
      %{bucket: bucket, answer: answer} = ctx

      for status <- [401, 403, 500] do
        answer.(status, 200)
        assert {:unknown, reason} = Manager.object_status(bucket, "key")
        assert reason =~ "#{status}"
      end

      # What the screen says of the real reply to a refusal.
      answer.(403, 200)
      {:unknown, refused} = Manager.object_status(bucket, "key")
      assert ErrorText.unchecked(refused) =~ "may list"

      # The bucket itself is not there: a wrong name, not a lost object.
      answer.(404, 404)
      assert {:unknown, :no_bucket} = Manager.object_status(bucket, "key")

      assert {:unknown, _} =
               Manager.object_status(%{bucket | endpoint: "http://127.0.0.1:1"}, "key")
    end

    # A key that may not list is refused the bucket question too: the bucket
    # is there.
    test "takes a 404 as absent when only the bucket question is refused", ctx do
      ctx.answer.(404, 403)
      assert Manager.object_status(ctx.bucket, "key") == :absent
    end

    # A dead cloud would otherwise be waited for on every object of a pass.
    test "asks a bucket that cannot be reached once a pass, a refusing one each time", ctx do
      {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
      {:ok, port} = :inet.port(listener)
      test = self()
      spawn(fn -> accept_and_drop(listener, test) end)
      down = %{ctx.bucket | endpoint: "http://127.0.0.1:#{port}"}

      Manager.with_bucket_answers(fn ->
        assert {:unknown, _} = Manager.object_status(down, "a")
        assert_received :connected
        flush_connected()
        assert {:unknown, _} = Manager.object_status(down, "b")
        refute_receive :connected, 200
      end)

      # The next pass asks again.
      assert {:unknown, _} = Manager.object_status(down, "c")
      assert_received :connected

      ctx.answer.(403, 200)

      Manager.with_bucket_answers(fn ->
        for key <- ~w(a b), do: assert({:unknown, _} = Manager.object_status(ctx.bucket, key))
      end)

      assert_received {:s3, :object}
      assert_received {:s3, :object}
    end

    defp accept_and_drop(listener, test) do
      case :gen_tcp.accept(listener) do
        {:ok, socket} ->
          send(test, :connected)
          :gen_tcp.close(socket)
          accept_and_drop(listener, test)

        {:error, _} ->
          :ok
      end
    end

    defp flush_connected do
      receive do
        :connected -> flush_connected()
      after
        0 -> :ok
      end
    end

    test "asks about the bucket only after a miss, and once a pass", ctx do
      %{bucket: bucket, answer: answer} = ctx
      assert Manager.object_status(bucket, "key") == :present
      assert_received {:s3, :object}
      refute_received {:s3, :bucket}

      answer.(404, 200)

      Manager.with_bucket_answers(fn ->
        for key <- ~w(a b c), do: assert(Manager.object_status(bucket, key) == :absent)
      end)

      assert_received {:s3, :bucket}
      refute_received {:s3, :bucket}

      # The next pass asks again.
      assert Manager.object_status(bucket, "d") == :absent
      assert_received {:s3, :bucket}
    end
  end

  describe "verify and repair" do
    unless System.find_executable("convert") && System.find_executable("identify"),
      do: @describetag(skip: "ImageMagick (convert, identify) is not installed")

    defp upload!(tmp, user) do
      path = Path.join(tmp, "photo.jpg")

      {_, 0} =
        System.cmd("convert", ["-size", "300x200", "plasma:fractal", path],
          stderr_to_stdout: true
        )

      sha = :sha256 |> :crypto.hash(File.read!(path)) |> Base.encode16(case: :lower)

      file =
        case Storage.store_file_in_buckets(path, "image", user.uuid, sha, "jpg", "photo.jpg") do
          {:ok, file} -> file
          {:ok, file, _} -> file
        end

      :ok =
        Storage.ProcessFileJob.perform(%Oban.Job{
          args: %{"file_uuid" => file.uuid, "filename" => "photo.jpg"}
        })

      Storage.get_file(file.uuid)
    end

    defp kinds(actions), do: for(%{name: n, kind: k} <- actions, k != :reconciled, do: {n, k})

    defp copies_in(results, bucket),
      do: for(%{bucket: %{uuid: uuid}} = r <- results, uuid == bucket.uuid, do: r.result)

    test "a disk that is gone is left alone, not written to", ctx do
      a = bucket!(ctx.tmp, "a")
      b = bucket!(ctx.tmp, "b")
      {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
      file = upload!(ctx.tmp, ctx.user)
      File.rm_rf!(Local.root(a))

      results = copies_in(FileReport.verify(file), a)
      assert results != [] and Enum.all?(results, &match?({:error, {:unchecked, _}}, &1))
      assert Enum.all?(copies_in(FileReport.verify(file), b), &(&1 == :ok))

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert {"original", :unreadable} in kinds(actions)
      refute Enum.any?(actions, &(&1.kind in [:restored, :unrecoverable, :regenerated]))
      refute File.exists?(Local.root(a))
    end

    test "the only disk gone gives nothing up as lost", ctx do
      a = bucket!(ctx.tmp, "a")
      file = upload!(ctx.tmp, ctx.user)
      File.rm_rf!(Local.root(a))

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert Enum.all?(actions, &(&1.kind == :unreadable))
      refute File.exists?(Local.root(a))
    end

    # The way back after a disk is replaced. The file that makes the folder
    # not empty is nobody's: not counted, not listed, not touched.
    test "a new, empty disk with any file in its folder is filled again", ctx do
      a = bucket!(ctx.tmp, "a")
      b = bucket!(ctx.tmp, "b")
      {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
      file = upload!(ctx.tmp, ctx.user)
      File.rm_rf!(Local.root(a))
      File.mkdir_p!(Local.root(a))
      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert {"original", :unreadable} in kinds(actions)
      assert File.ls!(Local.root(a)) == []

      usage = Storage.calculate_bucket_usage(a.uuid)
      orphans = Storage.count_orphaned_files()
      stray = Path.join(Local.root(a), "readme.txt")
      File.write!(stray, "new disk")

      assert {:ok, %{actions: actions, problems_left: 0}} = FileRepair.repair(file)
      assert {"original", :restored} in kinds(actions)
      assert Enum.all?(copies_in(FileReport.verify(file), a), &(&1 == :ok))
      assert Enum.all?(copies_in(FileReport.verify(file), b), &(&1 == :ok))
      assert File.read!(stray) == "new disk"
      assert Storage.calculate_bucket_usage(a.uuid) == usage
      assert Storage.count_orphaned_files() == orphans
    end

    test "a new, empty bucket does not stop a size being made again", ctx do
      a = bucket!(ctx.tmp, "a")
      file = upload!(ctx.tmp, ctx.user)
      new = bucket!(ctx.tmp, "new")
      File.mkdir_p!(Local.root(new))
      size = Storage.get_file_instance_by_name(file.uuid, "thumbnail")
      File.rm!(Path.join(Local.root(a), size.file_name))

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert {"thumbnail", :regenerated} in kinds(actions)
    end

    # A key that may not list is refused every miss, also on a bucket that
    # never held the file. A size takes a new key when made again, so nothing
    # is written over.
    test "a bucket that cannot say does not keep a lost size from being made again", ctx do
      a = bucket!(ctx.tmp, "a")
      file = upload!(ctx.tmp, ctx.user)
      other = bucket!(ctx.tmp, "other")
      {:ok, _} = Storage.update_bucket(a, %{priority: 1})
      {:ok, _} = Storage.update_bucket(other, %{priority: 2})
      :persistent_term.erase(@buckets_cache)
      File.write!(Local.root(other), "not a folder")
      size = Storage.get_file_instance_by_name(file.uuid, "thumbnail")
      File.rm!(Path.join(Local.root(a), size.file_name))

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert {"thumbnail", :regenerated} in kinds(actions)
      refute Enum.any?(actions, &(&1.kind == :unreadable))
    end

    test "a size lost on one bucket is made again while another cannot say", ctx do
      a = bucket!(ctx.tmp, "a")
      b = bucket!(ctx.tmp, "b")
      {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
      file = upload!(ctx.tmp, ctx.user)
      size = Storage.get_file_instance_by_name(file.uuid, "thumbnail")
      File.rm!(Path.join(Local.root(a), size.file_name))
      File.rm_rf!(Local.root(b))
      File.write!(Local.root(b), "not a folder")

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert {"thumbnail", :regenerated} in kinds(actions)
    end

    test "a copy found elsewhere leaves nothing said of a bucket that cannot", ctx do
      a = bucket!(ctx.tmp, "a")
      file = upload!(ctx.tmp, ctx.user)
      other = bucket!(ctx.tmp, "other")
      File.write!(Local.root(other), "not a folder")
      spare = bucket!(ctx.tmp, "spare")
      original = Storage.get_file_instance_by_name(file.uuid, "original")
      from = Path.join(Local.root(a), original.file_name)
      to = Path.join(Local.root(spare), original.file_name)
      File.mkdir_p!(Path.dirname(to))
      File.rename!(from, to)

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert {"original", :restored} in kinds(actions)
      refute Enum.any?(actions, &(&1.kind == :unreadable))
      assert Enum.any?(actions, &(&1.kind == :reconciled))
    end

    test "a file deleted while its disk is away is gone, and its object tried again", ctx do
      a = bucket!(ctx.tmp, "a")
      b = bucket!(ctx.tmp, "b")
      {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
      file = upload!(ctx.tmp, ctx.user)
      _kept = upload!(ctx.tmp, ctx.user)
      File.rm_rf!(Local.root(b))

      assert {:ok, _} = Storage.delete_file_completely(file)
      assert Storage.get_file(file.uuid) == nil
      assert Enum.any?(Repo.all(Oban.Job), &(&1.worker =~ "RetryObjectDeleteJob"))
      assert File.exists?(Local.root(a))
    end

    # No record names the bucket that cannot answer, and it may hold the only
    # good copy: nothing is given up.
    test "an unrecorded bucket that cannot answer keeps the original from being lost", ctx do
      a = bucket!(ctx.tmp, "a")
      file = upload!(ctx.tmp, ctx.user)
      other = bucket!(ctx.tmp, "other")
      File.write!(Local.root(other), "not a folder")
      original = Storage.get_file_instance_by_name(file.uuid, "original")
      File.rm!(Path.join(Local.root(a), original.file_name))

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      assert {"original", :unreadable} in kinds(actions)
      refute {"original", :unrecoverable} in kinds(actions)
    end

    test "a bad copy stays unrepaired only where nothing can say", ctx do
      a = bucket!(ctx.tmp, "a")
      b = bucket!(ctx.tmp, "b")
      {:ok, _} = Profiles.update_profile(Profiles.default_profile(), %{copies_local: 2})
      file = upload!(ctx.tmp, ctx.user)
      original = Storage.get_file_instance_by_name(file.uuid, "original")
      File.rm!(Path.join(Local.root(a), original.file_name))
      File.rm_rf!(Local.root(b))

      assert {:ok, %{actions: actions}} = FileRepair.repair(file)
      refute {"original", :unrecoverable} in kinds(actions)
      assert {"original", :unreadable} in kinds(actions)
    end
  end
end
