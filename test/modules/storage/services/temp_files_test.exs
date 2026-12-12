defmodule PhoenixKit.Modules.Storage.TempFilesTest do
  @moduledoc """
  Temp files of storage processing must not outlive a killed job.

  Every cleanup was an `after`, which does not run when Oban kills a job at its
  timeout: a production host collected 6.6 GB of originals and renditions in
  its temp dir, three copies of one video among them, one per attempt.
  """

  use ExUnit.Case, async: false

  alias PhoenixKit.Modules.Storage.TempFiles

  setup do
    tmp = Path.join(System.tmp_dir!(), "pk_temp_files_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    previous = System.get_env("TMPDIR")
    System.put_env("TMPDIR", tmp)
    start_supervised!({Registry, keys: :unique, name: TempFiles.registry()})

    on_exit(fn ->
      if previous, do: System.put_env("TMPDIR", previous), else: System.delete_env("TMPDIR")
      File.rm_rf(tmp)
    end)

    %{tmp: tmp}
  end

  # Ages a file or directory to `hours` ago.
  defp age!(path, hours) do
    File.touch!(path, System.os_time(:second) - hours * 3600)
    path
  end

  defp write!(path) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "x")
    path
  end

  test "a path outside a job is in the temp root; inside one, in the job's directory", %{
    tmp: tmp
  } do
    assert Path.dirname(TempFiles.path("phoenix_kit", ".mp4")) == Path.join(tmp, "phoenix_kit")
    assert TempFiles.path("phoenix_kit", ".mp4") =~ ~r/phoenix_kit_[0-9a-f]{16}\.mp4\z/

    TempFiles.with_job_dir("job-1", fn ->
      assert Path.dirname(TempFiles.path("x")) == TempFiles.job_dir("job-1")
      assert File.dir?(TempFiles.job_dir("job-1"))
    end)

    refute File.exists?(TempFiles.job_dir("job-1"))
    assert TempFiles.current() == nil
  end

  test "an attempt starts by removing what a killed attempt of the same job left" do
    leftover = write!(Path.join(TempFiles.job_dir("job-2"), "phoenix_kit_original.mp4"))

    TempFiles.with_job_dir("job-2", fn -> refute File.exists?(leftover) end)
  end

  test "the directory is removed when the run raises" do
    assert_raise RuntimeError, fn ->
      TempFiles.with_job_dir("job-3", fn ->
        write!(TempFiles.path("x"))
        raise "boom"
      end)
    end

    refute File.exists?(TempFiles.job_dir("job-3"))
  end

  test "a task that adopts the job's directory writes into it" do
    TempFiles.with_job_dir("job-4", fn ->
      dir = TempFiles.current()

      path =
        Task.async(fn ->
          TempFiles.adopt(dir)
          TempFiles.path("variant")
        end)
        |> Task.await()

      assert Path.dirname(path) == TempFiles.job_dir("job-4")
    end)
  end

  test "a killed job's directory stays until removed as an orphan" do
    test = self()

    pid =
      spawn(fn ->
        TempFiles.with_job_dir("job-5", fn ->
          write!(TempFiles.path("phoenix_kit", ".mp4"))
          send(test, :written)
          Process.sleep(:infinity)
        end)
      end)

    assert_receive :written
    # While it runs, nobody else removes it.
    TempFiles.remove_orphaned("job-5")
    assert File.dir?(TempFiles.job_dir("job-5"))

    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    # `after` did not run.
    assert File.dir?(TempFiles.job_dir("job-5"))

    TempFiles.remove_orphaned("job-5")
    refute File.exists?(TempFiles.job_dir("job-5"))
  end

  test "a job name must be a single path component" do
    for name <- ["", ".", "..", "nested/job", "../other", "nested\\job"] do
      assert_raise ArgumentError, fn -> TempFiles.job_dir(name) end
    end
  end

  test "cleanup never follows a linked temp root or jobs directory", %{tmp: tmp} do
    other = Path.join(tmp, "elsewhere")
    file = other |> Path.join("job-1/original") |> write!() |> age!(5)
    age!(Path.dirname(file), 5)

    for link <- [TempFiles.root(), Path.join(TempFiles.root(), "jobs")] do
      File.mkdir_p!(Path.dirname(link))
      File.ln_s!(other, link)
      assert TempFiles.sweep() == 0
      TempFiles.remove_orphaned("job-1")
      assert_raise ArgumentError, fn -> TempFiles.with_job_dir("job-1", fn -> :ok end) end
      assert File.exists?(file)
      File.rm!(link)
    end
  end

  test "the sweep removes old leftovers and nothing else", %{tmp: tmp} do
    root = TempFiles.root()

    old_loose = root |> Path.join("phoenix_kit_aaaa.mp4") |> write!() |> age!(4)
    new_loose = root |> Path.join("phoenix_kit_bbbb.mp4") |> write!()
    old_scratch = Path.join(root, "pk_heif_hdr_1")
    old_scratch |> Path.join("a.png") |> write!() |> age!(4)
    age!(old_scratch, 4)

    old_job = TempFiles.job_dir("process-file-1")
    old_job |> Path.join("phoenix_kit_x.mp4") |> write!() |> age!(4)
    age!(old_job, 4)

    # A job directory whose original is old but whose rendition is still being written.
    busy_job = TempFiles.job_dir("process-file-2")
    busy_job |> Path.join("phoenix_kit_x.mp4") |> write!() |> age!(4)
    busy_job |> Path.join("phoenix_kit_variant_y.mp4") |> write!()
    age!(busy_job, 4)

    # What older releases left directly in the temp dir.
    legacy = tmp |> Path.join("phoenix_kit_0123456789abcdef.mp4") |> write!() |> age!(4)

    legacy_variant =
      tmp |> Path.join("phoenix_kit_variant_0123456789abcdef.mp4") |> write!() |> age!(4)

    legacy_bare = tmp |> Path.join("phoenix_kit_fedcba9876543210") |> write!() |> age!(4)
    legacy_new = tmp |> Path.join("phoenix_kit_1111111111111111.mp4") |> write!()

    # Never ours: another module's directories, and names that only look alike.
    photos = tmp |> Path.join("phoenix_kit_photos_fetches/a.jpg") |> write!() |> age!(4)
    age!(Path.dirname(photos), 4)
    staging = tmp |> Path.join("phoenix_kit_photos_staging") |> tap(&File.mkdir_p!/1) |> age!(4)
    lookalike = tmp |> Path.join("phoenix_kit_settings.json") |> write!() |> age!(4)
    other = tmp |> Path.join("someone_else.mp4") |> write!() |> age!(4)

    assert TempFiles.sweep(max_age: :timer.hours(3)) == 6

    for gone <- [old_loose, old_scratch, old_job, legacy, legacy_variant, legacy_bare],
        do: refute(File.exists?(gone), gone)

    for kept <- [new_loose, busy_job, legacy_new, photos, staging, lookalike, other],
        do: assert(File.exists?(kept), kept)
  end

  test "the sweep leaves a job directory a live process owns, however old" do
    test = self()

    start_supervised!(
      {Task,
       fn ->
         TempFiles.with_job_dir("process-file-9", fn ->
           TempFiles.current() |> Path.join("a") |> write!() |> age!(10)
           age!(TempFiles.current(), 10)
           send(test, :ready)
           Process.sleep(:infinity)
         end)
       end}
    )

    assert_receive :ready
    assert TempFiles.sweep(max_age: :timer.hours(3)) == 0
    assert File.dir?(TempFiles.job_dir("process-file-9"))
  end
end
