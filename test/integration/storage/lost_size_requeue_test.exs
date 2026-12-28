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
  alias PhoenixKit.Modules.Storage.{Bucket, URLSigner}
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

    %{tmp: tmp, user: user, bucket: bucket, file: file}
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
  defp path(ctx, name), do: Path.join(Local.root(ctx.bucket), size(ctx.file, name).file_name)
  defp lose!(ctx, name), do: File.rm!(path(ctx, name))

  defp show(file, variant, user \\ nil, token \\ nil) do
    token = token || URLSigner.generate_token(file.uuid, variant)
    conn = Plug.Conn.assign(conn(:get, "/"), :phoenix_kit_current_user, user)

    FileController.show(conn, %{"file_uuid" => file.uuid, "variant" => variant, "token" => token})
  end

  defp queued,
    do: Enum.filter(Repo.all(Oban.Job), &(&1.worker =~ "RemakeLostSizesJob"))

  defp run(file), do: RemakeLostSizesJob.perform(%Oban.Job{args: %{"file_uuid" => file.uuid}})

  describe "asking for a size with no object" do
    test "queues the file once, whatever became of the job", ctx do
      lose!(ctx, "thumbnail")
      lose!(ctx, "small")

      for name <- ["thumbnail", "thumbnail", "small"] do
        assert show(ctx.file, name).status == 404
      end

      assert [job] = queued()
      assert job.args == %{"file_uuid" => ctx.file.uuid}

      # Another node, or this one after its own memory ran out.
      Repo.update_all(Oban.Job, set: [state: "completed"])

      assert {:ok, %{conflict?: true}} =
               %{file_uuid: ctx.file.uuid} |> RemakeLostSizesJob.new() |> Oban.insert()

      assert [_] = queued()
    end

    test "queues nothing for the original, or for a size that is there", ctx do
      assert show(ctx.file, "thumbnail").status == 200

      lose!(ctx, "original")
      assert show(ctx.file, "original").status == 404
      assert queued() == []
    end

    test "queues nothing for a trashed file", ctx do
      {:ok, _} = Roles.assign_role(ctx.user, "Owner")
      {:ok, _} = Storage.trash_file(ctx.file)
      user = Auth.get_user!(ctx.user.uuid)
      lose!(ctx, "thumbnail")

      # The viewer may see it, so the 404 is the missing object's.
      assert show(ctx.file, "small", user).status == 200
      assert show(ctx.file, "thumbnail", user).status == 404
      assert queued() == []
    end

    test "queues nothing for a link that does not verify", ctx do
      lose!(ctx, "thumbnail")

      assert show(ctx.file, "thumbnail", nil, "0000").status == 401
      assert queued() == []
    end

    test "answers the same when the job cannot be queued", ctx do
      lose!(ctx, "thumbnail")
      stop_supervised!(Oban)

      log = capture_log(fn -> assert show(ctx.file, "thumbnail").status == 404 end)
      assert log =~ "could not queue"
    end
  end

  describe "the job" do
    test "makes the lost size again, and only that", ctx do
      before = size(ctx.file, "thumbnail")
      kept = size(ctx.file, "small")
      lose!(ctx, "thumbnail")

      assert run(ctx.file) == :ok

      assert size(ctx.file, "thumbnail").file_name != before.file_name
      assert File.exists?(path(ctx, "thumbnail"))
      assert size(ctx.file, "small").file_name == kept.file_name
      assert show(ctx.file, "thumbnail").status == 200
    end

    test "ends with one line when no bucket has the original", ctx do
      before = size(ctx.file, "thumbnail")
      lose!(ctx, "thumbnail")
      lose!(ctx, "original")

      log = capture_log(fn -> assert run(ctx.file) == :ok end)

      assert log =~ "no bucket has its original"
      assert size(ctx.file, "thumbnail").file_name == before.file_name
    end

    # The disk may only be unplugged: nothing is written where it was.
    test "writes nothing while the recorded bucket cannot say", ctx do
      root = Local.root(ctx.bucket)
      File.rm_rf!(root)

      assert run(ctx.file) == :ok
      refute File.exists?(root)
    end

    test "is not held back by a bucket that never had the file", ctx do
      other = bucket!(ctx.tmp, "other", 2)
      File.write!(Local.root(other), "not a folder")
      lose!(ctx, "thumbnail")

      assert run(ctx.file) == :ok
      assert File.exists?(path(ctx, "thumbnail"))
    end
  end
end
