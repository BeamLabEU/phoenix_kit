defmodule PhoenixKit.Install.TouchedFilesTest do
  # Not async: around/2's test swaps the global Mix.shell.
  use ExUnit.Case, async: false

  alias PhoenixKit.Install.TouchedFiles

  @moduletag :tmp_dir

  defp write(root, rel, content) do
    path = Path.join(root, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  test "lists created, changed and removed files, sorted", %{tmp_dir: root} do
    write(root, "mix.exs", "old")
    write(root, "config/config.exs", "same")
    write(root, "assets/css/app.css", "a")
    write(root, "lib/gone.ex", "x")

    before = TouchedFiles.snapshot(root)

    write(root, "mix.exs", "new")
    write(root, "assets/css/app.css", "b")
    write(root, "priv/repo/migrations/1_step.exs", "m")
    File.rm!(Path.join(root, "lib/gone.ex"))

    assert TouchedFiles.diff(before, TouchedFiles.snapshot(root)) ==
             {["priv/repo/migrations/1_step.exs"], ["assets/css/app.css", "mix.exs"],
              ["lib/gone.ex"]}
  end

  test "a file rewritten with the same bytes is not listed", %{tmp_dir: root} do
    write(root, "config/config.exs", "same")
    before = TouchedFiles.snapshot(root)
    write(root, "config/config.exs", "same")

    assert TouchedFiles.diff(before, TouchedFiles.snapshot(root)) == {[], [], []}
  end

  test "skips node_modules, uploads and folders outside the roots", %{tmp_dir: root} do
    before = TouchedFiles.snapshot(root)

    write(root, "assets/node_modules/x/index.js", "x")
    write(root, "priv/static/uploads/a.png", "x")
    write(root, "deps/foo/mix.exs", "x")
    write(root, "_build/dev/x", "x")
    write(root, "README.md", "x")

    assert TouchedFiles.diff(before, TouchedFiles.snapshot(root)) == {[], [], []}
  end

  test "summary text names each group; nothing to say is nil" do
    assert TouchedFiles.summary({[], [], []}) == nil
    assert TouchedFiles.summary(:unknown) == nil

    text = TouchedFiles.summary({["a.exs"], ["mix.exs"], []})
    assert text =~ "created:\n    a.exs"
    assert text =~ "changed:\n    mix.exs"
    refute text =~ "removed:"
  end

  test "around/2 prints once for nested calls and returns the result", %{tmp_dir: root} do
    previous = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(previous) end)

    result =
      TouchedFiles.around(root, fn ->
        TouchedFiles.around(root, fn -> write(root, "lib/a.ex", "a") end)
        :done
      end)

    assert result == :done
    assert_received {:mix_shell, :info, [text]}
    assert text =~ "lib/a.ex"
    refute_received {:mix_shell, :info, _}
  end
end
