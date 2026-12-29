defmodule PhoenixKit.Modules.Storage.AnnotationThumbnailRefreshTest do
  @moduledoc """
  The baked annotated thumbnail ends with the shapes the file has, also when
  they change while a render is running.

  A render reads the annotations first and publishes after `convert`, so a
  change in between is not in what it publishes. The tests hold the render on a
  stand-in `convert` in the `PATH`, which waits for them and then runs the real
  one.
  """
  use PhoenixKit.DataCase, async: false

  import PhoenixKit.TestSupport.LinkCopyHelpers

  alias PhoenixKit.Annotations
  alias PhoenixKit.Annotations.Annotation
  alias PhoenixKit.Modules.Storage.AnnotationThumbnail
  alias PhoenixKit.Modules.Storage.AnnotationThumbnailJob
  alias PhoenixKit.Settings

  @moduletag :tmp_dir

  @key "storage_annotated_thumbnails_enabled"
  @variant "thumbnail_annotated"

  unless imagemagick?(),
    do: @moduletag(skip: "ImageMagick (convert, identify) is not installed")

  setup %{tmp_dir: tmp} do
    if imagemagick?() do
      env = setup_storage(tmp)
      owner = user!("owner", env.n)
      file = upload!(owner, image!(tmp, "photo.jpg"))

      {:ok, _} = Settings.update_boolean_setting(@key, true)
      on_exit(fn -> PhoenixKit.Cache.invalidate(:settings, @key) end)

      Map.merge(env, %{photo: file})
    else
      {:ok, skip: true}
    end
  end

  test "a change made while a render is running queues another one", %{photo: file} do
    rectangle!(file, "#ff0000", 50)

    assert :ok = AnnotationThumbnailJob.enqueue(file.uuid)
    assert [job] = Repo.all(jobs())

    Repo.update_all(jobs(), set: [state: "executing"])
    assert :ok = AnnotationThumbnailJob.enqueue(file.uuid)

    assert [_, _] = Repo.all(jobs())
    assert Repo.get!(Oban.Job, job.id).state == "executing"
  end

  test "a change made while nothing has started yet queues nothing more", %{photo: file} do
    rectangle!(file, "#ff0000", 50)

    assert :ok = AnnotationThumbnailJob.enqueue(file.uuid)
    assert :ok = AnnotationThumbnailJob.enqueue(file.uuid)

    assert [_] = Repo.all(jobs())
  end

  test "a shape added during a render is in the thumbnail", %{photo: file} do
    rectangle!(file, "#ff0000", 50)
    dir = hold_renders!()
    render = start_render(file)

    first = held!(dir, 1)
    rectangle!(file, "#00ff00", 600)
    release!(dir)

    assert {:ok, _} = Task.await(render, 30_000)
    refute first =~ "#00ff00"
    assert List.last(renders(dir)) =~ "#00ff00"
    assert instance(file, @variant)
  end

  test "removing the last shape during a render leaves no thumbnail", %{photo: file} do
    shape = rectangle!(file, "#ff0000", 50)
    dir = hold_renders!()
    render = start_render(file)

    held!(dir, 1)
    {:ok, _} = Annotations.delete(shape.uuid)
    release!(dir)

    assert {:ok, :removed} = Task.await(render, 30_000)
    refute instance(file, @variant)
  end

  test "shapes that keep changing end the attempt with an error", %{photo: file} do
    rectangle!(file, "#ff0000", 50)
    dir = hold_renders!()
    render = start_render(file)

    for round <- 1..3 do
      held!(dir, round)
      rectangle!(file, "#0000ff", 100 * round + 100)
      release!(dir, round)
    end

    assert {:error, :annotations_changed} = Task.await(render, 30_000)
    assert length(renders(dir)) == 3
  end

  # `inserted_at` keeps whole seconds, so shapes drawn together share it. An
  # order that is not fixed reads as a change of the shapes after a render.
  test "shapes of one second are listed in one order", %{photo: file} do
    at = ~U[2026-01-01 12:00:00Z]
    first = "01900000-0000-7000-8000-000000000001"
    second = "01900000-0000-7000-8000-000000000002"

    for uuid <- [second, first] do
      Repo.insert!(%Annotation{
        uuid: uuid,
        file_uuid: file.uuid,
        target_uuid: file.uuid,
        kind: "rectangle",
        geometry: %{"x" => 1, "y" => 1, "w" => 10, "h" => 10},
        inserted_at: at,
        updated_at: at
      })
    end

    assert Enum.map(Annotations.list_for_file(file.uuid), & &1.uuid) == [first, second]
  end

  defp jobs do
    worker = AnnotationThumbnailJob |> Module.split() |> Enum.join(".")
    from(j in Oban.Job, where: j.worker == ^worker)
  end

  defp rectangle!(file, color, x) do
    {:ok, annotation} =
      Annotations.create(%{
        file_uuid: file.uuid,
        kind: "rectangle",
        geometry: %{"x" => x, "y" => 50, "w" => 300, "h" => 200},
        style: %{"color" => color}
      })

    annotation
  end

  defp start_render(file), do: Task.async(fn -> AnnotationThumbnail.refresh(file.uuid) end)

  # A `convert` ahead of the real one in the PATH. A drawing call writes its
  # arguments to `held.N` and waits for `go.N` (or `free`), at most 20 s; every
  # other call goes straight through.
  defp hold_renders! do
    real = System.find_executable("convert")
    dir = Path.join(System.tmp_dir!(), "pk-held-convert-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    stand_in = Path.join(dir, "convert")

    File.write!(stand_in, """
    #!/bin/sh
    case "$*" in
      *-draw*)
        n=1
        while [ -e "#{dir}/held.$n" ]; do n=$((n+1)); done
        printf '%s' "$*" > "#{dir}/held.$n.part"
        mv "#{dir}/held.$n.part" "#{dir}/held.$n"
        i=0
        while [ ! -e "#{dir}/go.$n" ] && [ ! -e "#{dir}/free" ] && [ $i -lt 400 ]; do
          sleep 0.05
          i=$((i+1))
        done
        ;;
    esac
    exec "#{real}" "$@"
    """)

    File.chmod!(stand_in, 0o755)
    path = System.get_env("PATH")
    System.put_env("PATH", dir <> ":" <> path)

    on_exit(fn ->
      System.put_env("PATH", path)
      File.rm_rf(dir)
    end)

    dir
  end

  # The arguments of the n-th drawing call, once it is waiting.
  defp held!(dir, n, tries \\ 400) do
    case File.read(Path.join(dir, "held.#{n}")) do
      {:ok, args} ->
        args

      {:error, :enoent} when tries > 0 ->
        Process.sleep(25)
        held!(dir, n, tries - 1)

      {:error, reason} ->
        flunk("render #{n} did not start: #{inspect(reason)}")
    end
  end

  # Lets every waiting and later render run, or only the n-th.
  defp release!(dir), do: File.touch!(Path.join(dir, "free"))
  defp release!(dir, n), do: File.touch!(Path.join(dir, "go.#{n}"))

  defp renders(dir) do
    dir
    |> Path.join("held.*")
    |> Path.wildcard()
    |> Enum.sort_by(&(&1 |> Path.extname() |> String.trim_leading(".") |> String.to_integer()))
    |> Enum.map(&File.read!/1)
  end
end
