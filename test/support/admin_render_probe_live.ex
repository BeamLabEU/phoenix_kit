defmodule PhoenixKitWeb.Test.AdminRenderProbeLive do
  @moduledoc """
  Stand-in for a plugin LiveView that re-renders often (an editor taking
  keystrokes): rendered through `{PhoenixKitWeb.Layouts, :admin}`, the layout
  plugin views get, with a `bump` event that changes one assign the admin
  chrome never reads.

  Routed only in Mix.env() == :test (see PhoenixKitWeb.Router), under `/admin`
  so the layout draws the admin chrome; backs
  test/integration/phoenix_kit_web/live/admin_chrome_query_budget_test.exs.
  """
  use Phoenix.LiveView, layout: {PhoenixKitWeb.Layouts, :admin}

  on_mount {PhoenixKitWeb.Users.Auth, :phoenix_kit_mount_current_scope}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, count: 0, page_title: "Render probe")}
  end

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event("bump", _params, socket), do: {:noreply, update(socket, :count, &(&1 + 1))}

  @impl true
  def render(assigns) do
    ~H"""
    <div id="admin-render-probe">count {@count}</div>
    """
  end
end
