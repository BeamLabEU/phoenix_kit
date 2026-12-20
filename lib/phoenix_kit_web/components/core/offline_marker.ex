defmodule PhoenixKitWeb.Components.Core.OfflineMarker do
  @moduledoc """
  The marker that lets a page use the browser outbox
  (`window.PhoenixKitOffline.store(namespace)` in `phoenix_kit.js`).

  The outbox keeps entries per signed-in person; the person is read from
  this marker, a hidden element carrying their uuid and the outbox caps
  (`PhoenixKit.Offline.limits/0`). Without a marker on the page the outbox is
  not available, so a page that never renders one keeps nothing in the
  browser.

  Renders nothing unless offline mode is on for the person of `scope`
  (`PhoenixKit.Offline.available_for?/1`: the site switch on Settings →
  General, and the person in the roles it is limited to), and nothing for a
  signed-out visitor unless `anonymous` is set and offline mode is for
  everyone. Core's layouts do not render
  it: a module that uses the outbox renders it on its own page.

      <PhoenixKitWeb.Components.Core.OfflineMarker.offline_marker
        scope={@phoenix_kit_current_scope} />

  `anonymous` lets a signed-out visitor's page use the outbox too, under the
  shared partition `anon` (a public form). A signed-in person always gets
  their own partition.

  While the offline service worker is served (`PhoenixKit.Offline.worker_on?/0`)
  the marker also names it (`data-pk-offline-sw`):
  `PhoenixKitOffline.worker.keepPage()` registers it and asks it to keep the
  page and its scripts and styles for this person, so the page opens with no
  connection.

  One marker per page is enough; when there are several, the first one in
  the document wins. Guide: `dev_docs/guides/2026-12-11-offline-foundation.md`.
  """
  use Phoenix.Component

  alias PhoenixKit.Offline
  alias PhoenixKit.Users.Auth.Scope

  attr :scope, :any, default: nil, doc: "the page's `phoenix_kit_current_scope`"
  attr :anonymous, :boolean, default: false, doc: "also for a signed-out visitor"
  attr :id, :string, default: nil

  def offline_marker(assigns) do
    assigns =
      assigns
      |> assign(:on, Offline.available_for?(assigns.scope))
      |> assign(:user, owner(assigns.scope, assigns.anonymous))
      |> assign(:limits, Offline.limits())
      |> assign(:worker, Offline.worker_on?() && Offline.worker_url())

    ~H"""
    <div
      :if={@on && @user}
      id={@id}
      hidden
      data-pk-offline
      data-pk-offline-user={@user}
      data-pk-offline-max-entries={@limits.max_entries}
      data-pk-offline-max-bytes={@limits.max_entry_bytes}
      data-pk-offline-max-age-days={@limits.max_age_days}
      data-pk-offline-sw={@worker}
      data-pk-offline-build={Offline.build_id()}
    >
    </div>
    """
  end

  @doc """
  Whose partition a page with this scope writes to: the signed-in person's
  uuid, `"anon"` for a signed-out visitor when `anonymous?`, else `nil` (no
  marker).

  A module that sends outbox entries back to the server checks that the
  entry's `user` is still the person signed in (`owner_matches?/2`): an open
  tab keeps the marker it was rendered with after the account changed in
  another tab.
  """
  @spec owner(term(), boolean()) :: String.t() | nil
  def owner(scope, anonymous? \\ false) do
    cond do
      Scope.authenticated?(scope) and is_binary(Scope.user_uuid(scope)) -> Scope.user_uuid(scope)
      anonymous? -> "anon"
      true -> nil
    end
  end

  @doc """
  Whether an outbox entry written under partition `user` may be applied for
  the person of `scope`: the same signed-in person, or `"anon"` for a
  signed-out visitor. Anything else (another account, an anonymous entry
  sent by a signed-in person, garbage) is `false`.
  """
  @spec owner_matches?(term(), term()) :: boolean()
  def owner_matches?(scope, user) when is_binary(user) do
    case owner(scope, false) do
      nil -> user == "anon" and not Scope.authenticated?(scope)
      uuid -> uuid == user
    end
  end

  def owner_matches?(_scope, _user), do: false
end
