defmodule PhoenixKitWeb.Components.FolderExplorerSidebarToggleTest do
  @moduledoc """
  The sidebar collapse must be optimistic: both panes render in the DOM
  (one carrying `hidden`) and the chevrons swap them with client-side
  JS commands before pushing `toggle_sidebar`. It used to be an
  if/else — one pane in the DOM, visibility decided by the assign — so
  the chevron waited a full round trip plus the re-render it dragged
  in, which read as the collapse being slow.
  """

  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias PhoenixKitWeb.Components.FolderExplorer

  defp render_explorer(assigns) do
    render_component(
      &FolderExplorer.folder_explorer/1,
      Map.merge(
        %{id: "fx", myself: nil, folder_tree: [], expanded_folders: MapSet.new()},
        assigns
      )
    )
  end

  test "expanded: both panes are in the DOM, the strip hidden" do
    html = render_explorer(%{sidebar_collapsed: false})

    assert html =~ ~s(id="fx-collapsed-0")
    assert html =~ ~s(id="fx-expanded-0")

    # The strip carries hidden; the expanded wrapper does not.
    assert [strip] = Regex.run(~r/<div\s+id="fx-collapsed-0"[^>]*>/, html)
    assert strip =~ "hidden"
    assert [pane] = Regex.run(~r/<div\s+id="fx-expanded-0"[^>]*>/, html)
    refute pane =~ "hidden"
  end

  test "collapsed: the same two panes, roles reversed" do
    html = render_explorer(%{sidebar_collapsed: true})

    assert [strip] = Regex.run(~r/<div\s+id="fx-collapsed-0"[^>]*>/, html)
    refute strip =~ "hidden"
    assert [pane] = Regex.run(~r/<div\s+id="fx-expanded-0"[^>]*>/, html)
    assert pane =~ "hidden"

    # The folder tree is still THERE while collapsed — that is what makes
    # reopening instant.
    assert html =~ "Folders"
  end

  test "both chevrons swap the panes client-side, then push toggle_sidebar" do
    for collapsed <- [false, true] do
      html = render_explorer(%{sidebar_collapsed: collapsed})

      # Two chevrons (collapse + show), each carrying the full JS chain:
      # toggle both panes' hidden, then the server push. An if/else here —
      # or a bare phx-click="toggle_sidebar" — would put the round trip
      # back in front of the visual.
      toggles =
        Regex.scan(~r/phx-click="(\[[^"]*toggle_sidebar[^"]*\])"/, html)
        |> Enum.map(fn [_, payload] -> payload end)

      assert length(toggles) == 2,
             "expected both chevrons to carry the optimistic toggle (collapsed: #{collapsed})"

      for payload <- toggles do
        decoded =
          payload
          |> String.replace("&quot;", "\"")
          |> String.replace("&#39;", "'")
          |> Jason.decode!()

        ops = Enum.map(decoded, &List.first/1)

        assert ops == ["toggle_class", "toggle_class", "toggle_class", "push"],
               "chevron must flip both panes (and a button placed elsewhere) before the push, got: #{inspect(ops)}"

        targets =
          for ["toggle_class", %{"names" => ["hidden"], "to" => to}] <- decoded, do: to

        assert Enum.sort(targets) == [
                 "#fx-collapsed-0",
                 "#fx-expanded-0",
                 "[data-folders-reopen='fx-0']"
               ]

        assert [_, _, _, ["push", %{"event" => "toggle_sidebar"}]] = decoded
      end
    end
  end

  # LiveView keeps the chevron's class change sticky — re-applied after every
  # patch, over whatever the server renders. A server that opens the sidebar on
  # its own bumps the revision: new ids, new elements, no sticky change left.
  test "a revision bump gives the panes, and the chevrons' targets, new ids" do
    html = render_explorer(%{sidebar_collapsed: false, sidebar_rev: 3})

    assert html =~ ~s(id="fx-collapsed-3")
    assert html =~ ~s(id="fx-expanded-3")
    refute html =~ ~s(fx-collapsed-0)
    assert html =~ "#fx-collapsed-3"
    assert html =~ "#fx-expanded-3"
  end

  test "with a component target, the push carries it" do
    html =
      render_explorer(%{sidebar_collapsed: false, myself: %Phoenix.LiveComponent.CID{cid: 7}})

    assert [_, payload] = Regex.run(~r/phx-click="(\[[^"]*toggle_sidebar[^"]*\])"/, html)
    decoded = payload |> String.replace("&quot;", "\"") |> Jason.decode!()
    assert [_, _, _, ["push", %{"event" => "toggle_sidebar", "target" => 7}]] = decoded
  end

  # The collapsed pane used to be a 40px strip holding one button. A consumer
  # with a row to put that button in passes `collapsed_strip={false}` and
  # renders `reopen_button/1` there: the closed pane then takes no room.
  test "without its strip the collapsed pane is empty and has no width" do
    html = render_explorer(%{sidebar_collapsed: true, collapsed_strip: false})

    assert [strip] = Regex.run(~r/<div\s+id="fx-collapsed-0"[^>]*>/, html)
    refute strip =~ "w-10"
    refute html =~ "Show folders"
    # …and with it (the default), as before.
    assert render_explorer(%{sidebar_collapsed: true}) =~ "Show folders"
  end

  test "the button placed elsewhere is swapped with the panes and carries the same toggle" do
    render_button = fn collapsed ->
      render_component(&FolderExplorer.reopen_button/1, %{
        id: "fx",
        sidebar_rev: 2,
        sidebar_collapsed: collapsed,
        myself: nil,
        place: "title"
      })
    end

    shown = render_button.(true)
    assert shown =~ ~s(id="fx-reopen-title-2")
    assert shown =~ ~s(data-folders-reopen="fx-2")
    assert shown =~ "toggle_sidebar"
    assert [button] = Regex.run(~r/<button[^>]*>/, shown)
    refute button =~ ~r/class="[^"]*\bhidden\b/

    assert [button] = Regex.run(~r/<button[^>]*>/, render_button.(false))
    assert button =~ ~r/class="[^"]*\bhidden\b/, "in the DOM while the pane is open, hidden"
    assert shown =~ ~s(class="hidden lg:contents")
  end

  test "resizable: an edge to drag, the kept width, and a wrapper the drag can write to" do
    plain = render_explorer(%{sidebar_collapsed: false})
    refute plain =~ "data-pk-pane-grip"
    assert plain =~ "width: var(--pk-pane-w, 240px)"

    html = render_explorer(%{sidebar_collapsed: false, resizable: true, width: 312})
    assert html =~ "width: var(--pk-pane-w, 312px); max-width: var(--pk-pane-w, 312px);"
    assert [grip] = Regex.run(~r/<div[^>]*data-pk-pane-grip[^>]*>/, html)
    assert grip =~ "set_sidebar_width"
    assert [wrapper] = Regex.run(~r/<div\s+id="fx"[^>]*>/, html)
    assert wrapper =~ "data-pk-pane"
    assert wrapper =~ "ignore_attrs"
  end
end
