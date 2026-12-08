defmodule PhoenixKit.Install.ViewerLibrariesTest do
  @moduledoc """
  Vendoring the viewer/editor libraries into the host (Part B1 of
  dev_docs/plans/2026-10-07-self-hosted-viewer-libraries.md): versioned,
  content-hashed names; an unchanged compile touches nothing; old names are
  never deleted; no CDN URL, even for a host that still sets the retired
  `library_cdn_fallback`; the core-committed SortableJS checked against its
  recorded checksum.
  """
  use ExUnit.Case, async: false

  alias Mix.Tasks.Compile.PhoenixKitJsSources, as: Compiler
  alias PhoenixKit.Install.ViewerLibraries

  setup do
    root = Path.join(System.tmp_dir!(), "pk_viewer_libs_#{System.unique_integer([:positive])}")
    previous = Application.get_env(:phoenix_kit, :library_cdn_fallback)

    on_exit(fn ->
      File.rm_rf(root)

      if is_nil(previous),
        do: Application.delete_env(:phoenix_kit, :library_cdn_fallback),
        else: Application.put_env(:phoenix_kit, :library_cdn_fallback, previous)
    end)

    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
    %{root: root}
  end

  defp lib_path(root, file), do: Path.join([root, ViewerLibraries.lib_dir(), file])

  test "every library lands at a versioned, content-hashed name", %{root: root} do
    facts = ViewerLibraries.vendor!(root)

    assert Enum.sort(Map.keys(facts)) ==
             ~w(cally chartjs etcher fresco leaf panzoom pdfjs pdfjs_worker sortable tessera wavesurfer)

    assert facts["cally"].file =~ ~r/\Acally-0\.9\.2-[0-9a-f]{8}\.js\z/
    assert facts["panzoom"].file =~ ~r/\Apanzoom-4\.6\.0-[0-9a-f]{8}\.js\z/
    assert facts["chartjs"].file =~ ~r/\Achartjs-4\.5\.1-[0-9a-f]{8}\.js\z/
    assert facts["wavesurfer"].file =~ ~r/\Awavesurfer-7\.12\.12-[0-9a-f]{8}\.js\z/
    assert facts["sortable"].file =~ ~r/\Asortable-1\.15\.0-[0-9a-f]{8}\.js\z/

    for {_name, fact} <- facts do
      assert Map.keys(fact) == [:file], "a file name and nothing else: no CDN URL"
      assert File.regular?(lib_path(root, fact.file))
    end
  end

  test "an unchanged vendor touches nothing, and a previous name is never deleted", %{root: root} do
    facts = ViewerLibraries.vendor!(root)
    path = lib_path(root, facts["fresco"].file)
    File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})
    stale = lib_path(root, "fresco-0.0.1-deadbeef.js")
    File.write!(stale, "old build")

    assert ViewerLibraries.vendor!(root) == facts
    assert File.stat!(path).mtime == {{2000, 1, 1}, {0, 0, 0}}, "not rewritten"
    assert File.exists?(stale), "an open tab or a rolling deploy may still ask for it"
  end

  test "different bytes under the same version get a different name" do
    a = ViewerLibraries.file_name("fresco", "0.13.1", "one")
    b = ViewerLibraries.file_name("fresco", "0.13.1", "two")
    assert a != b
  end

  test "the retired CDN setting adds no URL, and the compile says to remove it", %{root: root} do
    Application.put_env(:phoenix_kit, :library_cdn_fallback, true)
    facts = ViewerLibraries.vendor!(root)

    for {_name, fact} <- facts, do: assert(Map.keys(fact) == [:file])
    refute ViewerLibraries.facts_js(facts) =~ "cdn"

    assert_received {:mix_shell, :info,
                     [
                       "[PhoenixKit] config :phoenix_kit, :library_cdn_fallback is no longer used" <>
                         _
                     ]}
  end

  test "a host without the setting is told nothing about it", %{root: root} do
    Application.delete_env(:phoenix_kit, :library_cdn_fallback)
    ViewerLibraries.vendor!(root)

    refute_received {:mix_shell, :info,
                     ["[PhoenixKit] config :phoenix_kit, :library_cdn_fallback" <> _]}
  end

  test "every library committed in core is the exact upstream file its manifest names, with its licence" do
    committed = for %{sha256: _} = lib <- ViewerLibraries.libraries(), do: lib

    assert committed |> Enum.map(& &1.name) |> Enum.sort() ==
             ~w(cally chartjs panzoom pdfjs pdfjs_worker sortable wavesurfer)

    for %{name: name, sha256: expected, source: {:phoenix_kit, path}} <- committed do
      full = Path.join(to_string(:code.priv_dir(:phoenix_kit)), path)
      content = File.read!(full)

      assert :crypto.hash(:sha256, content) |> Base.encode16(case: :lower) == expected,
             "#{name} differs from its recorded upstream file"

      dir = Path.dirname(full)

      assert Enum.any?(~w(LICENSE MIT-License.txt), &File.exists?(Path.join(dir, &1))),
             "#{name} ships without its licence"

      assert File.read!(Path.join(dir, "README.md")) =~ expected,
             "#{name}'s README names its checksum"
    end
  end

  for name <- ~w(wavesurfer cally) do
    test "#{name} is one self-contained module: nothing it imports would be missing" do
      %{source: {:phoenix_kit, path}} =
        Enum.find(ViewerLibraries.libraries(), &(&1.name == unquote(name)))

      js = File.read!(Path.join(to_string(:code.priv_dir(:phoenix_kit)), path))

      refute js =~ ~r/(from|import)\s*\(?\s*['"]\.{1,2}\//,
             "a relative import would 404 beside the copied file"

      refute js =~ "new Worker("
    end
  end

  # PDF.js is two files: the library, and the worker it starts from the URL the
  # `PdfPages` hook gives it. Neither may reach for a file beside itself, and the
  # library has to take that URL the way the hook sets it.
  test "pdf.js and its worker import nothing beside them, and the worker's URL is a setting" do
    for name <- ~w(pdfjs pdfjs_worker) do
      %{source: {:phoenix_kit, path}} = Enum.find(ViewerLibraries.libraries(), &(&1.name == name))
      js = File.read!(Path.join(to_string(:code.priv_dir(:phoenix_kit)), path))

      refute js =~ ~r/(from|import)\s*\(?\s*['"]\.{1,2}\//,
             "#{name}: a relative import would 404 beside the copied file"
    end

    %{source: {:phoenix_kit, path}} =
      Enum.find(ViewerLibraries.libraries(), &(&1.name == "pdfjs"))

    js = File.read!(Path.join(to_string(:code.priv_dir(:phoenix_kit)), path))
    assert js =~ "GlobalWorkerOptions"
    assert js =~ "workerSrc"
  end

  # The waveform hook hands it the page's style nonce; an upgrade that dropped the option would
  # leave its shadow-root <style> blocked under a nonce policy, with nothing else failing.
  test "wavesurfer still takes a nonce for the style it writes" do
    %{source: {:phoenix_kit, path}} =
      Enum.find(ViewerLibraries.libraries(), &(&1.name == "wavesurfer"))

    js = File.read!(Path.join(to_string(:code.priv_dir(:phoenix_kit)), path))

    assert js =~ "options.cspNonce"
  end

  test "the facts are one JS statement naming every file", %{root: root} do
    js = root |> ViewerLibraries.vendor!() |> ViewerLibraries.facts_js()

    assert js =~ ~r/\Awindow\.PHOENIX_KIT_LIBS=\{.*\};\z/
    assert js =~ ~s("sortable":{"file":"sortable-1.15.0-)
    refute js =~ "cdn"
  end

  test "vendor_all writes bundle, libraries and facts together — the path update and install take",
       %{root: root} do
    :ok = Compiler.vendor_all(root)

    modules = File.read!(Path.join(root, "priv/static/assets/vendor/phoenix_kit_modules.js"))
    assert modules =~ "window.PHOENIX_KIT_LIBS="
    assert File.exists?(Path.join(root, "priv/static/assets/vendor/phoenix_kit.js"))

    [_, json] = Regex.run(~r/window\.PHOENIX_KIT_LIBS=(\{.*?\});/, modules)

    for {_name, %{"file" => file}} <- Jason.decode!(json) do
      assert File.regular?(lib_path(root, file)), "#{file} named by the facts is on disk"
    end

    # Identical output when run again, as from `mix phoenix_kit.update`.
    before = File.read!(Path.join(root, "priv/static/assets/vendor/phoenix_kit_modules.js"))
    :ok = Compiler.vendor_all(root)

    assert File.read!(Path.join(root, "priv/static/assets/vendor/phoenix_kit_modules.js")) ==
             before
  end

  describe "the admin bundle" do
    test "vendor_all vendors phoenix_kit_admin.js as the \"admin\" library and names it in the facts",
         %{root: root} do
      :ok = Compiler.vendor_all(root)

      modules = File.read!(Path.join(root, "priv/static/assets/vendor/phoenix_kit_modules.js"))
      [_, json] = Regex.run(~r/window\.PHOENIX_KIT_LIBS=(\{.*?\});/, modules)
      assert %{"admin" => %{"file" => file} = admin} = Jason.decode!(json)

      vsn = to_string(Application.spec(:phoenix_kit, :vsn))
      assert file =~ ~r/\Aadmin-#{Regex.escape(vsn)}-[0-9a-f]{8}\.js\z/
      assert Map.keys(admin) == ["file"], "a bundle built on the host has no CDN copy"

      source =
        Path.join(to_string(:code.priv_dir(:phoenix_kit)), "static/assets/phoenix_kit_admin.js")

      assert File.read!(lib_path(root, file)) == File.read!(source)
    end

    test "an unchanged compile rewrites nothing, and a changed bundle gets a new name", %{
      root: root
    } do
      :ok = Compiler.vendor_all(root)
      %{"admin" => %{"file" => file}} = facts_of(root)
      path = lib_path(root, file)
      File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})

      :ok = Compiler.vendor_all(root)
      assert File.stat!(path).mtime == {{2000, 1, 1}, {0, 0, 0}}

      a = ViewerLibraries.file_name("admin", "3.0.0", "one")
      b = ViewerLibraries.file_name("admin", "3.0.0", "two")
      assert a != b
      assert a =~ ~r/\Aadmin-3\.0\.0-[0-9a-f]{8}\.js\z/
    end
  end

  describe "where the libraries are served from" do
    setup do
      previous = Application.get_env(:phoenix_kit, :library_base_url)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:phoenix_kit, :library_base_url),
          else: Application.put_env(:phoenix_kit, :library_base_url, previous)
      end)
    end

    test "unconfigured, the facts carry the compiler's default under a key of its own", %{
      root: root
    } do
      :ok = Compiler.vendor_all(root)
      modules = File.read!(Path.join(root, "priv/static/assets/vendor/phoenix_kit_modules.js"))

      # Not window.PHOENIX_KIT_LIB_BASE: that one overrides the tag the bundle was
      # loaded from, which is right for a CDN or a path prefix, so a default must
      # not claim it.
      assert modules =~
               ~s(window.PHOENIX_KIT_LIB_BASE_DEFAULT=window.PHOENIX_KIT_LIB_BASE_DEFAULT||"/assets/vendor/lib/";)

      refute modules =~ ~r/window\.PHOENIX_KIT_LIB_BASE=/
      assert ViewerLibraries.base_url!() == nil
    end

    test "a host that serves its assets elsewhere says where, and a host's own window value still wins",
         %{root: root} do
      Application.put_env(
        :phoenix_kit,
        :library_base_url,
        "https://cdn.example.test/app/assets/vendor/lib"
      )

      :ok = Compiler.vendor_all(root)
      modules = File.read!(Path.join(root, "priv/static/assets/vendor/phoenix_kit_modules.js"))

      assert modules =~
               ~s(window.PHOENIX_KIT_LIB_BASE=window.PHOENIX_KIT_LIB_BASE||"https://cdn.example.test/app/assets/vendor/lib/";)

      refute modules =~ "PHOENIX_KIT_LIB_BASE_DEFAULT"
    end

    test "a base that is not a string is refused loudly", %{root: root} do
      Application.put_env(:phoenix_kit, :library_base_url, :nope)
      assert_raise Mix.Error, ~r/library_base_url/, fn -> Compiler.vendor_all(root) end
    end

    test "a base that is neither an absolute path nor a URL is used but flagged at compile time" do
      Application.put_env(:phoenix_kit, :library_base_url, "assets/vendor/lib")
      assert ViewerLibraries.base_url!() == "assets/vendor/lib/"
      assert_received {:mix_shell, :info, [msg]}
      assert msg =~ "library_base_url"
      assert msg =~ "absolute path"

      for ok <- ["/assets/vendor/lib/", "https://cdn.example.test/x", "http://localhost:4000/lib"] do
        Application.put_env(:phoenix_kit, :library_base_url, ok)
        ViewerLibraries.base_url!()
        refute_received {:mix_shell, :info, _}
      end
    end
  end

  describe "minifying what the compiler writes" do
    setup do
      previous = Application.get_env(:phoenix_kit, :minify_libraries)
      previous_fun = Application.get_env(:phoenix_kit, :js_minifier)

      on_exit(fn ->
        restore(:minify_libraries, previous)
        restore(:js_minifier, previous_fun)
      end)

      Application.put_env(:phoenix_kit, :minify_libraries, true)
    end

    defp restore(key, nil), do: Application.delete_env(:phoenix_kit, key)
    defp restore(key, value), do: Application.put_env(:phoenix_kit, key, value)

    # Stand-in for the host's esbuild, which the test environment does not have.
    def fake_minifier(content), do: {:ok, "/*min*/" <> String.replace(content, ~r/\s+/, " ")}
    def failing_minifier(_content), do: {:error, "esbuild exited 1"}

    test "the vendored phoenix_kit.js, the admin bundle and phoenix_kit_modules.js all go through the minifier",
         %{root: root} do
      Application.put_env(:phoenix_kit, :js_minifier, {__MODULE__, :fake_minifier})
      :ok = Compiler.vendor_all(root)

      vendor = Path.join(root, "priv/static/assets/vendor")
      assert File.read!(Path.join(vendor, "phoenix_kit.js")) =~ ~r/\A\/\*min\*\//

      # The install facts keep their JSON shape (the doctor and people read them);
      # what follows them is what the minifier gets.
      modules = File.read!(Path.join(vendor, "phoenix_kit_modules.js"))
      assert modules =~ ~s(window.PHOENIX_KIT_LIBS={"admin":{"file":")

      %{"admin" => %{"file" => file}} = facts_of(root)
      assert file =~ ~r/\.min\.js\z/
      assert File.read!(lib_path(root, file)) =~ ~r/\A\/\*min\*\//
    end

    test "the minified result is stable: a second compile writes nothing", %{root: root} do
      Application.put_env(:phoenix_kit, :js_minifier, {__MODULE__, :fake_minifier})
      :ok = Compiler.vendor_all(root)
      path = Path.join(root, "priv/static/assets/vendor/phoenix_kit_modules.js")
      File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})

      :ok = Compiler.vendor_all(root)
      assert File.stat!(path).mtime == {{2000, 1, 1}, {0, 0, 0}}
    end

    test "a minifier that fails costs nothing but the size: readable files, no raise", %{
      root: root
    } do
      Application.put_env(:phoenix_kit, :js_minifier, {__MODULE__, :failing_minifier})
      assert :ok = Compiler.vendor_all(root)

      vendor = Path.join(root, "priv/static/assets/vendor")
      refute File.read!(Path.join(vendor, "phoenix_kit.js")) =~ "/*min*/"
      assert File.read!(Path.join(vendor, "phoenix_kit_modules.js")) =~ "window.PHOENIX_KIT_LIBS="
      %{"admin" => %{"file" => file}} = facts_of(root)
      refute file =~ ~r/\.min\.js\z/
    end

    def scripted_minifier(content), do: Application.get_env(:phoenix_kit, :test_minify).(content)

    test "nothing to minify is not sent to the minifier: a host without module bundles gets no false note",
         %{root: root} do
      test = self()

      # Like esbuild, which writes nothing for an empty input and calls that an error.
      Application.put_env(:phoenix_kit, :js_minifier, {__MODULE__, :scripted_minifier})

      Application.put_env(:phoenix_kit, :test_minify, fn content ->
        send(test, {:minified, content})

        if String.trim(content) == "",
          do: {:error, "esbuild wrote nothing"},
          else: {:ok, "/*min*/"}
      end)

      on_exit(fn -> Application.delete_env(:phoenix_kit, :test_minify) end)

      for empty <- ["", "   ", "\n  \n"] do
        assert ViewerLibraries.maybe_minify(empty, "x") == empty
      end

      refute_received {:minified, _}
      assert collect_notes([]) == []

      # And the compiler's own run: no module declares a bundle, so the part after
      # the facts is empty.
      assert :ok = Compiler.vendor_all(root)
      assert collect_notes([]) == [], "no 'Could not minify' for a body that is empty"
      modules = File.read!(Path.join(root, "priv/static/assets/vendor/phoenix_kit_modules.js"))
      assert modules =~ "PHOENIX_KIT_LIBS"
      refute_received {:minified, ""}
    end

    for {label, answer} <- [
          {"nothing at all", quote(do: :ok)},
          {"an empty file", quote(do: {:ok, ""})},
          {"something that is not a file", quote(do: {:ok, 42})},
          {"an error that is not a string", quote(do: {:error, :boom})},
          {"a raise", quote(do: raise("boom"))},
          {"an exit", quote(do: exit(:boom))}
        ] do
      test "a minifier that answers #{label} is a failed minify: readable files, one note, no crash",
           %{root: root} do
        Application.put_env(:phoenix_kit, :js_minifier, {__MODULE__, :scripted_minifier})
        Application.put_env(:phoenix_kit, :test_minify, fn _ -> unquote(answer) end)
        on_exit(fn -> Application.delete_env(:phoenix_kit, :test_minify) end)

        assert :ok = Compiler.vendor_all(root)

        vendor = Path.join(root, "priv/static/assets/vendor")
        assert File.read!(Path.join(vendor, "phoenix_kit.js")) =~ "PhoenixKit JavaScript Bundle"
        assert File.read!(Path.join(vendor, "phoenix_kit_modules.js")) =~ "PHOENIX_KIT_LIBS"
        %{"admin" => %{"file" => file}} = facts_of(root)
        refute file =~ ~r/\.min\.js\z/
        assert File.stat!(lib_path(root, file)).size > 0

        notes = collect_notes([])
        assert length(notes) == 1, "one line per compile, not one per file: #{inspect(notes)}"
        assert hd(notes) =~ "Could not minify"
      end
    end

    defp collect_notes(acc) do
      receive do
        {:mix_shell, :info, [msg]} ->
          collect_notes(if msg =~ "Could not minify", do: [msg | acc], else: acc)
      after
        0 -> Enum.reverse(acc)
      end
    end

    test "a minifier module that is not compiled yet is named, and the note does not send the host to install esbuild",
         %{root: root} do
      # A host's own module is compiled after the :phoenix_kit_js_sources compiler
      # (which the install puts first), so on a clean build it is not there yet.
      Application.put_env(
        :phoenix_kit,
        :js_minifier,
        {Module.concat([HostMinifierNotCompiledYet]), :minify}
      )

      assert :ok = Compiler.vendor_all(root)

      vendor = Path.join(root, "priv/static/assets/vendor")
      assert File.read!(Path.join(vendor, "phoenix_kit.js")) =~ "PhoenixKit JavaScript Bundle"

      assert [note] = collect_notes([])
      assert note =~ "HostMinifierNotCompiledYet.minify/1"
      assert note =~ "not available"
      assert note =~ "from a dependency"
      refute note =~ "Install esbuild"
    end

    test "a missing esbuild still says to install it" do
      Application.delete_env(:phoenix_kit, :js_minifier)

      case ViewerLibraries.minify("var a = 1;") do
        {:ok, _} ->
          :ok

        {:error, _no_esbuild} ->
          ViewerLibraries.reset_minify_note()
          assert ViewerLibraries.maybe_minify("var a = 1;", "x") == "var a = 1;"
          assert [note] = collect_notes([])
          assert note =~ "Install esbuild"
          refute note =~ "from a dependency"
      end
    end

    test "with a real esbuild, minifying already minified output changes nothing that runs" do
      # The test environment has no esbuild (core lists it for :dev only), so this
      # runs where one is installed and passes quietly elsewhere; the JS tests were
      # also run by hand against the output of one and of two real esbuild passes.
      Application.delete_env(:phoenix_kit, :js_minifier)

      source =
        "var answer = 40 + 2;\nfunction greet(name) { return 'hi ' + name; }\nwindow.x = greet(answer);"

      case ViewerLibraries.minify(source) do
        {:ok, once} ->
          assert {:ok, twice} = ViewerLibraries.minify(once)
          assert byte_size(twice) <= byte_size(once)
          assert twice =~ "window.x="

        {:error, _no_esbuild} ->
          :ok
      end
    end

    test "development builds stay readable unless asked", %{root: root} do
      Application.delete_env(:phoenix_kit, :minify_libraries)
      Application.put_env(:phoenix_kit, :js_minifier, {__MODULE__, :fake_minifier})
      :ok = Compiler.vendor_all(root)

      unless ViewerLibraries.minify?() do
        refute File.read!(Path.join(root, "priv/static/assets/vendor/phoenix_kit.js")) =~
                 "/*min*/"
      end
    end
  end

  defp facts_of(root) do
    modules = File.read!(Path.join(root, "priv/static/assets/vendor/phoenix_kit_modules.js"))
    [_, json] = Regex.run(~r/window\.PHOENIX_KIT_LIBS=(\{.*?\});/, modules)
    Jason.decode!(json)
  end

  describe "minifying the Hex libraries" do
    setup do
      previous = Application.get_env(:phoenix_kit, :minify_libraries)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:phoenix_kit, :minify_libraries),
          else: Application.put_env(:phoenix_kit, :minify_libraries, previous)
      end)
    end

    test "production minifies; the setting overrides it either way" do
      Application.delete_env(:phoenix_kit, :minify_libraries)
      assert ViewerLibraries.minify?() == (Mix.env() == :prod)

      Application.put_env(:phoenix_kit, :minify_libraries, true)
      assert ViewerLibraries.minify?()

      Application.put_env(:phoenix_kit, :minify_libraries, false)
      refute ViewerLibraries.minify?()
    end

    test "a minified copy is named by its source, so an unchanged library is not minified again" do
      assert ViewerLibraries.min_file_name("etcher", "0.22.0", "src") ==
               String.replace_suffix(
                 ViewerLibraries.file_name("etcher", "0.22.0", "src"),
                 ".js",
                 ".min.js"
               )
    end

    test "with minifying on, the Hex libraries land minified and the core-committed ones as they are",
         %{root: root} do
      Application.put_env(:phoenix_kit, :minify_libraries, true)
      facts = ViewerLibraries.vendor!(root)

      # Without an installed esbuild (the test env has none) the readable
      # copy is served instead — never a failed build.
      for name <- ~w(etcher fresco) do
        file = facts[name].file
        assert File.regular?(lib_path(root, file))

        if match?({:ok, _}, ViewerLibraries.minify("var a = 1;")),
          do: assert(file =~ ~r/\.min\.js\z/),
          else: refute(file =~ ~r/\.min\.js\z/)
      end

      refute facts["sortable"].file =~ ~r/\.min\.js\z/, "already minified upstream: copied as is"
    end
  end
end
