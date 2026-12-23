defmodule PhoenixKit.Modules.Sitemap.StreamingSourceTest do
  # Files go to an in-memory build (`Build.memory/0`); kept serial with the
  # other sitemap tests because some change the source config.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Modules.Sitemap.Build
  alias PhoenixKit.Modules.Sitemap.Generator
  alias PhoenixKit.Modules.Sitemap.HtmlGenerator
  alias PhoenixKit.Modules.Sitemap.Sources.Source
  alias PhoenixKit.Modules.Sitemap.UrlEntry

  # A stream of `n` synthetic entries that records every pull in an ETS
  # table, refuses to be enumerated twice, and checks — at the moment it
  # yields entry 100_002 — whether file 1 is already written. If the
  # generator materialised the stream first, no file would exist yet.
  defmodule BigSource do
    @moduledoc false
    @behaviour Source

    @impl true
    def source_name, do: :stream_test_big
    @impl true
    def enabled?, do: true
    @impl true
    def stream_repo, do: nil

    @impl true
    def stream(_opts) do
      [{:size, n}] = :ets.lookup(:stream_test_probe, :size)

      Stream.resource(
        fn ->
          if :ets.update_counter(:stream_test_probe, :starts, 1) > 1,
            do: raise("stream enumerated twice")

          1
        end,
        fn
          i when i > n ->
            {:halt, i}

          i ->
            :ets.update_counter(:stream_test_probe, :pulls, 1)

            if i == 100_002 do
              [{:build, build}] = :ets.lookup(:stream_test_probe, :build)

              :ets.insert(
                :stream_test_probe,
                {:file1_before_chunk3,
                 Build.written?(build, "sitemaps/sitemap-stream_test_big-1.xml")}
              )
            end

            {[UrlEntry.new(%{loc: "https://example.test/p/#{i}", source: :stream_test_big})],
             i + 1}
        end,
        fn _ -> :ok end
      )
    end
  end

  defmodule FailingSource do
    @moduledoc false
    @behaviour Source

    @impl true
    def source_name, do: :stream_test_failing
    @impl true
    def enabled?, do: true
    @impl true
    def stream_repo, do: nil

    @impl true
    def stream(_opts) do
      Stream.map(1..120_000, fn
        60_001 -> raise "database went away"
        i -> UrlEntry.new(%{loc: "https://example.test/f/#{i}"})
      end)
    end
  end

  defmodule CollectSource do
    @moduledoc false
    @behaviour Source

    @impl true
    def source_name, do: :stream_test_collect
    @impl true
    def enabled?, do: true
    @impl true
    def collect(_opts), do: [UrlEntry.new(%{loc: "https://example.test/collected"})]
  end

  # Groups whose slugs collide with each other's numbered shape: `news`'s
  # second chunk would be `news-2`, which here is a group of its own.
  defmodule GroupSource do
    @moduledoc false
    @behaviour Source

    @impl true
    def source_name, do: :stream_test_groups
    @impl true
    def stream_repo, do: nil
    @impl true
    def enabled?, do: true
    @impl true
    def collect(_opts), do: []

    @impl true
    def sub_sitemaps(opts) do
      if opts[:split_groups] do
        for name <- ["news-2", "news"] do
          {name,
           Stream.map(1..50_001, &UrlEntry.new(%{loc: "https://example.test/#{name}/#{&1}"}))}
        end
      else
        [
          {"news-2", [UrlEntry.new(%{loc: "https://example.test/news-2/a"})]},
          {"news", [UrlEntry.new(%{loc: "https://example.test/news/b"})]}
        ]
      end
    end
  end

  # A host source whose name has the shape of CollectSource's second chunk.
  defmodule CollectSourceTwo do
    @moduledoc false
    @behaviour Source

    @impl true
    def source_name, do: :"stream_test_collect-2"
    @impl true
    def enabled?, do: true
    @impl true
    def collect(_opts), do: [UrlEntry.new(%{loc: "https://example.test/collected-2"})]
  end

  defmodule BrokenStreamCall do
    @moduledoc false
    @behaviour Source

    @impl true
    def source_name, do: :stream_test_broken
    @impl true
    def enabled?, do: true
    @impl true
    def stream_repo, do: nil
    @impl true
    def stream(_opts), do: raise("boom")
  end

  defmodule NotEnumerable do
    @moduledoc false
    @behaviour Source

    @impl true
    def source_name, do: :stream_test_not_enum
    @impl true
    def enabled?, do: true
    @impl true
    def stream(_opts), do: :oops
  end

  defmodule DisabledStream do
    @moduledoc false
    @behaviour Source

    @impl true
    def source_name, do: :stream_test_disabled
    @impl true
    def enabled?, do: false
    @impl true
    def stream(_opts), do: [UrlEntry.new(%{loc: "https://example.test/d"})]
  end

  defmodule DuplicateSource do
    @moduledoc false
    @behaviour Source

    @impl true
    def source_name, do: :stream_test_dupes
    @impl true
    def enabled?, do: true
    @impl true
    def stream_repo, do: nil

    @impl true
    def stream(_opts) do
      Stream.map([1, 2, 2, 3], &UrlEntry.new(%{loc: "https://example.test/d/#{&1}"}))
    end
  end

  setup do
    if :ets.whereis(:stream_test_probe) == :undefined do
      :ets.new(:stream_test_probe, [:named_table, :public, :set])
    end

    :ets.delete_all_objects(:stream_test_probe)
    :ets.insert(:stream_test_probe, [{:size, 0}, {:starts, 0}, {:pulls, 0}])

    build = Build.memory()
    :ets.insert(:stream_test_probe, {:build, build})
    on_exit(fn -> Build.stop(build) end)

    %{build: build}
  end

  # Generates `source` into the test's build (a fresh one per call when the
  # test asks for it, so earlier runs do not count).
  defp gen(source, opts) do
    [{:build, build}] = :ets.lookup(:stream_test_probe, :build)

    Generator.generate_module(
      source,
      Keyword.merge(opts, build: build, on_failure: Build.failure_callback(build))
    )
  end

  defp fresh_build do
    build = Build.memory()
    :ets.insert(:stream_test_probe, {:build, build})
    build
  end

  defp written(build) do
    for %{name: "sitemaps/" <> rest} <- Build.files(build), do: String.trim_trailing(rest, ".xml")
  end

  defp file_xml(build, filename) do
    {:ok, xml} = Build.content(build, "sitemaps/#{filename}.xml")
    xml
  end

  defp loc_count(xml), do: length(String.split(xml, "<loc>")) - 1

  describe "index mode, streaming source" do
    test "120_001 entries become three files, written chunk by chunk", %{build: build} do
      :ets.insert(:stream_test_probe, {:size, 120_001})

      infos = gen(BigSource, xsl_enabled: false)

      assert Enum.map(infos, &{&1.filename, &1.url_count}) == [
               {"sitemap-stream_test_big-1", 50_000},
               {"sitemap-stream_test_big-2", 50_000},
               {"sitemap-stream_test_big-3", 20_001}
             ]

      assert Enum.sum(Enum.map(infos, & &1.url_count)) == 120_001

      assert loc_count(file_xml(build, "sitemap-stream_test_big-1")) == 50_000
      assert loc_count(file_xml(build, "sitemap-stream_test_big-3")) == 20_001
      assert file_xml(build, "sitemap-stream_test_big-3") =~ "https://example.test/p/120001"
      refute "sitemap-stream_test_big" in written(build)

      # Consumed once, every entry pulled exactly once, and file 1 was
      # written before the third chunk was read: never materialised.
      assert :ets.lookup(:stream_test_probe, :starts) == [{:starts, 1}]
      assert :ets.lookup(:stream_test_probe, :pulls) == [{:pulls, 120_001}]

      assert :ets.lookup(:stream_test_probe, :file1_before_chunk3) == [
               {:file1_before_chunk3, true}
             ]
    end

    test "a stream that fits one file keeps the plain file name", %{build: build} do
      :ets.insert(:stream_test_probe, {:size, 50_000})

      assert [%{filename: "sitemap-stream_test_big", url_count: 50_000}] =
               gen(BigSource, xsl_enabled: false)

      assert written(build) == ["sitemap-stream_test_big"]
    end

    test "an empty stream writes nothing", %{build: build} do
      assert gen(BigSource, xsl_enabled: false) == []
      assert written(build) == []
    end

    # A generation holds only what its run wrote: a source that shrank leaves
    # nothing of its earlier, larger run behind.
    test "each run writes only its own files, bare or numbered" do
      :ets.insert(:stream_test_probe, [{:size, 50_000}, {:starts, 0}])
      build = fresh_build()
      gen(BigSource, xsl_enabled: false)
      assert written(build) == ["sitemap-stream_test_big"]

      :ets.insert(:stream_test_probe, [{:size, 50_001}, {:starts, 0}])
      build = fresh_build()
      gen(BigSource, xsl_enabled: false)
      assert written(build) == ["sitemap-stream_test_big-1", "sitemap-stream_test_big-2"]
    end

    test "chunks also end at the byte limit, not only at 50,000 URLs" do
      entries = for i <- 1..10, do: UrlEntry.new(%{loc: "https://example.test/#{i}"})
      size = byte_size(UrlEntry.to_xml(hd(entries))) + 1

      chunks = entries |> Generator.chunk_rendered(50_000, size * 4) |> Enum.to_list()
      assert Enum.map(chunks, &length/1) == [4, 4, 2]

      chunks = entries |> Generator.chunk_rendered(3, 1_000_000) |> Enum.to_list()
      assert Enum.map(chunks, &length/1) == [3, 3, 3, 1]
    end

    # `sitemap-stream_test_collect-2` is both CollectSource's second chunk and
    # CollectSourceTwo's own file: a chunk never takes it.
    test "a chunk never takes another known source's file name" do
      sitemap = Application.get_env(:phoenix_kit, :sitemap)

      Application.put_env(:phoenix_kit, :sitemap,
        sources: [CollectSource, CollectSourceTwo],
        extra_sources: []
      )

      try do
        reserved = MapSet.new(["sitemap-stream_test_collect", "sitemap-stream_test_collect-2"])

        assert Generator.chunk_filename("sitemap-stream_test_collect", 2, reserved) ==
                 "sitemap-stream_test_collect-2x1"

        build = fresh_build()
        assert [_] = gen(CollectSourceTwo, xsl_enabled: false)
        assert [_] = gen(CollectSource, xsl_enabled: false)

        assert Enum.sort(written(build)) ==
                 ["sitemap-stream_test_collect", "sitemap-stream_test_collect-2"]
      after
        if sitemap,
          do: Application.put_env(:phoenix_kit, :sitemap, sitemap),
          else: Application.delete_env(:phoenix_kit, :sitemap)
      end
    end

    test "a chunk does not take a sibling group's file name" do
      reserved =
        MapSet.new([
          "sitemap-publishing-blog",
          "sitemap-publishing-blog-2",
          "sitemap-products"
        ])

      assert Generator.chunk_filename("sitemap-publishing-blog", 1, reserved) ==
               "sitemap-publishing-blog-1"

      assert Generator.chunk_filename("sitemap-publishing-blog", 2, reserved) ==
               "sitemap-publishing-blog-2x1"

      # The next free suffix, when the first alternative is taken too.
      also = MapSet.put(reserved, "sitemap-publishing-blog-2x1")

      assert Generator.chunk_filename("sitemap-publishing-blog", 2, also) ==
               "sitemap-publishing-blog-2x2"
    end

    test "sibling groups keep their own file names", %{build: build} do
      infos = gen(GroupSource, xsl_enabled: false)

      assert infos |> Enum.map(& &1.filename) |> Enum.sort() ==
               ["sitemap-stream_test_groups-news", "sitemap-stream_test_groups-news-2"]

      assert Enum.sort(written(build)) == Enum.sort(Enum.map(infos, & &1.filename))
    end

    test "two split sibling groups get distinct chunk names" do
      build = fresh_build()
      infos = gen(GroupSource, split_groups: true, xsl_enabled: false)
      names = Enum.map(infos, & &1.filename)
      assert length(Enum.uniq(names)) == 4
      assert Enum.sort(written(build)) == Enum.sort(names)

      for group <- ["news", "news-2"] do
        refute "sitemap-stream_test_groups-#{group}" in written(build)
      end

      assert file_xml(build, "sitemap-stream_test_groups-news-2-1") =~ "/news-2/1<"
      assert file_xml(build, "sitemap-stream_test_groups-news-2x1") =~ "/news/50001<"
    end

    test "duplicate locs within a chunk are dropped, stream order is kept", %{build: build} do
      assert [%{url_count: 3}] = gen(DuplicateSource, xsl_enabled: false)

      xml = file_xml(build, "sitemap-stream_test_dupes")
      [one, two, three] = for n <- 1..3, do: :binary.match(xml, "/d/#{n}<") |> elem(0)
      assert one < two and two < three
    end

    test "a stream that raises mid-way is logged and reported to the build", %{build: build} do
      log =
        capture_log(fn ->
          assert gen(FailingSource, xsl_enabled: false) == []
        end)

      assert log =~ "FailingSource"
      assert log =~ "database went away"
      assert [{FailingSource, %Source.StreamError{}}] = Build.failures(build)

      # The other sources still generate; the build as a whole is not published.
      assert [%{filename: "sitemap-stream_test_collect", url_count: 1}] =
               gen(CollectSource, xsl_enabled: false)
    end

    test "a source whose stream/1 raises is reported too", %{build: build} do
      capture_log(fn -> assert gen(BrokenStreamCall, xsl_enabled: false) == [] end)
      assert [{BrokenStreamCall, %RuntimeError{message: "boom"}}] = Build.failures(build)
    end
  end

  describe "Source helpers" do
    test "a stream-only source is valid and streaming; collect paths skip it" do
      assert Source.valid_source?(BigSource)
      assert Source.streaming?(BigSource)
      refute Source.streaming?(CollectSource)

      assert Source.safe_collect(BigSource) == []
      assert :ets.lookup(:stream_test_probe, :starts) == [{:starts, 0}]
    end

    test "safe_stream returns the stream lazily for an enabled streaming source" do
      :ets.insert(:stream_test_probe, {:size, 3})

      assert {:ok, stream} = Source.safe_stream(BigSource)
      assert :ets.lookup(:stream_test_probe, :starts) == [{:starts, 0}]
      assert length(Enum.to_list(stream)) == 3
    end

    test "safe_stream skips disabled, collect-only, raising and non-enumerable sources" do
      assert Source.safe_stream(DisabledStream) == :skip
      assert {:ok, _} = Source.safe_stream(DisabledStream, force: true)
      assert Source.safe_stream(CollectSource) == :skip

      log =
        capture_log(fn ->
          assert Source.safe_stream(BrokenStreamCall) == :skip
          assert Source.safe_stream(NotEnumerable) == :skip
        end)

      assert log =~ "BrokenStreamCall"
      assert log =~ "NotEnumerable"
    end

    test "a failure while reading surfaces as StreamError, also through suspension" do
      {:ok, stream} = Source.safe_stream(FailingSource)

      capture_log(fn ->
        assert_raise Source.StreamError, ~r/database went away/, fn -> Stream.run(stream) end

        # zip suspends the inner enumerable between elements
        assert_raise Source.StreamError, fn ->
          stream |> Stream.zip(Stream.cycle([:x])) |> Stream.run()
        end
      end)
    end
  end

  describe "HTML sitemap" do
    test "streamed files are linked with a count, not listed URL by URL" do
      {:ok, html} =
        HtmlGenerator.generate(
          [
            style: "flat",
            streamed_files: [
              %{
                filename: "sitemap-products-1",
                url_count: 50_000,
                loc: "https://example.test/sitemaps/sitemap-products-1.xml"
              }
            ]
          ],
          [UrlEntry.new(%{loc: "https://example.test/about", title: "About"})],
          :html_flat,
          cache: false
        )

      assert html =~ ~s(href="https://example.test/sitemaps/sitemap-products-1.xml")
      assert html =~ "(50000 pages)"
      assert html =~ "About"
    end

    test "without streamed files the page has no extra section" do
      for style <- ["flat", "grouped", "hierarchical"] do
        {:ok, html} = HtmlGenerator.generate([style: style], [], :html_flat, cache: false)
        refute html =~ "sitemap-streamed-files"
      end
    end
  end
end
