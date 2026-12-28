defmodule PhoenixKit.Integration.Storage.RestoreMissingFileTest do
  @moduledoc """
  Uploading a file again when storage does not have it (or does not say so):
  the bytes are written again. A write that fails changes nothing that was
  recorded; one that works drops only the locations of buckets that did not
  take it.
  """
  use PhoenixKit.DataCase, async: false

  import Ecto.Query

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{FileInstance, FileLocation, Locations, Manager, Profiles}
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.Auth

  @buckets_cache :phoenix_kit_buckets_cache

  # A minimal S3: objects in an Agent, every request told to the test. With
  # `:deny_head` set it will not say whether it has an object (403). `:on_put`
  # runs once, during the next write, and may refuse it: what happens between
  # an upload's steps.
  defmodule StubS3 do
    @moduledoc false
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, {store, test}) do
      ["pk" | parts] = conn.path_info
      key = Enum.join(parts, "/")
      send(test, {:s3, conn.method, key})

      case conn.method do
        "PUT" ->
          {:ok, body, conn} = read_body(conn)
          meanwhile = Agent.get_and_update(store, &Map.pop(&1, :on_put))

          if meanwhile && meanwhile.() == :refuse do
            send_resp(conn, 403, "")
          else
            Agent.update(store, &Map.put(&1, key, body))
            conn |> put_resp_header("etag", ~s("etag")) |> send_resp(200, "")
          end

        "DELETE" ->
          Agent.update(store, &Map.delete(&1, key))
          send_resp(conn, 204, "")

        "HEAD" ->
          cond do
            Agent.get(store, &Map.get(&1, :deny_head, false)) -> send_resp(conn, 403, "")
            # The bucket itself: it is there.
            key == "" -> send_resp(conn, 200, "")
            body = Agent.get(store, &Map.get(&1, key)) -> head(conn, body)
            true -> send_resp(conn, 404, "")
          end

        _ ->
          send_resp(conn, 405, "")
      end
    end

    defp head(conn, body) do
      conn
      |> put_resp_header("content-length", to_string(byte_size(body)))
      |> send_resp(200, "")
    end
  end

  setup do
    :persistent_term.erase(@buckets_cache)
    n = System.unique_integer([:positive])
    tmp = Path.join(System.tmp_dir!(), "pk_restore_#{n}")
    root = Path.join(tmp, "a")
    File.mkdir_p!(tmp)

    # The seeded bucket of the Default profile, pointed at this test's folder.
    [seed] = Storage.list_buckets()
    {:ok, bucket} = Storage.update_bucket(seed, %{endpoint: root})
    :persistent_term.erase(@buckets_cache)

    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    on_exit(fn ->
      :persistent_term.erase(@buckets_cache)
      File.rm_rf(tmp)
    end)

    {:ok, owner} =
      Auth.register_user(%{
        "email" => "restore-#{n}@example.com",
        "password" => "ValidPassword123!"
      })

    %{tmp: tmp, root: root, bucket: bucket, owner: owner, n: n}
  end

  # An uploaded file with one size next to its original.
  defp stored!(ctx) do
    bytes = "restore bytes #{ctx.n}"
    source = Path.join(ctx.tmp, "source.mp4")
    File.write!(source, bytes)
    checksum = sha256(bytes)

    upload = fn ->
      Storage.store_file_in_buckets(source, "video", ctx.owner.uuid, checksum, "mp4", "clip.mp4")
    end

    {:ok, file} = upload.()
    original = Storage.get_file_instance_by_name(file.uuid, "original")
    size_key = original.file_name <> ".thumb"

    {:ok, _} =
      Storage.create_file_instance(%{
        variant_name: "thumbnail",
        file_name: size_key,
        mime_type: "image/jpeg",
        ext: "jpg",
        checksum: sha256("thumb"),
        size: 5,
        processing_status: "completed",
        file_uuid: file.uuid
      })

    Repo.delete_all(Oban.Job)

    %{
      file: file,
      bytes: bytes,
      checksum: checksum,
      source: source,
      upload: upload,
      key: original.file_name,
      size_key: size_key
    }
  end

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
  defp md5(bytes), do: :md5 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  # Everything recorded about the file, by identity: a row deleted and made
  # again is not the same row.
  defp records(file) do
    instances =
      Repo.all(
        from(i in FileInstance,
          where: i.file_uuid == ^file.uuid,
          order_by: i.variant_name,
          select: {i.uuid, i.variant_name, i.file_name, i.checksum}
        )
      )

    uuids = Enum.map(instances, &elem(&1, 0))

    locations =
      Repo.all(
        from(l in FileLocation,
          where: l.file_instance_uuid in ^uuids,
          order_by: [l.file_instance_uuid, l.bucket_uuid],
          select: {l.file_instance_uuid, l.bucket_uuid, l.path}
        )
      )

    %{instances: instances, locations: locations}
  end

  defp restore_jobs, do: Repo.all(from(j in Oban.Job, where: like(j.worker, "%ProcessFileJob")))

  # Turns the seeded bucket into a cloud one served by `StubS3`.
  defp to_s3!(ctx) do
    store = start_supervised!({Agent, fn -> %{} end})

    server =
      start_supervised!(
        {Bandit, plug: {StubS3, {store, self()}}, ip: {127, 0, 0, 1}, port: 0, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    {:ok, _} =
      Storage.update_bucket(ctx.bucket, %{
        provider: "s3",
        bucket_name: "pk",
        region: "us-east-1",
        endpoint: "http://127.0.0.1:#{port}",
        access_key_id: "test-key",
        secret_access_key: "test-secret"
      })

    :persistent_term.erase(@buckets_cache)
    store
  end

  defp flush_requests do
    receive do
      {:s3, _, _} -> flush_requests()
    after
      0 -> :ok
    end
  end

  # The folder is there no more and a file stands in its place: every read
  # says "no", every write fails.
  defp unplug!(root) do
    File.rename!(root, root <> ".away")
    File.write!(root, "not a folder")
  end

  defp plug_back!(root) do
    File.rm!(root)
    File.rename!(root <> ".away", root)
  end

  # The object is gone and its folder cannot be written.
  defp lose_and_block!(root, key) do
    dir = Path.dirname(Path.join(root, key))
    File.rm_rf!(dir)
    File.write!(dir, "not a folder")
  end

  defp another_local_bucket!(ctx, name) do
    root = Path.join(ctx.tmp, name)

    {:ok, bucket} =
      Storage.create_bucket(%{
        name: "restore-#{name}-#{ctx.n}",
        provider: "local",
        endpoint: root,
        enabled: true,
        priority: 0
      })

    :persistent_term.erase(@buckets_cache)
    {bucket, root}
  end

  defp placement!(attrs) do
    {:ok, _} =
      Profiles.update_profile(Profiles.get_profile(Profiles.default_uuid()), attrs)

    :persistent_term.erase(@buckets_cache)
  end

  defp drop_original!(file) do
    Repo.delete_all(
      from(i in FileInstance, where: i.file_uuid == ^file.uuid and i.variant_name == "original")
    )
  end

  describe "a write that fails changes nothing that is recorded" do
    test "the folder of the only bucket is gone", ctx do
      stored = stored!(ctx)
      before = records(stored.file)
      unplug!(ctx.root)

      assert {:error, _} = stored.upload.()
      assert records(stored.file) == before

      plug_back!(ctx.root)
      assert File.read!(Path.join(ctx.root, stored.key)) == stored.bytes
      assert {:ok, _, :duplicate} = stored.upload.()
      assert records(stored.file) == before
    end

    test "the object is gone and the write is refused", ctx do
      stored = stored!(ctx)
      before = records(stored.file)
      lose_and_block!(ctx.root, stored.key)

      assert {:error, _} = stored.upload.()
      assert records(stored.file) == before
    end

    # The bucket does not answer whether it has the object (403 on HEAD), takes
    # the write, and the other bucket does not: too few copies, and the manager
    # takes back what it wrote unless a row still names the key.
    test "too few copies written: the object that was there stays", ctx do
      {local, local_root} = another_local_bucket!(ctx, "local")
      store = to_s3!(ctx)
      placement!(%{copies_local: 1, copies_cloud: 1, min_copies_on_write: 2})
      stored = stored!(ctx)
      before = records(stored.file)
      assert Enum.any?(before.locations, &(elem(&1, 1) == local.uuid))
      flush_requests()

      Agent.update(store, &Map.put(&1, :deny_head, true))
      unplug!(local_root)

      assert {:error, "Stored 1 of the 2 copies required"} = stored.upload.()
      refute_received {:s3, "DELETE", _}
      assert Agent.get(store, &Map.get(&1, stored.key)) == stored.bytes
      assert records(stored.file) == before
    end
  end

  describe "a write that works" do
    test "asks a bucket nothing the row already answers", ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1})
      stored = stored!(ctx)
      Agent.update(store, &Map.delete(&1, stored.key))
      flush_requests()

      assert {:ok, _, :duplicate} = stored.upload.()
      assert_received {:s3, "HEAD", _}
      refute_received {:s3, "HEAD", _}
    end

    test "puts the bytes back under the same records", ctx do
      stored = stored!(ctx)
      before = records(stored.file)
      File.rm!(Path.join(ctx.root, stored.key))

      assert {:ok, file, :duplicate} = stored.upload.()
      assert file.uuid == stored.file.uuid
      assert File.read!(Path.join(ctx.root, stored.key)) == stored.bytes
      assert records(stored.file) == before
      assert [_] = restore_jobs()
    end

    test "again, and twice at once, leaves one location a copy", ctx do
      stored = stored!(ctx)
      before = records(stored.file)
      File.rm!(Path.join(ctx.root, stored.key))

      results = 1..2 |> Task.async_stream(fn _ -> stored.upload.() end) |> Enum.to_list()
      assert [ok: {:ok, _, :duplicate}, ok: {:ok, _, :duplicate}] = results
      assert {:ok, _, :duplicate} = stored.upload.()
      assert records(stored.file) == before
    end

    test "over an object a bucket would not answer for", ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1})
      stored = stored!(ctx)
      before = records(stored.file)
      flush_requests()
      Agent.update(store, &Map.put(&1, :deny_head, true))

      assert {:ok, _, :duplicate} = stored.upload.()
      key = stored.key
      assert_received {:s3, "PUT", ^key}
      refute_received {:s3, "DELETE", _}
      assert Agent.get(store, &Map.get(&1, key)) == stored.bytes
      assert records(stored.file) == before
    end

    # The first bucket lost the object and cannot take it back; the second
    # takes it, and the first one's stale location is dropped.
    test "on one bucket of two is served from that one", ctx do
      {_, second_root} = another_local_bucket!(ctx, "second")
      placement!(%{copies_local: 2, copies_cloud: 0, min_copies_on_write: 1})
      stored = stored!(ctx)
      before = records(stored.file)
      lose_and_block!(ctx.root, stored.key)
      File.rm!(Path.join(second_root, stored.key))

      assert {:ok, _, :duplicate} = stored.upload.()
      assert records(stored.file).instances == before.instances
      # The bucket that did not take the write is not recorded as holding it.
      assert [_] = Locations.bucket_uuids(stored.key)
      assert {:local, path} = Manager.get_file_access(stored.key, file_uuid: stored.file.uuid)
      assert path == Path.join(second_root, stored.key)
    end
  end

  # `ChecksumBackfillJob` moved the file's sum to SHA-256 and left the MD5 the
  # upload API had recorded on the original row.
  describe "a row that still records an MD5 sum" do
    defp record_sum!(file, variant, sum) do
      Repo.update_all(
        from(i in FileInstance, where: i.file_uuid == ^file.uuid and i.variant_name == ^variant),
        set: [checksum: sum]
      )
    end

    test "of the uploaded bytes is written over, and stays", ctx do
      stored = stored!(ctx)
      record_sum!(stored.file, "original", md5(stored.bytes))
      before = records(stored.file)
      File.rm!(Path.join(ctx.root, stored.key))

      assert {:ok, _, :duplicate} = stored.upload.()
      assert File.read!(Path.join(ctx.root, stored.key)) == stored.bytes
      assert records(stored.file) == before
    end

    test "written in capitals is the same sum", ctx do
      stored = stored!(ctx)

      for sum <- [md5(stored.bytes), stored.checksum] do
        record_sum!(stored.file, "original", String.upcase(sum))
        File.rm!(Path.join(ctx.root, stored.key))

        assert {:ok, _, :duplicate} = stored.upload.()
      end
    end

    test "the sum the caller gives is enough, whatever it is a sum of", ctx do
      source = Path.join(ctx.tmp, "own.mp4")
      File.write!(source, "own sum #{ctx.n}")
      sum = md5("the caller's own #{ctx.n}")
      owner = ctx.owner.uuid

      upload = fn ->
        Storage.store_file_in_buckets(source, "video", owner, sum, "mp4", "own.mp4")
      end

      {:ok, file} = upload.()
      key = Storage.get_file_instance_by_name(file.uuid, "original").file_name
      File.rm!(Path.join(ctx.root, key))

      assert {:ok, _, :duplicate} = upload.()
    end

    test "of other bytes is not written over", ctx do
      stored = stored!(ctx)
      record_sum!(stored.file, "original", md5("other bytes"))
      File.rm!(Path.join(ctx.root, stored.key))

      assert {:error, reason} = stored.upload.()
      assert reason =~ "not recorded with these bytes"
    end

    test "on a row of the key does not stop the original row being made again", ctx do
      stored = stored!(ctx)
      record_sum!(stored.file, "thumbnail", md5(stored.bytes))

      Repo.update_all(
        from(i in FileInstance,
          where: i.file_uuid == ^stored.file.uuid and i.variant_name == "thumbnail"
        ),
        set: [file_name: stored.key]
      )

      drop_original!(stored.file)

      assert {:ok, _, :duplicate} = stored.upload.()
    end
  end

  describe "a bucket that lost the object and does not take it back" do
    test "is no longer recorded as holding it", ctx do
      {other, other_root} = another_local_bucket!(ctx, "other")
      placement!(%{copies_local: 2})
      stored = stored!(ctx)
      assert other.uuid in Locations.bucket_uuids(stored.key)
      File.rm!(Path.join(ctx.root, stored.key))
      lose_and_block!(other_root, stored.key)

      assert {:ok, _, :duplicate} = stored.upload.()
      assert Locations.bucket_uuids(stored.key) == [to_string(ctx.bucket.uuid)]
    end

    # It did not take the write, but nothing says it lost the object.
    test "keeps its record when it cannot say what it holds", ctx do
      {other, other_root} = another_local_bucket!(ctx, "other")
      placement!(%{copies_local: 2})
      stored = stored!(ctx)
      File.rm!(Path.join(ctx.root, stored.key))
      unplug!(other_root)

      assert {:ok, _, :duplicate} = stored.upload.()
      assert to_string(other.uuid) in Locations.bucket_uuids(stored.key)
      assert to_string(ctx.bucket.uuid) in Locations.bucket_uuids(stored.key)
    end
  end

  describe "too few copies where no row names the key" do
    setup ctx do
      {_, local_root} = another_local_bucket!(ctx, "local")
      store = to_s3!(ctx)
      placement!(%{copies_local: 1, copies_cloud: 1, min_copies_on_write: 2})
      stored = stored!(ctx)
      drop_original!(stored.file)
      unplug!(local_root)
      flush_requests()
      %{store: store, stored: stored}
    end

    test "leaves an object that was there before", %{store: store, stored: stored} do
      assert {:error, "Stored 1 of the 2 copies required"} = stored.upload.()
      refute_received {:s3, "DELETE", _}
      assert Agent.get(store, &Map.get(&1, stored.key)) == stored.bytes
    end

    test "leaves it when the bucket did not say", %{store: store, stored: stored} do
      Agent.update(store, &Map.put(&1, :deny_head, true))

      assert {:error, "Stored 1 of the 2 copies required"} = stored.upload.()
      refute_received {:s3, "DELETE", _}
    end

    test "takes back what it wrote where there was nothing", %{store: store, stored: stored} do
      Agent.update(store, &Map.delete(&1, stored.key))

      assert {:error, "Stored 1 of the 2 copies required"} = stored.upload.()
      assert Agent.get(store, &Map.get(&1, stored.key)) == nil
    end
  end

  describe "another upload of the same bytes gets there first" do
    setup ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1})
      source = Path.join(ctx.tmp, "twice.mp4")
      bytes = "twice #{ctx.n}"
      File.write!(source, bytes)

      upload = fn ->
        Storage.store_file_in_buckets(
          source,
          "video",
          ctx.owner.uuid,
          sha256(bytes),
          "mp4",
          "twice.mp4"
        )
      end

      test = self()

      meanwhile = fn answer ->
        Agent.update(
          store,
          &Map.put(&1, :on_put, fn ->
            send(test, {:second, upload.()})
            answer
          end)
        )
      end

      %{store: store, bytes: bytes, upload: upload, meanwhile: meanwhile}
    end

    defp assert_kept(file, store, bytes) do
      assert Storage.get_file(file.uuid)
      original = Storage.get_file_instance_by_name(file.uuid, "original")
      assert Agent.get(store, &Map.get(&1, original.file_name)) == bytes
      assert length(Locations.bucket_uuids(original.file_name)) == 1
    end

    test "the first keeps the file the second was answered with", ctx do
      ctx.meanwhile.(:accept)

      assert {:ok, file} = ctx.upload.()
      assert_received {:second, {:ok, second, :duplicate}}
      assert second.uuid == file.uuid
      assert_kept(file, ctx.store, ctx.bytes)
    end

    for {name, answer} <- [{"works", :accept}, {"fails", :refuse}] do
      test "an original recorded under another key leaves nothing at ours, when the write #{name}",
           ctx do
        owner = ctx.owner.uuid

        Agent.update(
          ctx.store,
          &Map.put(&1, :on_put, fn ->
            file = Repo.one!(from(f in Storage.File, where: f.user_uuid == ^owner))

            {:ok, _} =
              Storage.create_file_instance(%{
                variant_name: "original",
                file_name: "elsewhere/original.mp4",
                mime_type: "video/mp4",
                ext: "mp4",
                checksum: sha256(ctx.bytes),
                size: byte_size(ctx.bytes),
                processing_status: "completed",
                file_uuid: file.uuid
              })

            unquote(answer)
          end)
        )

        assert {:error, "The file was edited while it was being uploaded"} = ctx.upload.()
        assert Agent.get(ctx.store, &Map.drop(&1, [:on_put, :deny_head])) == %{}
      end
    end

    test "the first keeps it when its own write then fails", ctx do
      ctx.meanwhile.(:refuse)

      assert {:ok, file} = ctx.upload.()
      assert_received {:second, {:ok, second, :duplicate}}
      assert second.uuid == file.uuid
      assert_kept(file, ctx.store, ctx.bytes)
    end
  end

  describe "the file is deleted while it is being written again" do
    test "the upload is not answered with it, and nothing is left behind", ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1})
      stored = stored!(ctx)
      Agent.update(store, &Map.delete(&1, stored.key))

      Agent.update(
        store,
        &Map.put(&1, :on_put, fn -> Storage.delete_file_completely(stored.file.uuid) end)
      )

      assert {:error, _} = stored.upload.()
      refute Storage.get_file(stored.file.uuid)
      assert Agent.get(store, &Map.get(&1, stored.key)) == nil
    end
  end

  # An image edit swaps the original to another key and removes the old one.
  # Bytes written there afterwards would stay at a served key no row names.
  describe "the file is edited while it is being written again" do
    test "the old key is not left holding the bytes", ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1})
      stored = stored!(ctx)
      Agent.update(store, &Map.delete(&1, stored.key))
      edited = stored.key <> ".edited"

      Agent.update(
        store,
        &Map.put(&1, :on_put, fn ->
          Repo.update_all(
            from(i in FileInstance,
              where: i.file_uuid == ^stored.file.uuid and i.variant_name == "original"
            ),
            set: [file_name: edited]
          )
        end)
      )

      assert {:error, reason} = stored.upload.()
      assert reason =~ "edited"
      assert Agent.get(store, &Map.get(&1, stored.key)) == nil
      assert Locations.bucket_uuids(edited) == []
    end

    test "missing original row: deleted or edited meanwhile leaves nothing behind", ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1})
      stored = stored!(ctx)
      drop_original!(stored.file)
      Agent.update(store, &Map.delete(&1, stored.key))

      edited = stored.key <> ".edited"

      Agent.update(
        store,
        &Map.put(&1, :on_put, fn ->
          {:ok, _} =
            Storage.create_file_instance(%{
              variant_name: "original",
              file_name: edited,
              mime_type: "video/mp4",
              ext: "mp4",
              checksum: sha256("edited"),
              size: 6,
              processing_status: "completed",
              file_uuid: stored.file.uuid
            })
        end)
      )

      assert {:error, reason} = stored.upload.()
      assert reason =~ "edited"
      assert Agent.get(store, &Map.get(&1, stored.key)) == nil
    end

    test "missing original row: deleted during write leaves nothing behind", ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1})
      stored = stored!(ctx)
      drop_original!(stored.file)
      Agent.update(store, &Map.delete(&1, stored.key))

      Agent.update(
        store,
        &Map.put(&1, :on_put, fn -> Storage.delete_file_completely(stored.file.uuid) end)
      )

      assert {:error, reason} = stored.upload.()
      assert reason =~ "deleted"
      refute Storage.get_file(stored.file.uuid)
      assert Agent.get(store, &Map.get(&1, stored.key)) == nil
    end
  end

  # Rows go by key, so another file's go with this one's.
  describe "another file on the key loses its record too" do
    test "it is marked for the reconciler", ctx do
      {other_bucket, other_root} = another_local_bucket!(ctx, "other")
      placement!(%{copies_local: 2})
      stored = stored!(ctx)

      {:ok, neighbour} =
        Storage.store_file_in_buckets(
          Path.join(ctx.tmp, "neighbour.mp4") |> tap(&File.write!(&1, "neighbour")),
          "video",
          ctx.owner.uuid,
          sha256("neighbour"),
          "mp4",
          "neighbour.mp4"
        )

      Repo.update_all(from(i in FileInstance, where: i.file_uuid == ^neighbour.uuid),
        set: [file_name: stored.key]
      )

      Repo.update_all(
        from(l in FileLocation,
          join: i in FileInstance,
          on: i.uuid == l.file_instance_uuid,
          where: i.file_uuid == ^neighbour.uuid
        ),
        set: [path: stored.key]
      )

      Repo.update_all(from(f in Storage.File, where: f.uuid == ^neighbour.uuid),
        set: [placed_revision: 1]
      )

      assert other_bucket.uuid in Locations.bucket_uuids(stored.key)
      File.rm!(Path.join(ctx.root, stored.key))
      lose_and_block!(other_root, stored.key)

      assert {:ok, _, :duplicate} = stored.upload.()
      assert Repo.get(Storage.File, neighbour.uuid).placed_revision == 0
      assert Repo.get(Storage.File, stored.file.uuid).placed_revision == 0
    end
  end

  describe "the file is deleted during its first upload" do
    setup ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1})
      source = Path.join(ctx.tmp, "first.mp4")
      bytes = "first #{ctx.n}"
      File.write!(source, bytes)
      owner = ctx.owner.uuid

      upload = fn ->
        Storage.store_file_in_buckets(source, "video", owner, sha256(bytes), "mp4", "first.mp4")
      end

      deleted = fn answer ->
        Agent.update(
          store,
          &Map.put(&1, :on_put, fn ->
            [uuid] =
              Repo.all(from(f in Storage.File, where: f.user_uuid == ^owner, select: f.uuid))

            {:ok, _} = Storage.delete_file_completely(uuid)
            answer
          end)
        )
      end

      %{store: store, upload: upload, deleted: deleted}
    end

    for {name, answer} <- [{"a write that works", :accept}, {"a write that fails", :refuse}] do
      test "#{name} is answered with an error and leaves nothing", ctx do
        ctx.deleted.(unquote(answer))

        assert {:error, _} = ctx.upload.()
        assert Repo.all(from(f in Storage.File, where: f.user_uuid == ^ctx.owner.uuid)) == []
        assert Agent.get(ctx.store, &Map.drop(&1, [:on_put, :deny_head])) == %{}
      end
    end
  end

  describe "the file is edited during its first upload" do
    setup ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1})
      source = Path.join(ctx.tmp, "first-edit.mp4")
      bytes = "first-edit #{ctx.n}"
      File.write!(source, bytes)
      owner = ctx.owner.uuid

      upload = fn ->
        Storage.store_file_in_buckets(
          source,
          "video",
          owner,
          sha256(bytes),
          "mp4",
          "first-edit.mp4"
        )
      end

      edited = fn answer ->
        Agent.update(
          store,
          &Map.put(&1, :on_put, fn ->
            [file] = Repo.all(from(f in Storage.File, where: f.user_uuid == ^owner))
            edited_key = "#{file.file_path}/#{String.duplicate("e", 32)}_original.mp4"

            {:ok, _} =
              Storage.create_file_instance(%{
                variant_name: "original",
                file_name: edited_key,
                mime_type: "video/mp4",
                ext: "mp4",
                checksum: sha256("edited"),
                size: 6,
                processing_status: "completed",
                file_uuid: file.uuid
              })

            answer
          end)
        )
      end

      %{store: store, upload: upload, edited: edited, bytes: bytes}
    end

    for {name, answer} <- [{"a write that works", :accept}, {"a write that fails", :refuse}] do
      test "#{name} is answered with an error and leaves no old-key bytes", ctx do
        ctx.edited.(unquote(answer))

        assert {:error, reason} = ctx.upload.()
        assert reason =~ "edited"
        [file] = Repo.all(from(f in Storage.File, where: f.user_uuid == ^ctx.owner.uuid))
        old_key = "#{file.file_path}/#{md5(ctx.bytes)}_original.mp4"
        assert Agent.get(ctx.store, &Map.get(&1, old_key)) == nil

        assert %FileInstance{file_name: current_key} =
                 Storage.get_file_instance_by_name(file.uuid, "original")

        assert current_key != old_key
      end
    end
  end

  describe "where the bytes are written" do
    # An edited image: its original row names a key the file's path does not
    # spell, and the key the path spells can be another file's.
    test "to the key the original row names", ctx do
      stored = stored!(ctx)
      edited_key = "#{stored.file.file_path}/#{String.duplicate("e", 32)}_original.mp4"

      Repo.update_all(
        from(i in FileInstance,
          where: i.file_uuid == ^stored.file.uuid and i.variant_name == "original"
        ),
        set: [file_name: edited_key]
      )

      Repo.update_all(from(l in FileLocation, where: l.path == ^stored.key),
        set: [path: edited_key]
      )

      File.write!(Path.join(ctx.root, stored.key), "another file's bytes")
      before = records(stored.file)

      assert {:ok, _, :duplicate} = stored.upload.()
      assert File.read!(Path.join(ctx.root, edited_key)) == stored.bytes
      assert File.read!(Path.join(ctx.root, stored.key)) == "another file's bytes"
      assert records(stored.file) == before
    end

    test "nowhere when the original row records other bytes", ctx do
      stored = stored!(ctx)
      record_on_original!(stored.file, sha256("other bytes"))
      assert_refused(ctx, stored)
    end

    # A row from before instances carried a checksum: the file's own stands in.
    test "over a row with no checksum, when the file records these bytes", ctx do
      stored = stored!(ctx)
      record_on_original!(stored.file, "")
      File.rm!(Path.join(ctx.root, stored.key))
      before = records(stored.file)

      assert {:ok, _, :duplicate} = stored.upload.()
      assert File.read!(Path.join(ctx.root, stored.key)) == stored.bytes
      assert records(stored.file) == before
    end

    test "nowhere when a row with no checksum has a file of other bytes", ctx do
      stored = stored!(ctx)
      record_on_original!(stored.file, "")

      Repo.update_all(from(f in Storage.File, where: f.uuid == ^stored.file.uuid),
        set: [file_checksum: sha256("other bytes")]
      )

      assert_refused(ctx, stored)
    end

    defp record_on_original!(file, checksum) do
      {1, _} =
        Repo.update_all(
          from(i in FileInstance,
            where: i.file_uuid == ^file.uuid and i.variant_name == "original"
          ),
          set: [checksum: checksum]
        )
    end

    defp assert_refused(ctx, stored) do
      File.rm!(Path.join(ctx.root, stored.key))
      before = records(stored.file)

      assert {:error, reason} = stored.upload.()
      assert reason =~ "not recorded with these bytes"
      refute File.exists?(Path.join(ctx.root, stored.key))
      assert records(stored.file) == before
    end
  end

  describe "the original row is missing" do
    test "it is made again and the sizes stay", ctx do
      stored = stored!(ctx)
      drop_original!(stored.file)
      sizes = records(stored.file)

      assert {:ok, _, :duplicate} = stored.upload.()

      assert %FileInstance{file_name: key, checksum: checksum} =
               Storage.get_file_instance_by_name(stored.file.uuid, "original")

      assert {key, checksum} == {stored.key, stored.checksum}
      assert length(Locations.bucket_uuids(key)) == 1
      assert Enum.all?(sizes.instances, &(&1 in records(stored.file).instances))
    end

    test "skips pre-write HEAD when min_copies is 1 and there are no backups", ctx do
      store = to_s3!(ctx)
      placement!(%{copies_local: 0, copies_cloud: 1, min_copies_on_write: 1})
      stored = stored!(ctx)
      drop_original!(stored.file)
      Agent.update(store, &Map.delete(&1, stored.key))
      flush_requests()

      assert {:ok, _, :duplicate} = stored.upload.()
      refute_received {:s3, "HEAD", _}
      assert_received {:s3, "PUT", _}
    end

    test "two uploads at once make one original row", ctx do
      stored = stored!(ctx)
      drop_original!(stored.file)

      results = 1..2 |> Task.async_stream(fn _ -> stored.upload.() end) |> Enum.to_list()
      assert [ok: {:ok, _, :duplicate}, ok: {:ok, _, :duplicate}] = results
      assert %FileInstance{} = Storage.get_file_instance_by_name(stored.file.uuid, "original")
      assert length(Locations.bucket_uuids(stored.key)) == 1
    end

    test "a write that fails keeps the sizes", ctx do
      stored = stored!(ctx)
      drop_original!(stored.file)
      sizes = records(stored.file)
      unplug!(ctx.root)

      assert {:error, _} = stored.upload.()
      assert records(stored.file) == sizes
    end

    # A row from before checksums, on the same key: its file's sum stands in.
    test "a key another row of these bytes names, with no checksum, is written", ctx do
      stored = stored!(ctx)
      drop_original!(stored.file)

      {:ok, other} =
        Storage.create_file_instance(%{
          variant_name: "copy",
          file_name: stored.key,
          mime_type: "video/mp4",
          ext: "mp4",
          checksum: "x",
          size: 1,
          processing_status: "completed",
          file_uuid: stored.file.uuid
        })

      Repo.update_all(from(i in FileInstance, where: i.uuid == ^other.uuid), set: [checksum: ""])

      assert {:ok, _, :duplicate} = stored.upload.()
    end

    # An edited file: its folder is named by the bytes first uploaded, which are
    # not the ones it holds now.
    test "under a key of the bytes uploaded, not of the folder's name", ctx do
      stored = stored!(ctx)
      drop_original!(stored.file)
      edited = "edited bytes #{ctx.n}"
      source = Path.join(ctx.tmp, "edited.mp4")
      File.write!(source, edited)

      Repo.update_all(
        from(f in Storage.File, where: f.uuid == ^stored.file.uuid),
        set: [
          file_checksum: sha256(edited),
          user_file_checksum:
            Storage.calculate_user_file_checksum(ctx.owner.uuid, sha256(edited), nil)
        ]
      )

      file_uuid = stored.file.uuid

      assert {:ok, %{uuid: ^file_uuid}, :duplicate} =
               Storage.store_file_in_buckets(
                 source,
                 "video",
                 ctx.owner.uuid,
                 sha256(edited),
                 "mp4",
                 "clip.mp4"
               )

      %FileInstance{file_name: key} = Storage.get_file_instance_by_name(file_uuid, "original")
      assert key == "#{stored.file.file_path}/#{md5(edited)}_original.mp4"
      assert File.read!(Path.join(ctx.root, stored.key)) == stored.bytes
    end

    test "nothing is written over a key that records other bytes", ctx do
      stored = stored!(ctx)
      drop_original!(stored.file)

      # Another file's row on the key the path spells.
      {:ok, other} =
        Storage.store_file_in_buckets(
          stored.source |> Path.dirname() |> Path.join("other.mp4") |> tap(&File.write!(&1, "x")),
          "video",
          ctx.owner.uuid,
          sha256("x"),
          "mp4",
          "other.mp4"
        )

      Repo.update_all(from(i in FileInstance, where: i.file_uuid == ^other.uuid),
        set: [file_name: stored.key]
      )

      File.write!(Path.join(ctx.root, stored.key), "x")

      assert {:error, reason} = stored.upload.()
      assert reason =~ "not recorded with these bytes"
      assert File.read!(Path.join(ctx.root, stored.key)) == "x"
    end
  end
end
