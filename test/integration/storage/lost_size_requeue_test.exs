defmodule PhoenixKit.Integration.Storage.LostSizeRequeueTest do
  @moduledoc """
  A size whose row names an object no bucket has is made again: asking for it
  queues `RemakeLostSizesJob` once, and the job remakes only what is really
  gone.
  """
  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog
  import Plug.Test

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{Bucket, FileInstance, FileLocation, URLSigner}
  alias PhoenixKit.Modules.Storage.Providers.Local
  alias PhoenixKit.Modules.Storage.Workers.RemakeLostSizesJob
  alias PhoenixKit.Users.{Auth, Roles}
  alias PhoenixKitWeb.FileController

  @moduletag :tmp_dir
  @buckets_cache :phoenix_kit_buckets_cache

  unless System.find_executable("convert") && System.find_executable("identify"),
    do: @moduletag(skip: "ImageMagick (convert, identify) is not installed")

  setup %{tmp_dir: tmp} do
    :persistent_term.erase(@buckets_cache)

    # Only this test's buckets: the seeded default one outlasts the test.
    Repo.update_all(Bucket, set: [enabled: false])

    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    on_exit(fn -> :persistent_term.erase(@buckets_cache) end)

    {:ok, user} =
      Auth.register_user(%{
        "email" => "lost-size-#{System.unique_integer([:positive])}@example.com",
        "password" => "ValidPassword123!"
      })

    bucket = bucket!(tmp, "a", 1)
    file = upload!(tmp, user)
    Repo.delete_all(Oban.Job)

    %{tmp: tmp, user: user, bucket: bucket, photo: file}
  end

  # A fixed write priority, so a new size goes to the same bucket every time.
  defp bucket!(tmp, name, priority) do
    {:ok, bucket} =
      Storage.create_bucket(%{
        name: "#{name}-#{System.unique_integer([:positive])}",
        provider: "local",
        endpoint: Path.join(tmp, name),
        enabled: true,
        priority: priority
      })

    :persistent_term.erase(@buckets_cache)
    bucket
  end

  defp upload!(tmp, user) do
    path = Path.join(tmp, "photo.jpg")

    {_, 0} =
      System.cmd("convert", ["-size", "900x600", "plasma:fractal", path], stderr_to_stdout: true)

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

  defp size(file, name), do: Storage.get_file_instance_by_name(file.uuid, name)
  defp path(ctx, name), do: Path.join(Local.root(ctx.bucket), size(ctx.photo, name).file_name)
  defp lose!(ctx, name), do: File.rm!(path(ctx, name))

  defp show(file, variant, user \\ nil, token \\ nil) do
    token = token || URLSigner.generate_token(file.uuid, variant)
    conn = Plug.Conn.assign(conn(:get, "/"), :phoenix_kit_current_user, user)

    FileController.show(conn, %{"file_uuid" => file.uuid, "variant" => variant, "token" => token})
  end

  defp queued,
    do: Enum.filter(Repo.all(Oban.Job), &(&1.worker =~ "RemakeLostSizesJob"))

  # `put_off` is how many seconds after it was queued the job was due this
  # time, `age` how many have passed since it was queued.
  defp run(file, put_off \\ 0, age \\ nil) do
    inserted_at = DateTime.add(DateTime.utc_now(), -(age || put_off))

    RemakeLostSizesJob.perform(%Oban.Job{
      args: %{"file_uuid" => file.uuid},
      inserted_at: inserted_at,
      scheduled_at: DateTime.add(inserted_at, put_off)
    })
  end

  defp insert(file), do: %{file_uuid: file.uuid} |> RemakeLostSizesJob.new() |> Oban.insert()

  defp set_file!(file, fields),
    do: Repo.update_all(from(f in Storage.File, where: f.uuid == ^file.uuid), set: fields)

  # A second bucket whose root is a plain file: it cannot say what it has.
  defp silent_bucket!(ctx) do
    silent = bucket!(ctx.tmp, "silent", 2)
    File.write!(Local.root(silent), "not a folder")
    silent
  end

  defp record_in!(instance, bucket) do
    Repo.update_all(
      from(l in FileLocation, where: l.file_instance_uuid == ^instance.uuid),
      set: [bucket_uuid: bucket.uuid]
    )
  end

  describe "asking for a size with no object" do
    test "queues the file once, whatever became of the job", ctx do
      lose!(ctx, "thumbnail")
      lose!(ctx, "small")

      for name <- ["thumbnail", "thumbnail", "small"] do
        assert show(ctx.photo, name).status == 404
      end

      assert [job] = queued()
      assert job.args == %{"file_uuid" => ctx.photo.uuid}

      # Another node, or this one after its own memory ran out.
      Repo.update_all(Oban.Job, set: [state: "completed"])

      assert {:ok, %{conflict?: true}} = insert(ctx.photo)
      assert [_] = queued()
    end

    test "queues again after a job that was cancelled", ctx do
      assert {:ok, %{conflict?: false}} = insert(ctx.photo)
      Repo.update_all(Oban.Job, set: [state: "cancelled"])

      assert {:ok, %{conflict?: false}} = insert(ctx.photo)
    end

    test "waits behind the uploads, under the processing limit", ctx do
      {:ok, job} = insert(ctx.photo)

      assert job.priority == 9
      assert RemakeLostSizesJob.timeout(job) == :timer.minutes(5)
    end

    test "queues nothing for the original, or for a size that is there", ctx do
      assert show(ctx.photo, "thumbnail").status == 200

      lose!(ctx, "original")
      assert show(ctx.photo, "original").status == 404
      assert queued() == []
    end

    test "queues nothing for a trashed file", ctx do
      {:ok, _} = Roles.assign_role(ctx.user, "Admin")
      {:ok, _} = Storage.trash_file(ctx.photo)
      user = Auth.get_user!(ctx.user.uuid)
      lose!(ctx, "thumbnail")

      # The viewer may see it, so the 404 is the missing object's.
      assert show(ctx.photo, "small", user).status == 200
      assert show(ctx.photo, "thumbnail", user).status == 404
      assert queued() == []
    end

    test "queues nothing for a link that does not verify", ctx do
      lose!(ctx, "thumbnail")

      assert show(ctx.photo, "thumbnail", nil, "0000").status == 401
      assert queued() == []
    end

    test "answers the same when the job cannot be queued", ctx do
      lose!(ctx, "thumbnail")
      stop_supervised!(Oban)

      log = capture_log(fn -> assert show(ctx.photo, "thumbnail").status == 404 end)
      assert log =~ "could not queue"
    end
  end

  describe "the job" do
    test "makes the lost size again, and only that", ctx do
      before = size(ctx.photo, "thumbnail")
      kept = size(ctx.photo, "small")
      lose!(ctx, "thumbnail")

      assert run(ctx.photo) == :ok

      assert size(ctx.photo, "thumbnail").file_name != before.file_name
      assert File.exists?(path(ctx, "thumbnail"))
      assert size(ctx.photo, "small").file_name == kept.file_name
      assert show(ctx.photo, "thumbnail").status == 200
    end

    test "ends with one line when no bucket has the original", ctx do
      before = size(ctx.photo, "thumbnail")
      lose!(ctx, "thumbnail")
      lose!(ctx, "original")

      log = capture_log(fn -> assert run(ctx.photo) == :ok end)

      assert log =~ "no bucket has its original"
      assert size(ctx.photo, "thumbnail").file_name == before.file_name
    end

    # The disk may only be unplugged: nothing is written where it was.
    test "writes nothing while the recorded bucket cannot say", ctx do
      root = Local.root(ctx.bucket)
      File.rm_rf!(root)

      assert run(ctx.photo) == {:snooze, 300}
      refute File.exists?(root)
    end

    test "makes what is surely gone, and comes back for what a bucket cannot say", ctx do
      small = size(ctx.photo, "small")
      lose!(ctx, "small")
      record_in!(small, silent_bucket!(ctx))
      lose!(ctx, "thumbnail")

      assert run(ctx.photo) == {:snooze, 300}
      assert File.exists?(path(ctx, "thumbnail"))
      assert size(ctx.photo, "small").file_name == small.file_name
    end

    test "ends at once when no bucket has the original, whatever else cannot say", ctx do
      small = size(ctx.photo, "small")
      lose!(ctx, "small")
      record_in!(small, silent_bucket!(ctx))
      lose!(ctx, "thumbnail")
      lose!(ctx, "original")

      log = capture_log(fn -> assert run(ctx.photo) == :ok end)

      assert log =~ "no bucket has its original"
    end

    # Before Oban 2.24 a snooze added to the attempts, and the default pause
    # grows with them.
    test "retries a failure after a minute, however long it waited before" do
      assert RemakeLostSizesJob.backoff(%Oban.Job{attempt: 30, max_attempts: 32}) == 60
    end

    test "writes nothing while the original's bucket cannot say", ctx do
      before = size(ctx.photo, "thumbnail")
      original = size(ctx.photo, "original")
      lose!(ctx, "original")
      record_in!(original, silent_bucket!(ctx))
      lose!(ctx, "thumbnail")

      assert run(ctx.photo) == {:snooze, 300}
      assert size(ctx.photo, "thumbnail").file_name == before.file_name
    end

    test "is tried again when a size could not be made", ctx do
      original = path(ctx, "original")
      bytes = File.read!(original)
      File.write!(original, "not a picture")
      lose!(ctx, "thumbnail")

      capture_log(fn -> assert {:error, _} = run(ctx.photo) end)

      File.write!(original, bytes)
      assert run(ctx.photo) == :ok
      assert File.exists?(path(ctx, "thumbnail"))
    end

    for {what, fields} <- [
          {"a trashed file", [status: "trashed"]},
          {"a file being edited", [edit_state: "pending"]}
        ] do
      test "leaves #{what} alone", ctx do
        before = size(ctx.photo, "thumbnail")
        lose!(ctx, "thumbnail")
        set_file!(ctx.photo, unquote(fields))

        assert run(ctx.photo) == :ok
        assert size(ctx.photo, "thumbnail").file_name == before.file_name
      end
    end

    test "leaves a size that is not finished alone", ctx do
      before = size(ctx.photo, "thumbnail")
      lose!(ctx, "thumbnail")

      Repo.update_all(from(i in FileInstance, where: i.uuid == ^before.uuid),
        set: [processing_status: "processing"]
      )

      assert run(ctx.photo) == :ok
      assert size(ctx.photo, "thumbnail").file_name == before.file_name
    end

    test "waits while the file is being worked on", ctx do
      lose!(ctx, "thumbnail")

      set_file!(ctx.photo,
        reconcile_lock_token: Ecto.UUID.generate(),
        reconcile_locked_until: NaiveDateTime.add(NaiveDateTime.utc_now(:second), 300)
      )

      assert run(ctx.photo) == {:snooze, 60}
      refute File.exists?(path(ctx, "thumbnail"))
    end

    test "leaves a size another bucket has without a record", ctx do
      other = bucket!(ctx.tmp, "other", 2)
      key = size(ctx.photo, "thumbnail").file_name
      copy = Path.join(Local.root(other), key)
      File.mkdir_p!(Path.dirname(copy))
      File.cp!(path(ctx, "thumbnail"), copy)
      lose!(ctx, "thumbnail")

      assert run(ctx.photo) == :ok
      assert size(ctx.photo, "thumbnail").file_name == key
    end

    test "is not held back by a bucket that never had the file", ctx do
      other = bucket!(ctx.tmp, "other", 2)
      File.write!(Local.root(other), "not a folder")
      lose!(ctx, "thumbnail")

      assert run(ctx.photo) == :ok
      assert File.exists?(path(ctx, "thumbnail"))
    end
  end

  describe "a storage that does not answer" do
    setup ctx do
      lose!(ctx, "thumbnail")
      File.rm_rf!(Local.root(ctx.bucket))
      :ok
    end

    # What keys with no right to list a bucket look like: it never answers that
    # an object is gone.
    test "keeps one job, however often the size is asked for", ctx do
      capture_log(fn ->
        for _ <- 1..3 do
          {:ok, _} = insert(ctx.photo)
          Oban.drain_queue(queue: :file_processing)
        end
      end)

      assert [%{state: "scheduled"}] = queued()
    end

    test "is asked again after 5 and 15 minutes, then hourly", ctx do
      capture_log(fn ->
        assert run(ctx.photo) == {:snooze, 300}
        assert run(ctx.photo, 300) == {:snooze, 900}
        assert run(ctx.photo, 1200) == {:snooze, 3600}
        assert run(ctx.photo, 22 * 3600) == {:snooze, 3600}
      end)
    end

    test "is asked again soon when the queue kept the first run waiting", ctx do
      capture_log(fn -> assert run(ctx.photo, 0, 7200) == {:snooze, 300} end)
    end

    # It ends inside the day the job is unique for, so the next one waits for
    # the day to be over.
    test "is given up on before a day has passed, with one line", ctx do
      log = capture_log(fn -> assert run(ctx.photo, 23 * 3600 + 60) == :ok end)
      assert log =~ "gave up"

      earlier = capture_log(fn -> assert run(ctx.photo, 600) == {:snooze, 900} end)
      refute earlier =~ "gave up"

      # The day is counted from when the job was queued, however little it was
      # put off.
      late = capture_log(fn -> assert run(ctx.photo, 0, 86_400 - 60) == :ok end)
      assert late =~ "gave up"
    end
  end
end
