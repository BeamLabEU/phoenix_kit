defmodule PhoenixKitWeb.Test.PageHeadingProbeLive do
  @moduledoc """
  An edit-style page for the `page_heading` patch reset (core's admin
  `on_mount`): `mount/3` sets a heading, `handle_params/3` sets one only when
  the URL asks (`?heading=…`), as a LiveView with one live action that has a
  heading and one that has none would.

  Routed only in Mix.env() == :test (see PhoenixKitWeb.Router), under `/admin`
  so the layout draws its chrome; backs
  test/integration/phoenix_kit_web/live/page_heading_reset_test.exs.
  """
  use Phoenix.LiveView

  on_mount {PhoenixKitWeb.Users.Auth, :phoenix_kit_admin_layout}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Edit Copper",
       page_heading: "Copper",
       page_heading_path: "/phoenix_kit/admin/projects/1"
     )}
  end

  @impl true
  def handle_params(%{"heading" => heading}, _uri, socket),
    do: {:noreply, assign(socket, page_title: "Edit #{heading}", page_heading: heading)}

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <div id="page-heading-probe">heading={inspect(@page_heading)}</div>
    """
  end
end
