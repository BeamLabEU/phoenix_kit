defmodule PhoenixKit.Modules.Storage.ProcessFileJobFailureTest do
  @moduledoc """
  A file whose processing never succeeds does not stay "processing" for good.

  The upload leaves a file `"processing"` and only a successful run of
  `ProcessFileJob` makes it `"active"`. When the original cannot be read, or
  the run raises, every attempt failed and nothing ever changed the status, so
  the file showed as processing in every view indefinitely. The last failing
  attempt now marks it `"failed"`, which the interface and the reconciler
  already handle.
  """

  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.ProcessFileJob
  alias PhoenixKit.Modules.Storage.TempFiles
  alias PhoenixKit.Users.Auth

  defp user! do
    {:ok, user} =
      Auth.register_user(%{
        "email" => "job-failure-#{System.unique_integer([:positive])}@example.com",
        "password" => "ValidPassword123!"
      })

    user
  end

  defp file!(status \\ "processing", attrs \\ %{}) do
    user = user!()

    {:ok, file} =
      Storage.create_file(
        %{
          original_file_name: "broken.png",
          file_name: "broken.png",
          file_path: "x/broken.png",
          mime_type: "image/png",
          file_type: "image",
          ext: "png",
          file_checksum: Ecto.UUID.generate(),
          user_file_checksum: Ecto.UUID.generate(),
          size: 1,
          status: status,
          user_uuid: user.uuid
        }
        |> Map.merge(attrs)
      )

    file
  end

  defp job(file, attempt, max \\ 3) do
    %Oban.Job{
      args: %{"file_uuid" => file.uuid, "filename" => "broken.png"},
      attempt: attempt,
      max_attempts: max
    }
  end

  defp status(file), do: Storage.get_file(file.uuid).status

  test "the last failing attempt marks a processing file failed" do
    file = file!()
    Storage.subscribe_to_file_events()

    assert {:error, _} = ProcessFileJob.perform(job(file, 3))

    assert status(file) == "failed"
    uuid = file.uuid
    assert_receive {:phoenix_kit_file_processed, ^uuid}, 1_000
  end

  test "an earlier attempt leaves it processing, so the retry has something to fix" do
    file = file!()

    assert {:error, _} = ProcessFileJob.perform(job(file, 1))
    assert {:error, _} = ProcessFileJob.perform(job(file, 2))

    assert status(file) == "processing"
  end

  test "a file that is already active is never marked failed" do
    file = file!("active")

    assert {:error, _} = ProcessFileJob.perform(job(file, 3))

    assert status(file) == "active"
  end

  test "a file that is gone is not a crash" do
    file = file!()
    {:ok, _} = PhoenixKit.RepoHelper.repo().delete(file)

    assert {:error, :file_not_found} = ProcessFileJob.perform(job(file, 3))
  end

  describe "a run Oban killed (its timeout, a linked exit)" do
    setup do
      tmp = Path.join(System.tmp_dir!(), "pk_killed_job_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      previous = System.get_env("TMPDIR")
      System.put_env("TMPDIR", tmp)
      start_supervised!({Registry, keys: :unique, name: TempFiles.registry()})

      on_exit(fn ->
        if previous, do: System.put_env("TMPDIR", previous), else: System.delete_env("TMPDIR")
        File.rm_rf(tmp)
      end)

      :ok
    end

    # What Oban reports, from a process of its own, once the killed run is dead.
    defp report_killed(file, attempt, state) do
      job = %Oban.Job{
        id: 4242,
        worker: inspect(ProcessFileJob),
        args: %{"file_uuid" => file.uuid, "filename" => "broken.png"},
        attempt: attempt,
        max_attempts: 3
      }

      meta = %{job: job, state: state, kind: :error, error: %Oban.TimeoutError{}}
      ProcessFileJob.handle_oban_exception([:oban, :job, :exception], %{}, meta, nil)
    end

    defp leftover!(file) do
      path =
        Path.join(TempFiles.job_dir("process-file-4242-#{file.uuid}"), "phoenix_kit_original.mp4")

      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "711 MB, once")
      path
    end

    test "its temp directory is removed, and the file left processing for the retry" do
      file = file!()
      path = leftover!(file)

      assert report_killed(file, 1, :failure) == :ok

      refute File.exists?(Path.dirname(path))
      assert status(file) == "processing"
    end

    test "the last attempt marks the file failed, which its rescue never got to" do
      file = file!()
      leftover!(file)

      report_killed(file, 3, :discard)

      assert status(file) == "failed"
    end

    test "the same job number in another installation leaves our attempt alone" do
      file = file!()
      path = leftover!(file)
      assert :ok = report_killed(file!(), 1, :failure)
      assert File.exists?(path)
    end

    test "another worker's failure is not this job's" do
      file = file!()
      path = leftover!(file)

      meta = %{
        job: %Oban.Job{
          id: 4242,
          worker: "Other.Worker",
          args: %{"file_uuid" => file.uuid},
          attempt: 3,
          max_attempts: 3
        },
        state: :discard
      }

      ProcessFileJob.handle_oban_exception([:oban, :job, :exception], %{}, meta, nil)

      assert File.exists?(path)
      assert status(file) == "processing"
    end
  end

  describe "timeout/1" do
    setup do
      previous = Application.get_env(:phoenix_kit, :file_processing_timeout)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:phoenix_kit, :file_processing_timeout, previous),
          else: Application.delete_env(:phoenix_kit, :file_processing_timeout)
      end)

      Application.delete_env(:phoenix_kit, :file_processing_timeout)
      :ok
    end

    defp timeout_of(file), do: ProcessFileJob.timeout(job(file, 1))

    test "grows with the size of a video" do
      video =
        file!("processing", %{
          file_type: "video",
          mime_type: "video/mp4",
          ext: "mp4",
          size: 711 * 1024 * 1024
        })

      assert timeout_of(video) == :timer.minutes(5) + div(711 * :timer.minutes(60), 1024)
      assert timeout_of(file!()) == :timer.minutes(5)
    end

    test "is capped, and configurable" do
      huge = file!("processing", %{file_type: "video", size: 50 * 1024 * 1024 * 1024})
      assert timeout_of(huge) == :timer.hours(6)

      Application.put_env(:phoenix_kit, :file_processing_timeout,
        base: :timer.minutes(1),
        video_per_gb: :timer.minutes(10),
        max: :timer.minutes(30)
      )

      assert timeout_of(huge) == :timer.minutes(30)

      Application.put_env(:phoenix_kit, :file_processing_timeout, :timer.minutes(20))
      assert timeout_of(huge) == :timer.minutes(20)

      Application.put_env(:phoenix_kit, :file_processing_timeout, :infinity)
      assert timeout_of(huge) == :infinity
    end

    test "a file that is gone gets the base timeout" do
      file = file!()
      {:ok, _} = PhoenixKit.RepoHelper.repo().delete(file)

      assert timeout_of(file) == :timer.minutes(5)
    end
  end
end
