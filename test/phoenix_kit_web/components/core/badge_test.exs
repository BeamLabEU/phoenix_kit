defmodule PhoenixKitWeb.Components.Core.BadgeTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias PhoenixKitWeb.Components.Core.Badge

  describe "status_badge/1" do
    test "derives the label from the status: underscores to spaces, capitalized" do
      html = render_component(&Badge.status_badge/1, status: "in_progress")
      assert html =~ "In progress"
      assert html =~ "badge-info"
    end

    test "label overrides the derived text but keeps the status colour" do
      html = render_component(&Badge.status_badge/1, status: "active", label: "Aktiivne")
      assert html =~ "Aktiivne"
      refute html =~ ">Active<"
      assert html =~ "badge-success"
    end

    test "label of nil falls back to the derived text" do
      html = render_component(&Badge.status_badge/1, status: "deleted", label: nil)
      assert html =~ "Deleted"
      assert html =~ "badge-error"
    end

    test "ending (still working, with an end set) is a warning" do
      html = render_component(&Badge.status_badge/1, status: "ending", label: "Ending")
      assert html =~ "badge-warning"
    end

    test "color replaces the colour mapped from the status" do
      html =
        render_component(&Badge.status_badge/1,
          status: "in_progress",
          label: "In production",
          color: "badge-accent"
        )

      assert html =~ "badge-accent"
      refute html =~ "badge-info"
      assert html =~ "In production"
    end

    test "color of nil keeps the mapping, also for a status it does not know" do
      assert render_component(&Badge.status_badge/1, status: "active", color: nil) =~
               "badge-success"

      assert render_component(&Badge.status_badge/1, status: "measuring") =~ "badge-ghost"
    end

    test "an empty color keeps the mapping too; several classes pass through" do
      assert render_component(&Badge.status_badge/1, status: "active", color: "") =~
               ~s(class="badge badge-success badge-sm h-auto ")

      assert render_component(&Badge.status_badge/1,
               status: "active",
               color: "badge-soft badge-primary"
             ) =~ ~s(class="badge badge-soft badge-primary badge-sm h-auto ")
    end

    test "a bare colour name is read as its badge class, as stat_card's color takes it" do
      assert render_component(&Badge.status_badge/1, status: "active", color: "info") =~
               ~s(class="badge badge-info badge-sm h-auto ")

      assert render_component(&Badge.status_badge/1, status: "active", color: "neutral") =~
               ~s(class="badge badge-neutral badge-sm h-auto ")
    end

    test "every size: the default class list is the one before `wrap`, and wrap false swaps h-auto for nowrap" do
      for size <- [:xs, :sm, :md, :lg] do
        assert render_component(&Badge.status_badge/1, status: "in_progress", size: size) =~
                 ~s(class="badge badge-info badge-#{size} h-auto ")

        assert render_component(&Badge.status_badge/1,
                 status: "in_progress",
                 size: size,
                 wrap: false,
                 class: "ml-2"
               ) =~ ~s(class="badge badge-info badge-#{size} whitespace-nowrap ml-2")
      end
    end

    test "wraps and grows by default; wrap false keeps one line at the badge's height" do
      html = render_component(&Badge.status_badge/1, status: "in_progress")
      assert html =~ "h-auto"
      refute html =~ "whitespace-nowrap"

      html = render_component(&Badge.status_badge/1, status: "in_progress", wrap: false)
      assert html =~ "badge-sm"
      assert html =~ "whitespace-nowrap"
      refute html =~ "h-auto"
    end
  end

  describe "status_badge/1 icon and loading" do
    import Phoenix.Component, only: [sigil_H: 2]

    test "loading puts a spinner before the label" do
      html = render_component(&Badge.status_badge/1, status: "running", loading: true)
      assert html =~ "loading-spinner"
      assert html =~ "gap-1"
      assert html =~ "Running"
    end

    test "the icon slot renders before the label" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <Badge.status_badge status="failed">
          <:icon><i class="my-icon"></i></:icon>
        </Badge.status_badge>
        """)

      assert html =~ ~r/my-icon.*Failed/s
    end

    test "without either the badge is unchanged" do
      html = render_component(&Badge.status_badge/1, status: "active")
      refute html =~ "loading-spinner"
      refute html =~ "gap-1"
    end
  end
end
