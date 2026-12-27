defmodule <%= @web_module_prefix %>.PhoenixKit.Admin.<%= @category %>.<%= @page_name %> do
  @moduledoc """
  Admin LiveView for <%= @page_title %> in <%= @category %> category.
  """

  use <%= @web_module_prefix %>, :live_view

  alias PhoenixKit.Settings

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:project_title, Settings.get_setting("project_title", "PhoenixKit"))
      |> assign(:page_title, gettext("<%= @page_title %>"))

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen bg-base-200">
      <div class="max-w-7xl px-4 sm:px-6 lg:px-8 py-8">
        <div class="bg-base-100 shadow-sm rounded-lg p-6">
          <div class="prose prose-sm dark:prose-invert max-w-none">
            <h1 class="text-2xl font-bold mb-6">{@page_title}</h1>
            <p>
              This is a hello world template for your {@page_title} administration page.
              You can customize this page by modifying the LiveView module.
            </p>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
