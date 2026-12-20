defmodule PhoenixKitWeb.Components.MediaCanvasViewerOfflineTest do
  @moduledoc """
  Offline annotating (`PhoenixKit.Offline`; before the Settings → General
  switch is saved, `config :phoenix_kit, offline_annotations: true`): the switch, the worker core serves for Etcher, and
  what the media viewer hands Etcher so a file annotated online opens and
  saves with no connection.

  `async: false`: the switch is application env, global to the VM.
  """
  use ExUnit.Case, async: false

  import PhoenixKitWeb.MediaCanvasViewerFixtures
  import Plug.Test, only: [conn: 3]
  import Plug.Conn, only: [get_resp_header: 2]

  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.MediaCanvasViewer

  setup do
    saved =
      for key <- [:offline_annotations, :offline],
          do: {key, Application.fetch_env(:phoenix_kit, key)}

    on_exit(fn ->
      Enum.each(saved, fn
        {key, {:ok, value}} -> Application.put_env(:phoenix_kit, key, value)
        {key, :error} -> Application.delete_env(:phoenix_kit, key)
      end)
    end)

    Application.delete_env(:phoenix_kit, :offline)
    :ok
  end

  describe "the switch" do
    test "off unless the host turns it on, and only a literal true does" do
      Application.delete_env(:phoenix_kit, :offline_annotations)
      refute PhoenixKit.Offline.enabled?()

      Application.put_env(:phoenix_kit, :offline_annotations, "true")
      refute PhoenixKit.Offline.enabled?()

      Application.put_env(:phoenix_kit, :offline_annotations, true)
      assert PhoenixKit.Offline.enabled?()
    end

    test "the worker has one URL, with no locale in it" do
      assert PhoenixKit.Offline.worker_url() =~ ~r{/assets/etcher-offline-sw\.js$}
      refute PhoenixKit.Offline.worker_url() =~ ~r"/[a-z]{2}/assets/"
    end
  end

  describe "the worker" do
    defp get_worker do
      conn(:get, "/assets/etcher-offline-sw.js", %{})
      |> PhoenixKitWeb.AssetsController.serve(%{"file" => "etcher-offline-sw.js"})
    end

    test "is core's part and Etcher's, served so the browser keeps it current and may widen its scope" do
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      conn = get_worker()

      assert conn.status == 200
      assert conn.resp_body == PhoenixKit.Offline.worker_script()
      assert conn.resp_body =~ Etcher.offline_worker()
      assert conn.resp_body =~ "PhoenixKit's offline service worker"
      assert [type] = get_resp_header(conn, "content-type")
      assert type =~ "text/javascript"
      assert get_resp_header(conn, "cache-control") == ["no-cache"]
      assert get_resp_header(conn, "service-worker-allowed") == ["/"]
    end

    test "core's part comes first (its fetch listener decides first), with the kit's prefix" do
      script = PhoenixKit.Offline.worker_script()
      {core, _} = :binary.match(script, "PhoenixKit's offline service worker")
      {etcher, _} = :binary.match(script, "Etcher's offline service worker")
      assert core < etcher
      assert script =~ ~s(self.__PK_PREFIX__ = "#{Routes.url_prefix()}";)
    end

    test "is not there while both offline switches are off" do
      Application.delete_env(:phoenix_kit, :offline_annotations)
      assert get_worker().status == 404
    end

    test "is there for the offline foundation alone (its pages and downloads need it)" do
      Application.delete_env(:phoenix_kit, :offline_annotations)
      Application.put_env(:phoenix_kit, :offline, enabled: true)
      assert get_worker().status == 200
    end
  end

  describe "who the worker keeps copies for" do
    defp page(user, type) do
      conn(:get, "/phoenix_kit/admin/media", %{})
      |> Plug.Conn.assign(:phoenix_kit_current_user, user)
      |> PhoenixKit.Offline.stamp_identity()
      |> Plug.Conn.put_resp_content_type(type)
      |> Plug.Conn.send_resp(200, "x")
    end

    test "a kit page says whose it is, or anon" do
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      assert get_resp_header(page(%{uuid: "u-1"}, "text/html"), "x-pk-user") == ["u-1"]
      assert get_resp_header(page(nil, "text/html"), "x-pk-user") == ["anon"]
    end

    test "not on other responses, nor with both switches off" do
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      assert get_resp_header(page(%{uuid: "u-1"}, "application/json"), "x-pk-user") == []
      Application.delete_env(:phoenix_kit, :offline_annotations)
      assert get_resp_header(page(%{uuid: "u-1"}, "text/html"), "x-pk-user") == []
    end
  end

  describe "the viewer" do
    test "off: nothing offline in the markup" do
      Application.delete_env(:phoenix_kit, :offline_annotations)
      html = render_html(%{burn_canvas: nil, burn_version: nil})
      refute html =~ "data-offline"
    end

    test "on: an annotator's layer keeps this file offline, its comments protected" do
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      me = "0190abcd-0000-7000-8000-0000000000aa"
      html = render_html(%{burn_canvas: nil, burn_version: nil, current_user: %{uuid: me}})

      assert [_, key] = Regex.run(~r/data-offline-key="([^"]+)"/, html)
      # The file's and the person's: another account on this browser never sends it.
      assert key == "file:" <> file_uuid() <> "@" <> me
      assert html =~ ~s(data-offline-sw="#{PhoenixKit.Offline.worker_url()}")
      # A shape with a comment thread is never deleted by an offline device.
      assert html =~ ~s(data-offline-protect="comment_count")
      # The area Etcher copies while annotating, and where the copy goes when
      # the page opens with no connection.
      assert html =~ ~s(data-offline-root="media")
      assert html =~ ~s(data-offline-slot="media")
    end

    test "on: a read-only viewer keeps nothing — there is nothing to save" do
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      html = render_html(%{burn_canvas: nil, burn_version: nil, can_annotate: false})
      refute html =~ "data-offline"
    end

    test "offline_key/2: per file and person, annotators it is on for only" do
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      on = %{can_annotate: true, offline_allowed: true, current_user: %{uuid: "u1"}}
      assert MediaCanvasViewer.offline_key(on, %{file_uuid: "f1"}) == "file:f1@u1"

      assert MediaCanvasViewer.offline_key(%{on | current_user: %{uuid: "u2"}}, %{file_uuid: "f1"}) ==
               "file:f1@u2"

      # Nobody signed in: no key (nothing could be sent back as anyone).
      assert MediaCanvasViewer.offline_key(%{on | current_user: nil}, %{file_uuid: "f1"}) == nil

      assert MediaCanvasViewer.offline_key(%{on | can_annotate: false}, %{file_uuid: "f1"}) ==
               nil

      # Not in the roles offline mode is limited to (or never worked out).
      assert MediaCanvasViewer.offline_key(%{on | offline_allowed: false}, %{file_uuid: "f1"}) ==
               nil

      assert MediaCanvasViewer.offline_key(%{can_annotate: true}, %{file_uuid: "f1"}) == nil
      assert MediaCanvasViewer.offline_key(on, nil) == nil

      Application.delete_env(:phoenix_kit, :offline_annotations)
      assert MediaCanvasViewer.offline_key(on, %{file_uuid: "f1"}) == nil
    end
  end
end
