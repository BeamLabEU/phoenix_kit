defmodule PhoenixKitWeb.Components.MediaCanvasViewerTest do
  @moduledoc """
  Render-shape tests for `MediaCanvasViewer`. The full per-event +
  per-helper coverage requires a real DB (annotation persistence,
  comment-thread refresh, etc.) so it lives in the integration suite.

  This file covers the contracts the LiveView runtime enforces at
  render time — specifically the single-static-root-tag constraint
  that stateful components must satisfy, which `rendered_to_string/1`
  does NOT surface. Regression for the runtime crash that happens
  when a `<% %>` expression or other content appears before the root
  tag.
  """
  use ExUnit.Case, async: true

  alias PhoenixKitWeb.Components.MediaCanvasViewer

  @file_uuid "01900000-0000-7000-8000-000000000001"

  defp render_assigns do
    %{
      id: "canvas-test",
      file: %{
        file_uuid: @file_uuid,
        filename: "test.jpg",
        file_type: "image",
        mime_type: "image/jpeg",
        size: 1024,
        inserted_at: ~U[2026-05-19 12:00:00Z],
        width: 800,
        height: 600,
        urls: %{}
      },
      # current_user=nil short-circuits the comments-thread branch
      # (no PhoenixKitComments.enabled?() DB call), and viewer_canvas=nil
      # gates out the Fresco.canvas mount.
      current_user: nil,
      parent_id: "media-browser-test",
      has_prev: false,
      has_next: false,
      viewer_canvas: nil,
      composing_annotation_uuid: nil,
      viewer_annotations: [],
      myself: %Phoenix.LiveComponent.CID{cid: 1}
    }
  end

  describe "single-root constraint (stateful component)" do
    # Phoenix LiveView raises ArgumentError at render time when
    # rendered.root != true for a stateful component (one with an id).
    # rendered_to_string/1 doesn't surface this — only inspecting the
    # Rendered struct directly does. Regression for: templates with
    # `<% %>` expressions or other content before the root <div>.
    test "rendered struct satisfies LiveView single-root requirement" do
      rendered = MediaCanvasViewer.render(render_assigns())

      assert rendered.root == true,
             "MediaCanvasViewer template violates single-root constraint (rendered.root=#{inspect(rendered.root)}). " <>
               "Ensure no <% %> expressions, comments, or other content appear before the root <div>."
    end
  end

  describe "pdf preview" do
    # Chrome blocks its PDF viewer in a sandboxed iframe, so a PDF preview
    # with `sandbox` renders as an error page instead of the document.
    # `rendered_to_string/1` renders the whole template, which reads more
    # assigns than the single-root check above needs.
    defp pdf_assigns do
      render_assigns()
      |> Map.merge(%{
        board: nil,
        viewer_only: false,
        can_annotate: false,
        burn_mode: false,
        burn_canvas: nil,
        burn_version: nil,
        etchings_hidden: false,
        auto_annotate: false,
        replying_annotation_uuid: nil,
        reply_parent_uuid: nil,
        etcher_colors: [],
        etcher_line_params: %{},
        viewer_rotation: 0,
        persist_rotation: false,
        rotation_status: nil,
        sidebar_collapsed: true,
        details_path: nil,
        edit_target: nil,
        write_scope: nil,
        file_writable: false,
        featured: nil,
        media_meta: %{title: "", alt: "", description: ""},
        media_meta_own: %{title: "", alt: "", description: ""},
        media_meta_placeholders: %{title: "", alt: "", description: ""},
        media_meta_lang: nil,
        media_meta_lang_name: nil,
        media_details_open: false,
        media_meta_status: nil,
        invert_two_finger_pan: false,
        nav_overflow: MediaCanvasViewer.nav_overflow()
      })
      |> Map.update!(:file, fn file ->
        Map.merge(file, %{
          filename: "doc.pdf",
          file_type: "document",
          mime_type: "application/pdf",
          width: nil,
          height: nil,
          urls: %{"original" => "/file/x/original/y"}
        })
      end)
    end

    test "pdf iframe is not sandboxed" do
      html =
        pdf_assigns() |> MediaCanvasViewer.render() |> Phoenix.LiveViewTest.rendered_to_string()

      assert [iframe] = Regex.run(~r/<iframe[^>]*id="pk-pdf-#{@file_uuid}"[^>]*>/, html),
             "no PDF iframe rendered"

      assert iframe =~ ~s(src="/file/x/original/y")
      refute iframe =~ "sandbox"
    end

    # iOS and iPadOS WebKit draws a framed PDF as a picture of its first page.
    test "a browser that cannot scroll a framed pdf gets its pages drawn in the pane" do
      html =
        pdf_assigns() |> MediaCanvasViewer.render() |> Phoenix.LiveViewTest.rendered_to_string()

      assert [iframe] = Regex.run(~r/<iframe[^>]*id="pk-pdf-#{@file_uuid}"[^>]*>/, html)
      assert iframe =~ ~s(loading="lazy")
      assert iframe =~ "supports-[-webkit-touch-callout:none]:hidden"

      assert [pages] = Regex.run(~r/<div[^>]*id="pk-pdf-pages-#{@file_uuid}"[^>]*>/, html),
             "no pages container rendered"

      assert pages =~ ~s(phx-hook="PdfPages")
      # The pages are the hook's: a patch must not take them out.
      assert pages =~ ~s(phx-update="ignore")
      assert pages =~ ~s(data-pdf-url="/file/x/original/y")
      # Hidden wherever the frame works.
      assert pages =~ ~s(class="hidden supports-[-webkit-touch-callout:none]:block)

      for part <- ~w(data-pdf-scroll data-pdf-list data-pdf-loading data-pdf-counter) do
        assert html =~ part, "the hook's #{part} is missing"
      end
    end

    defp pdf_fallback(html) do
      assert [fallback] = Regex.run(~r/<div[^>]*data-pdf-fallback.*?<\/a>/s, html),
             "no fallback rendered"

      fallback
    end

    test "pages that cannot be drawn leave the preview and a link that opens the file" do
      assigns =
        Map.update!(pdf_assigns(), :file, fn file ->
          put_in(file.urls["medium"], "/file/x/medium/z")
        end)

      fallback =
        assigns
        |> MediaCanvasViewer.render()
        |> Phoenix.LiveViewTest.rendered_to_string()
        |> pdf_fallback()

      # Out of sight until the hook gives up.
      assert fallback =~ ~s(class="hidden absolute)
      assert fallback =~ ~s(<img src="/file/x/medium/z")
      assert fallback =~ ~r/<a href="\/file\/x\/original\/y" target="_blank" rel="noopener"/
      assert fallback =~ "Open PDF"
    end

    test "the fallback of a pdf with no preview shows an icon, not a broken picture" do
      fallback =
        pdf_assigns()
        |> MediaCanvasViewer.render()
        |> Phoenix.LiveViewTest.rendered_to_string()
        |> pdf_fallback()

      refute fallback =~ "<img"
      assert fallback =~ "hero-document-text"
    end
  end

  describe "build_comment_decorations/2" do
    @annotation %{uuid: "a1", metadata: %{"title" => "Sky"}}

    test "a viewer that may draw gets an editable label" do
      assert %{
               "annotation_uuid" => %{"a1" => %{label: "Sky", on_save: :annotation_title_updated}}
             } =
               MediaCanvasViewer.build_comment_decorations([@annotation])

      assert MediaCanvasViewer.build_comment_decorations([@annotation], true) ==
               MediaCanvasViewer.build_comment_decorations([@annotation])
    end

    test "a read-only viewer gets the label without an editor (on_save: nil)" do
      assert %{"annotation_uuid" => %{"a1" => %{label: "Sky", on_save: nil}}} =
               MediaCanvasViewer.build_comment_decorations([@annotation], false)
    end
  end
end
