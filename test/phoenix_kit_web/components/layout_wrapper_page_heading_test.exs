defmodule PhoenixKitWeb.Components.LayoutWrapperPageHeadingTest do
  @moduledoc """
  `page_heading`: the header bar's visible title when it differs from the tab's.

  An edit page titles its tab "Edit <name>" (`page_title`) and shows just the
  record's name in the header (`page_heading`); `page_heading_path` makes that
  name a link to the record's own page. Without either the header is what it
  was (the layout snapshot pins that byte for byte).

  DB-free: the scope is a literal struct and every setting the layout reads is
  passed in as an assign.
  """
  use ExUnit.Case, async: false

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Permissions
  alias PhoenixKitWeb.Components.LayoutWrapper

  defp owner_scope do
    %Scope{
      user: %User{uuid: "0193a5e4-0000-7000-8000-0000000000d1", email: "head@example.com"},
      authenticated?: true,
      cached_roles: ["Owner"],
      cached_permissions: MapSet.new(Permissions.all_module_keys())
    }
  end

  defp header(opts) do
    assigns = %{
      scope: owner_scope(),
      title: Keyword.get(opts, :title, "Edit Copper"),
      heading: Keyword.get(opts, :heading),
      heading_path: Keyword.get(opts, :heading_path)
    }

    ~H"""
    <LayoutWrapper.app_layout
      flash={%{}}
      socket={nil}
      current_path="/admin/projects/1/edit"
      page_title={@title}
      page_heading={@heading}
      page_heading_path={@heading_path}
      page_crumbs={[%{label: "Projects", path: "/admin/projects"}]}
      project_title="Acme"
      show_admin_panel_label={true}
      show_page_descriptions={false}
      dev_environment={false}
      current_locale="en"
      phoenix_kit_current_scope={@scope}
    >
      <span id="pk-test-body">body</span>
    </LayoutWrapper.app_layout>
    """
    |> rendered_to_string()
  end

  defp doc(html), do: Floki.parse_document!(html)

  defp title_el(doc), do: doc |> Floki.find("#pk-header-title") |> hd()

  defp sr_title(doc), do: Floki.find(doc, "#pk-header-crumbs .sr-only")

  test "without page_heading the header shows page_title, as before" do
    doc = header(title: "Copper") |> doc()

    assert Floki.text(title_el(doc)) == "Copper"
    assert Floki.attribute(title_el(doc), "aria-hidden") == []
    assert sr_title(doc) == []
  end

  test "page_heading replaces the visible title; page_title stays for screen readers" do
    doc = header(heading: "Copper") |> doc()

    title = title_el(doc)
    assert Floki.text(title) == "Copper"
    assert Floki.attribute(title, "aria-hidden") == ["true"]
    assert [sr] = sr_title(doc)
    assert Floki.text(sr) == "Edit Copper"
  end

  test "the phone two-line title styling carries over to the heading" do
    doc = header(heading: "Copper") |> doc()
    [class] = Floki.attribute(title_el(doc), "class")

    assert class =~ "max-sm:line-clamp-2"
    assert class =~ "truncate"
  end

  test "an empty page_heading counts as unset" do
    doc = header(heading: "") |> doc()

    assert Floki.text(title_el(doc)) == "Edit Copper"
    assert Floki.attribute(title_el(doc), "aria-hidden") == []
    assert sr_title(doc) == []
  end

  test "a page_heading equal to page_title adds no screen-reader copy" do
    doc = header(title: "Copper", heading: "Copper") |> doc()

    assert Floki.attribute(title_el(doc), "aria-hidden") == []
    assert sr_title(doc) == []
  end

  test "page_heading alone, with no page_title, still renders the trail" do
    doc = header(title: nil, heading: "Copper") |> doc()

    assert Floki.text(title_el(doc)) == "Copper"
    assert sr_title(doc) == []
  end

  test "the tab title keeps page_title" do
    html = header(heading: "Copper")

    assert [title] = html |> doc() |> Floki.find("title")
    assert Floki.text(title) =~ "Edit Copper"
  end

  describe "page_heading_path" do
    test "makes the heading a navigate link to the record's page" do
      doc = header(heading: "Copper", heading_path: "/admin/projects/1") |> doc()

      title = title_el(doc)
      assert {"a", _, _} = title
      assert Floki.attribute(title, "href") == ["/admin/projects/1"]
      assert Floki.attribute(title, "data-phx-link") == ["redirect"]
      assert Floki.text(title) == "Copper"
    end

    test "the link is named by page_title, and stays reachable from the keyboard" do
      doc = header(heading: "Copper", heading_path: "/admin/projects/1") |> doc()

      title = title_el(doc)
      # One focusable link named "Edit Copper" (the visible "Copper" is part
      # of its name), rather than an aria-hidden link plus an sr-only copy.
      assert Floki.attribute(title, "aria-label") == ["Edit Copper"]
      assert Floki.attribute(title, "aria-hidden") == []
      assert Floki.attribute(title, "tabindex") == []
      assert sr_title(doc) == []
    end

    test "keeps the title's look" do
      doc = header(heading: "Copper", heading_path: "/admin/projects/1") |> doc()
      [class] = Floki.attribute(title_el(doc), "class")

      for c <- ~w(font-semibold text-base-content truncate max-sm:line-clamp-2) do
        assert class =~ c
      end
    end

    test "an empty path leaves plain text" do
      doc = header(heading: "Copper", heading_path: "") |> doc()

      assert {"span", _, _} = title_el(doc)
    end

    test "is ignored without a page_heading" do
      doc = header(title: "Copper", heading_path: "/admin/projects/1") |> doc()

      assert {"span", _, _} = title_el(doc)
    end
  end

  test "the REAL admin layout (the plugin path) carries page_heading and its path" do
    html =
      PhoenixKitWeb.Layouts.admin(%{
        socket: nil,
        flash: %{},
        inner_content: {:safe, ~s(<div id="pk-test-body">body</div>)},
        phoenix_kit_current_scope: owner_scope(),
        current_path: "/admin/projects/1/edit",
        page_title: "Edit Copper",
        page_heading: "Copper",
        page_heading_path: "/admin/projects/1",
        project_title: "Acme",
        __changed__: nil
      })
      |> rendered_to_string()

    doc = doc(html)
    assert Floki.text(title_el(doc)) == "Copper"
    assert Floki.attribute(title_el(doc), "href") == ["/admin/projects/1"]
    assert Floki.attribute(title_el(doc), "aria-label") == ["Edit Copper"]
  end

  test "the REAL admin layout carries page_heading without a path" do
    html =
      PhoenixKitWeb.Layouts.admin(%{
        socket: nil,
        flash: %{},
        inner_content: {:safe, ~s(<div id="pk-test-body">body</div>)},
        phoenix_kit_current_scope: owner_scope(),
        current_path: "/admin/projects/1/edit",
        page_title: "Edit Copper",
        page_heading: "Copper",
        project_title: "Acme",
        __changed__: nil
      })
      |> rendered_to_string()

    doc = doc(html)
    assert Floki.text(title_el(doc)) == "Copper"
    assert [sr] = sr_title(doc)
    assert Floki.text(sr) == "Edit Copper"
  end
end
