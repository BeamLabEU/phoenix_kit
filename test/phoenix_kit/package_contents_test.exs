defmodule PhoenixKit.PackageContentsTest do
  use ExUnit.Case, async: false

  alias Mix.Tasks.PhoenixKit.ReleaseCheck

  @tag :tmp_dir
  test "a Hex build excludes uploaded media and keeps shipped assets", %{tmp_dir: tmp_dir} do
    media_dir = Path.join("priv/media", "package-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(media_dir)
    File.write!(Path.join(media_dir, "upload.jpg"), "generated media")
    on_exit(fn -> File.rm_rf!(media_dir) end)

    tar_path = Path.join(tmp_dir, "phoenix_kit.tar")

    {output, status} =
      System.cmd("mix", ["hex.build", "--output", tar_path],
        env: [{"MIX_ENV", "dev"}],
        stderr_to_stdout: true
      )

    assert status == 0, output
    assert {:ok, outer} = :erl_tar.extract(String.to_charlist(tar_path), [:memory])
    {~c"contents.tar.gz", contents} = List.keyfind(outer, ~c"contents.tar.gz", 0)
    assert {:ok, files} = :erl_tar.extract({:binary, contents}, [:memory, :compressed])
    paths = Enum.map(files, fn {path, _bytes} -> to_string(path) end)

    refute Enum.any?(paths, &String.starts_with?(&1, "priv/media/"))
    assert "priv/static/assets/phoenix_kit.js" in paths
    # The admin half of the hook bundle and Chart.js are fetched by the public
    # file on demand; a package without them breaks the admin area.
    assert "priv/static/assets/phoenix_kit_admin.js" in paths
    assert "priv/static/assets/vendor_libs/chartjs/chart.umd.js" in paths
    # The sitemap in a browser is unstyled without its XSL and CSS files.
    for name <- ~w(sitemap-html.css sitemap-table.css sitemap-minimal.css
                   sitemap-index-table.css sitemap-index-minimal.css
                   sitemap-table.xsl sitemap-minimal.xsl
                   sitemap-index-table.xsl sitemap-index-minimal.xsl) do
      assert "priv/static/assets/#{name}" in paths
    end

    assert "priv/gettext/default.pot" in paths
    assert "lib/phoenix_kit.ex" in paths

    # The package is the library, its guides and its changelog. dev_docs
    # (reviews, plans, handoffs), the tests and the agent instructions are for
    # people working on the repository and are not published.
    roots = paths |> Enum.map(&hd(Path.split(&1))) |> Enum.uniq() |> Enum.sort()
    assert roots == Enum.sort(~w(lib priv guides mix.exs README.md LICENSE CHANGELOG.md))

    assert {:pass, _} = ReleaseCheck.check_package_contents(tar_path)
  end

  @tag :tmp_dir
  test "the release gate rejects runtime media in a built package", %{tmp_dir: tmp_dir} do
    contents_path = Path.join(tmp_dir, "contents.tar.gz")

    assert :ok =
             :erl_tar.create(
               String.to_charlist(contents_path),
               [{~c"priv/media/upload.jpg", "generated media"}],
               [:compressed]
             )

    tar_path = Path.join(tmp_dir, "bad_package.tar")

    assert :ok =
             :erl_tar.create(
               String.to_charlist(tar_path),
               [{~c"contents.tar.gz", File.read!(contents_path)}]
             )

    assert {:fail, message} = ReleaseCheck.check_package_contents(tar_path)
    assert message =~ "priv/media/upload.jpg"
  end

  @tag :tmp_dir
  test "the release gate rejects dev_docs and other repository-only files", %{tmp_dir: tmp_dir} do
    for stray <- [
          "dev_docs/release_reviews/3.13.0/CLAUDE_REVIEW.md",
          "AGENTS.md",
          "test/phoenix_kit_test.exs"
        ] do
      tar_path = package_with(tmp_dir, [{"lib/phoenix_kit.ex", "code"}, {stray, "not for Hex"}])

      assert {:fail, message} = ReleaseCheck.check_package_contents(tar_path)
      assert message =~ stray
      assert message =~ "repository only"
    end

    shipped =
      for path <- ~w(lib/phoenix_kit.ex priv/gettext/default.pot guides/integration.md
                             mix.exs README.md LICENSE CHANGELOG.md),
          do: {path, "shipped"}

    assert {:pass, _} = ReleaseCheck.check_package_contents(package_with(tmp_dir, shipped))
  end

  defp package_with(tmp_dir, files) do
    name = "package-#{System.unique_integer([:positive])}"
    contents_path = Path.join(tmp_dir, "#{name}.contents.tar.gz")
    entries = for {path, body} <- files, do: {String.to_charlist(path), body}
    :ok = :erl_tar.create(String.to_charlist(contents_path), entries, [:compressed])

    tar_path = Path.join(tmp_dir, "#{name}.tar")

    :ok =
      :erl_tar.create(
        String.to_charlist(tar_path),
        [{~c"contents.tar.gz", File.read!(contents_path)}]
      )

    tar_path
  end
end
