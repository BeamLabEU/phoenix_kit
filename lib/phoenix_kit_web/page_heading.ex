defmodule PhoenixKitWeb.PageHeading do
  @moduledoc """
  The titles of an admin edit page: the tab says "Edit Copper" (`page_title`),
  the header bar says "Copper" (`page_heading`), and the name may link to the
  record's own page (`page_heading_path`).

      socket
      |> PageHeading.assign_edit(bucket.name, path: Routes.path("/admin/…/\#{bucket.uuid}"))

  Call it wherever the record is loaded for display — in `handle_params/3`, so
  live navigation between records updates both titles — and again after a save
  or rename that can change the name. Core's admin `on_mount` clears
  `page_heading` and `page_heading_path` on every `handle_params` after the
  first, so a page that sets them in `mount/3` only keeps them until its first
  `push_patch`.

  The rules (and the trail around the title) are in
  `dev_docs/guides/2026-09-25-admin-header-trail.md`; the header side is
  `PhoenixKitWeb.Components.LayoutWrapper.app_layout/1`'s `page_heading` attr.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  import Phoenix.Component, only: [assign: 2]

  @doc """
  Assigns `page_title` ("Edit <name>"), `page_heading` (the name) and
  `page_heading_path` (`opts[:path]`, `nil` when not given) on a socket.

  A blank or `nil` name becomes "Untitled" in both, so neither ever reads
  "Edit " with nothing after it.
  """
  @spec assign_edit(Phoenix.LiveView.Socket.t(), String.t() | nil, keyword()) ::
          Phoenix.LiveView.Socket.t()
  def assign_edit(socket, name, opts \\ []) do
    name = display_name(name)

    assign(socket,
      page_title: gettext("Edit %{name}", name: name),
      page_heading: name,
      page_heading_path: opts[:path]
    )
  end

  @doc """
  The name as shown: trimmed, and "Untitled" when nothing is left.
  """
  @spec display_name(String.t() | nil) :: String.t()
  def display_name(name) when is_binary(name) do
    case String.trim(name) do
      "" -> gettext("Untitled")
      trimmed -> trimmed
    end
  end

  def display_name(_name), do: gettext("Untitled")
end
