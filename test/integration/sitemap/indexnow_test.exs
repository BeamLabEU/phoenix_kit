defmodule PhoenixKit.Integration.Sitemap.IndexNowTest.PagesSource do
  @moduledoc false
  # Lists the pages `:persistent_term` names, without lastmod (stable bytes) unless
  # the test gives one.
  @behaviour PhoenixKit.Modules.Sitemap.Sources.Source

  alias PhoenixKit.Modules.Sitemap.UrlEntry

  @impl true
  def source_name, do: :indexnow_pages

  @impl true
  def enabled?, do: true

  @impl true
  def collect(opts) do
    for page <- :persistent_term.get({__MODULE__, :pages}, ["/a"]) do
      # A page is a path, or `{path, lastmod}`.
      {path, lastmod} = if is_tuple(page), do: page, else: {page, nil}

      UrlEntry.new(%{
        loc: Keyword.fetch!(opts, :base_url) <> path,
        lastmod: lastmod,
        source: :indexnow_pages
      })
    end
  end
end

defmodule PhoenixKit.Integration.Sitemap.IndexNowTest.CatchAllRouter do
  @moduledoc false
  use Phoenix.Router

  get "/:page", PhoenixKit.Modules.Sitemap.Web.Controller, :xml
end

defmodule PhoenixKit.Integration.Sitemap.IndexNowTest do
  @moduledoc """
  IndexNow submissions of the sitemap (plan `dev_docs/plans/2026-12-23-sitemap-indexnow.md`).
  """
  use PhoenixKitWeb.ConnCase, async: false
  use Oban.Testing, repo: PhoenixKit.Test.Repo

  alias PhoenixKit.Integration.Sitemap.IndexNowTest.PagesSource
  alias PhoenixKit.Modules.Sitemap.Generator
  alias PhoenixKit.Modules.Sitemap.IndexNow
  alias PhoenixKit.Modules.Sitemap.IndexNowWorker
  alias PhoenixKit.Modules.Sitemap.LocalStore
  alias PhoenixKit.Modules.Sitemap.Store
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  @base_url "https://indexnow.example.com"
  @stub __MODULE__.Engine

  setup do
    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", true)
    {:ok, _} = Settings.update_setting("site_url", @base_url)
    {:ok, _} = Settings.update_boolean_setting("crawlers_no_index", false)
    {:ok, _} = Settings.update_boolean_setting("sitemap_router_discovery_enabled", false)

    previous = Application.get_env(:phoenix_kit, :sitemap)
    previous_router = Application.fetch_env(:phoenix_kit, :router)
    Application.put_env(:phoenix_kit, :router, PhoenixKitWeb.Router)
    Application.put_env(:phoenix_kit, :sitemap, sources: [PagesSource])
    Application.put_env(:phoenix_kit, :sitemap_indexnow_req_options, plug: {Req.Test, @stub})
    LocalStore.reset()

    test_pid = self()

    Req.Test.stub(@stub, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:indexnow_request, conn.request_path, JSON.decode!(body)})
      status = :persistent_term.get({__MODULE__, :status}, 202)
      Plug.Conn.send_resp(conn, status, "")
    end)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:phoenix_kit, :sitemap, previous),
        else: Application.delete_env(:phoenix_kit, :sitemap)

      Application.delete_env(:phoenix_kit, :sitemap_indexnow_req_options)

      case previous_router do
        {:ok, router} -> Application.put_env(:phoenix_kit, :router, router)
        :error -> Application.delete_env(:phoenix_kit, :router)
      end

      :persistent_term.erase({PagesSource, :pages})
      :persistent_term.erase({__MODULE__, :status})
      LocalStore.reset()
    end)

    :ok
  end

  defp pages(list), do: :persistent_term.put({PagesSource, :pages}, list)

  defp build! do
    assert {:ok, %{generation: generation}} = Generator.generate_all(base_url: @base_url)
    generation
  end

  defp enable! do
    assert {:ok, key} = IndexNow.enable()
    key
  end

  defp run_job(generation, mode \\ "changed"),
    do: perform_job(IndexNowWorker, %{"generation" => generation, "mode" => mode})

  describe "the key file" do
    test "is served only while IndexNow is on, only for the current key", %{conn: conn} do
      assert get(conn, "/indexnow-0123456789abcdef.txt").status == 404

      key = enable!()
      assert key =~ ~r/\A[0-9a-f]{32}\z/

      response = get(build_conn(), "/indexnow-#{key}.txt")
      assert response.status == 200
      assert response.resp_body == key
      assert ["text/plain" <> _] = get_resp_header(response, "content-type")

      assert get(build_conn(), "/indexnow-#{key}").status == 404
      assert get(build_conn(), "/indexnow-other.txt").status == 404

      {:ok, _} = IndexNow.disable()
      assert get(build_conn(), "/indexnow-#{key}.txt").status == 404

      # Switched on again: the same key.
      assert enable!() == key
      assert get(build_conn(), "/indexnow-#{key}.txt").status == 200

      {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", false)
      LocalStore.reset()
      assert get(build_conn(), "/indexnow-#{key}.txt").status == 404
    end

    test "a new key replaces the old file", %{conn: conn} do
      old = enable!()
      assert {:ok, new} = IndexNow.rotate_key()
      assert new != old
      assert get(conn, "/indexnow-#{old}.txt").status == 404
      assert get(build_conn(), "/indexnow-#{new}.txt").resp_body == new
    end

    test "the root route reaches the kit's controller; another path does not" do
      assert IndexNow.key_file_routed?("abc123", "indexnow.example.com")

      # A host that left `:sitemap` out of `root:`, with a catch-all of its own.
      Application.put_env(:phoenix_kit, :router, __MODULE__.CatchAllRouter)
      refute IndexNow.key_file_routed?("abc123", "indexnow.example.com")
    end
  end

  describe "queueing" do
    test "switched off: a publish queues nothing" do
      build!()
      assert all_enqueued(worker: IndexNowWorker) == []
    end

    test "switched on: a publish queues a submission of the changes" do
      enable!()
      generation = build!()

      assert [%Oban.Job{args: %{"generation" => ^generation, "mode" => "changed"}}] =
               all_enqueued(worker: IndexNowWorker, args: %{"mode" => "changed"})
    end

    test "switching on queues one submission of the published sitemap" do
      generation = build!()
      enable!()

      assert [%Oban.Job{args: %{"generation" => ^generation, "mode" => "all"}}] =
               all_enqueued(worker: IndexNowWorker)
    end
  end

  describe "the submission" do
    test "sends host, key, keyLocation and the URLs; records the result" do
      key = enable!()
      pages(["/a", "/b"])
      generation = build!()

      assert :ok = run_job(generation)

      assert_received {:indexnow_request, "/indexnow", body}

      assert body == %{
               "host" => "indexnow.example.com",
               "key" => key,
               "keyLocation" => "https://indexnow.example.com/indexnow-#{key}.txt",
               "urlList" => [@base_url <> "/a", @base_url <> "/b"]
             }

      assert %{"status" => "sent", "url_count" => 2, "message" => "HTTP 202"} =
               IndexNow.last_submission()
    end

    test "a page whose lastmod moved is sent again, and only that page" do
      enable!()
      pages([{"/a", ~D[2026-01-01]}, {"/b", ~D[2026-01-01]}])
      assert :ok = run_job(build!())
      assert_received {:indexnow_request, _, _}

      pages([{"/a", ~D[2026-02-02]}, {"/b", ~D[2026-01-01]}])
      assert :ok = run_job(build!())
      assert_received {:indexnow_request, _, %{"urlList" => urls}}
      assert urls == [@base_url <> "/a"]
    end

    test "more URLs than one request takes are sent in requests of max_urls/0" do
      key = enable!()
      pages(for n <- 1..(IndexNow.max_urls() + 1), do: "/p#{n}")
      generation = build!()

      assert [first, second] = IndexNow.submissions(generation, :all, key)
      assert length(first.urls) == IndexNow.max_urls()
      assert length(second.urls) == 1
      refute first.truncated

      for submission <- [first, second] do
        assert submission.host == "indexnow.example.com"
        assert submission.key_location == "https://indexnow.example.com/indexnow-#{key}.txt"
      end
    end

    test "an unchanged rebuild sends nothing; a change sends the new and the removed URLs" do
      enable!()
      pages(["/a", "/b"])
      first = build!()
      assert :ok = run_job(first)
      assert_received {:indexnow_request, _, _}

      second = build!()
      assert Store.previous_published_generation(second) == first
      assert :ok = run_job(second)
      refute_received {:indexnow_request, _, _}

      pages(["/a", "/c"])
      third = build!()
      assert :ok = run_job(third)
      assert_received {:indexnow_request, _, %{"urlList" => urls}}
      assert urls == [@base_url <> "/c", @base_url <> "/b"]
    end

    test "mode all sends every URL even when nothing changed" do
      enable!()
      pages(["/a"])
      build!()
      generation = build!()

      assert :ok = run_job(generation, "all")
      assert_received {:indexnow_request, _, %{"urlList" => [_]}}
    end

    test "URLs refused for the host are recorded and not retried" do
      enable!()
      :persistent_term.put({__MODULE__, :status}, 422)
      generation = build!()

      assert {:cancel, :indexnow_refused} = run_job(generation)
      assert %{"status" => "failed", "message" => "HTTP 422"} = IndexNow.last_submission()
    end

    test "too many requests, and a key not yet valid, are retried" do
      enable!()
      generation = build!()

      for status <- [429, 403, 503] do
        :persistent_term.put({__MODULE__, :status}, status)
        assert {:error, :indexnow_retry} = run_job(generation)
      end

      assert %{"status" => "failed", "message" => "HTTP 503"} = IndexNow.last_submission()
    end

    test "a job queued under a replaced key is cancelled; the new key's job is queued" do
      generation = build!()
      old = enable!()
      {:ok, new} = IndexNow.rotate_key()

      # The same generation and mode under each key: two jobs, not one taken as
      # a duplicate of the other.
      assert [%Oban.Job{}] =
               all_enqueued(worker: IndexNowWorker, args: %{"mode" => "all", "key" => old})

      assert {:cancel, :key_replaced} =
               perform_job(IndexNowWorker, %{
                 "generation" => generation,
                 "mode" => "all",
                 "key" => old
               })

      assert [%Oban.Job{args: %{"key" => ^new}}] =
               all_enqueued(worker: IndexNowWorker, args: %{"mode" => "all", "key" => new})
    end

    test "retries are spread past the five minutes a stale key file may be served" do
      waits = for attempt <- 1..4, do: IndexNowWorker.backoff(%Oban.Job{attempt: attempt})
      assert waits == [60, 120, 240, 480]
      assert Enum.sum(waits) > 5 * 60
    end

    test "nothing is sent while switched off or while the site is noindex" do
      enable!()
      generation = build!()

      {:ok, _} = Settings.update_boolean_setting("crawlers_no_index", true)
      assert {:cancel, :disabled} = run_job(generation)

      {:ok, _} = Settings.update_boolean_setting("crawlers_no_index", false)
      {:ok, _} = IndexNow.disable()
      assert {:cancel, :disabled} = run_job(generation)

      refute_received {:indexnow_request, _, _}
    end
  end

  describe "the website password gate" do
    setup do
      {:ok, _} = PhoenixKit.WebsiteAccess.Gate.set_password("Secret42")
      {:ok, _} = PhoenixKit.WebsiteAccess.Gate.set_enabled(true)
      {:ok, _} = Settings.update_setting(PhoenixKit.WebsiteAccess.AllowedAddresses.key(), "")
      :ok
    end

    test "nothing is sent to IndexNow while the gate is on" do
      enable!()
      generation = build!()

      refute IndexNow.submitting?()
      assert IndexNow.current_key() == nil
      assert {:cancel, :disabled} = run_job(generation)
      refute_received {:indexnow_request, _, _}
    end

    test "the sitemap is not found for a client the gate stops", %{conn: conn} do
      build!()

      assert get(conn, Routes.path("/sitemap.xml")).status == 404

      {:ok, _} = PhoenixKit.WebsiteAccess.Gate.set_enabled(false)
      refute get(build_conn(), Routes.path("/sitemap.xml")).status == 404
    end
  end

  describe "the admin card" do
    test "switches IndexNow on, shows the key file and the last submission", %{conn: conn} do
      {user, _token} = create_admin_user()
      conn = log_in_user(conn, user)
      {:ok, view, html} = live(conn, Routes.path("/admin/settings/sitemap"))
      refute html =~ "/indexnow-"

      html = view |> element("#sitemap-indexnow-toggle") |> render_click()
      assert IndexNow.switched_on?()
      key = IndexNow.key()
      assert html =~ @base_url <> "/indexnow-#{key}.txt"
      assert html =~ "None yet"

      IndexNow.record(%{"status" => "sent", "url_count" => 3, "message" => "HTTP 202"})
      assert render(view) =~ "3 URLs"

      view |> element("#sitemap-indexnow-rotate") |> render_click()
      assert IndexNow.key() != key

      view |> element("#sitemap-indexnow-toggle") |> render_click()
      refute IndexNow.switched_on?()
    end
  end

  describe "url_entries/1" do
    test "reads loc and lastmod, unescaping the XML" do
      xml = """
      <urlset><url>
        <loc>https://x.example/a?b=1&amp;c=2</loc>
        <lastmod>2026-12-01</lastmod>
      </url><url><loc>https://x.example/d</loc></url></urlset>
      """

      assert IndexNow.url_entries(xml) == [
               {"https://x.example/a?b=1&c=2", "2026-12-01"},
               {"https://x.example/d", nil}
             ]

      assert IndexNow.url_entries("<sitemapindex><sitemap><loc>x</loc></sitemap></sitemapindex>") ==
               []
    end
  end
end
