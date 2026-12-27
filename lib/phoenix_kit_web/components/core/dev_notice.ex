defmodule PhoenixKitWeb.Components.Core.DevNotice do
  @moduledoc """
  Development mode notice component for the local mailbox.

  Only renders when the mailer is configured to run locally
  (`PhoenixKit.Config.mailer_local?() == true`).
  """

  use Phoenix.Component

  import PhoenixKitWeb.Components.Core.Icon

  alias PhoenixKit.Config

  @doc """
  Renders a development mode notice pointing to the local mailbox.

  Only renders in local development mode when `Config.mailer_local?()` is true.

  ## Attributes

  - `message` - The email type shown after "mailbox for" (default: "confirmation emails")
  - `class` - Additional CSS classes for the alert div (default: "mt-4")

  ## Examples

      <.dev_mailbox_notice />
      <.dev_mailbox_notice message="reset emails" />
      <.dev_mailbox_notice message="magic link emails" class="mt-4 w-full sm:w-fit" />

  """
  attr :message, :string, default: "confirmation emails"
  attr :class, :string, default: "mt-4"

  def dev_mailbox_notice(assigns) do
    assigns =
      assigns
      |> assign(:mailbox_enabled, mailbox_enabled?())
      |> assign(:show, Config.mailer_local?() and dev_server?())

    ~H"""
    <div :if={@show} class={["alert alert-info text-sm", @class]}>
      <.icon name="hero-information-circle" class="stroke-current shrink-0 h-6 w-6" />
      <span :if={@mailbox_enabled}>
        Development mode: check the local mailbox for {@message}
      </span>
      <span :if={!@mailbox_enabled}>
        Development mode: outgoing email is written to the server log
      </span>
    </div>
    """
  end

  # This renders on the public auth pages: a dead database must read as
  # "mailbox closed", never break the page. Deliberately NO link to
  # /dev/mailbox in either branch — the page is unauthenticated, and an
  # anchor on the exact pages that trigger token mail is a map for
  # strangers, not just a convenience for the developer (issue #687).
  defp mailbox_enabled? do
    PhoenixKit.Settings.get_boolean_setting("dev_mailbox_enabled", false)
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  # Only on a development server (the host endpoint runs a code reloader). A production
  # site left on the local adapter is told by `mix phoenix_kit.doctor`; its visitors are not
  # told "Development mode".
  defp dev_server? do
    case Config.get_parent_endpoint() do
      {:ok, endpoint} ->
        function_exported?(endpoint, :config, 1) and endpoint.config(:code_reloader) == true

      _ ->
        false
    end
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end
end
