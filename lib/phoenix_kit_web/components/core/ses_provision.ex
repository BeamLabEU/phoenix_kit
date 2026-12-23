defmodule PhoenixKitWeb.Components.Core.SESProvision do
  @moduledoc """
  The "Temporary admin key" way of the Amazon SES setup instructions: the plain
  warning, the permissions a narrower key needs, the form that hands the key to
  `PhoenixKit.AWS.IamProvisioner`, and what the last run came to.

  The form (`aws-ses-provision-form`) lies outside the connection form and has no
  `phx-change`: the admin secret reaches the server once, on submit, in a param
  whose name contains `password`, which Phoenix's own parameter filter covers. The
  fields are never rendered back. They sit in `phx-update="ignore"` boxes so the
  page's other re-renders do not blank what is being typed, and a run bumps the
  `attempt` in the box's id so the next render brings them back empty. While a run
  goes the fieldset is disabled; the state is `PhoenixKitWeb.Live.Integrations.SESProvisionState`.
  """
  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  alias PhoenixKit.AWS.Region
  alias PhoenixKit.AWS.SetupScript
  alias PhoenixKitWeb.Components.Core.IntegrationsUI

  @iam_users "https://console.aws.amazon.com/iam/home#/users"
  @root_credentials "https://console.aws.amazon.com/iam/home#/security_credentials"

  # What the admin key needs, for someone who makes a narrower one than
  # IAMFullAccess. `iam:DeleteAccessKey` is used on the admin key itself
  # and, when the page closed before the key was saved, on the key a run made.
  @permissions ~w(iam:GetUser iam:ListUserTags iam:CreateUser iam:TagUser
    iam:PutUserPolicy iam:ListAccessKeys iam:CreateAccessKey iam:DeleteAccessKey)

  @doc "The IAM actions the admin key needs, one per line, to be copied."
  @spec permissions_text() :: String.t()
  def permissions_text, do: Enum.join(@permissions, "\n")

  @doc """
  The page of the IAM user `name` in the AWS console, at its access keys; the list
  of users when `name` is not an allowed IAM user name (it never goes into a link
  unchecked).
  """
  @spec keys_url(term()) :: String.t()
  def keys_url(name) do
    if SetupScript.valid_user_name?(name),
      do: "#{@iam_users}/details/#{URI.encode(name)}?section=security_credentials",
      else: @iam_users
  end

  # The IAM user name the form shows. A name typed for the script is taken over.
  # Without one, a saved connection shows the proposal made from its name; a new
  # one shows an empty input with the proposal as its placeholder, because the
  # name is made from the connection name that is submitted (`SESProvisionState`),
  # and that field sits in this form and may still change. The box of the
  # connection name is a new element when the name it offers changes (a name
  # typed in the connection form), and only then.
  defp assign_user_name(assigns) do
    provision = assigns.provision
    proposed = Map.get(provision, :user_name_default) || assigns.user_name_default
    typed = assigns.user_name

    typed? =
      is_binary(typed) and String.trim(typed) != "" and typed != assigns.user_name_default

    shown =
      cond do
        typed? -> typed
        provision.edit? -> proposed
        true -> nil
      end

    assigns
    |> assign(:proposed_user_name, proposed)
    |> assign(:shown_user_name, shown)
    # The box is a new element when what it offers changes: the placeholder sits
    # inside it, and an ignored box is never patched.
    |> assign(:name_key, :erlang.phash2({shown, proposed}))
    |> assign(:connection_key, :erlang.phash2(Map.get(provision, :default_connection_name)))
  end

  attr :provision, :map, required: true, doc: "`SESProvisionState.view/5`"
  attr :region, :string, default: nil
  attr :user_name, :string, default: ""
  attr :user_name_default, :string, default: nil

  def admin_provision(assigns) do
    provision = assigns.provision

    assigns =
      assigns
      |> assign(:running?, provision.running?)
      |> assign(:region_ok?, Region.valid?(assigns.region))
      |> assign_user_name()
      |> assign(:iam_users, @iam_users)

    ~H"""
    <div id="aws-ses-provision" class="space-y-3">
      <.status provision={@provision} />

      <div id="aws-ses-provision-warning" class="alert alert-warning text-sm" role="alert">
        <.icon name="hero-exclamation-triangle" class="w-5 h-5 shrink-0" />
        <span>
          {gettext(
            "A key that can create users with any rights is as strong as an admin key, whatever it is called. It must not outlive this setup: the box below deletes it as soon as the connection is saved. Never use the root user's key: it is refused."
          )}
        </span>
      </div>

      <details
        id="aws-ses-provision-permissions"
        phx-mounted={Phoenix.LiveView.JS.ignore_attributes(["open"])}
        class="rounded-lg border border-base-300 bg-base-100"
      >
        <summary class="cursor-pointer select-none px-3 py-2 text-sm font-medium text-base-content">
          {gettext("Permissions of a narrower key")}
        </summary>
        <div class="px-3 pb-3 space-y-2">
          <p class="text-xs text-base-content/60">
            {gettext(
              "If you make a narrower key than IAMFullAccess yourself, it needs these permissions. DeleteAccessKey is used on the admin key itself and on the key a run made."
            )}
          </p>
          <IntegrationsUI.copy_block
            id="aws-ses-provision-permissions-list"
            text={permissions_text()}
          />
        </div>
      </details>

      <form
        id="aws-ses-provision-form"
        phx-submit="provision_ses"
        autocomplete="off"
        class="space-y-3"
      >
        <fieldset disabled={@running?} class="space-y-3">
          <div
            id={"aws-ses-provision-secrets-#{@provision.attempt}"}
            phx-update="ignore"
            class="space-y-3"
          >
            <label class="flex flex-col gap-1 w-full max-w-md">
              <span class="text-xs font-medium text-base-content">
                {gettext("Admin Access Key ID")}
              </span>
              <input
                type="text"
                id="aws-ses-provision-admin-key-id"
                data-1p-ignore
                data-lpignore="true"
                name="admin_access_key_id"
                placeholder="AKIA…"
                autocomplete="off"
                spellcheck="false"
                class="input input-sm w-full font-mono"
              />
            </label>
            <label class="flex flex-col gap-1 w-full max-w-md">
              <span class="text-xs font-medium text-base-content">
                {gettext("Admin Secret Access Key")}
              </span>
              <input
                type="password"
                id="aws-ses-provision-admin-secret"
                data-1p-ignore
                data-lpignore="true"
                name="admin_secret_password"
                autocomplete="new-password"
                spellcheck="false"
                class="input input-sm w-full font-mono"
              />
            </label>
            <label class="flex flex-col gap-1 w-full max-w-md">
              <span class="text-xs font-medium text-base-content">
                {gettext("Session token (optional)")}
              </span>
              <input
                type="password"
                id="aws-ses-provision-admin-token"
                data-1p-ignore
                data-lpignore="true"
                name="admin_session_token_password"
                autocomplete="new-password"
                spellcheck="false"
                class="input input-sm w-full font-mono"
              />
              <span class="text-xs text-base-content/50 mt-1">
                {gettext("Only for temporary keys that start with ASIA (IAM Identity Center).")}
              </span>
            </label>
            <label class="flex items-center gap-2 cursor-pointer">
              <input type="hidden" name="delete_admin_key" value="false" />
              <input
                type="checkbox"
                id="aws-ses-provision-delete-key"
                name="delete_admin_key"
                value="true"
                checked
                class="checkbox checkbox-sm"
              />
              <span class="text-sm">
                {gettext("Delete this admin key when the setup is done")}
              </span>
            </label>
          </div>

          <%!-- The IAM user name follows the name the page proposes; the connection
               name is typed once and must outlive that. --%>
          <div
            id={"aws-ses-provision-user-#{@provision.attempt}-#{@name_key}"}
            phx-update="ignore"
            class="space-y-3"
          >
            <label class="flex flex-col gap-1 w-full max-w-md">
              <span class="text-xs font-medium text-base-content">
                {gettext("IAM user name")}
              </span>
              <input
                type="text"
                id="aws-ses-provision-user-name"
                name="user_name"
                value={@shown_user_name}
                placeholder={@proposed_user_name}
                maxlength="64"
                autocomplete="off"
                spellcheck="false"
                class="input input-sm w-full font-mono"
              />
            </label>
          </div>

          <div
            :if={!@provision.edit?}
            id={"aws-ses-provision-name-#{@provision.attempt}-#{@connection_key}"}
            phx-update="ignore"
            class="space-y-3"
          >
            <label class="flex flex-col gap-1 w-full max-w-md">
              <span class="text-xs font-medium text-base-content">
                {gettext("Connection Name")}
              </span>
              <input
                type="text"
                id="aws-ses-provision-connection-name"
                name="connection_name"
                value={@provision.default_connection_name}
                autocomplete="off"
                class="input input-sm w-full"
              />
            </label>
          </div>

          <p :if={@region_ok?} id="aws-ses-provision-region" class="text-sm">
            <span class="text-base-content/60">{gettext("Region")}:</span>
            <code class="bg-base-300 px-1 rounded text-xs">{@region}</code>
          </p>
          <p :if={!@region_ok?} id="aws-ses-provision-no-region" class="text-sm text-warning">
            {gettext("Choose the region first")}
          </p>

          <p :if={@provision.edit?} id="aws-ses-provision-replace" class="text-xs text-warning">
            {gettext(
              "This replaces the key this connection uses now. The old key stays active in AWS until you delete it."
            )}
            <span :if={@provision.saved_key_id}>
              {gettext("The current Access Key ID is %{id}.", id: @provision.saved_key_id)}
            </span>
            {gettext(
              "A run also puts the setup policy back over a narrowed running policy on that IAM user."
            )}
            <a
              id="aws-ses-provision-users-link"
              href={@iam_users}
              target="_blank"
              rel="noopener noreferrer"
              class="link link-primary"
            >
              {gettext("Open the IAM users")}
            </a>
          </p>

          <button
            id="aws-ses-provision-submit"
            type="submit"
            class="btn btn-primary btn-sm"
            disabled={@running? or !@region_ok?}
            phx-disable-with={gettext("Setting up…")}
          >
            {gettext("Set up with this key")}
          </button>
        </fieldset>
      </form>
    </div>
    """
  end

  # --- what the last run came to ---------------------------------------------------

  attr :provision, :map, required: true

  defp status(assigns) do
    ~H"""
    <div id="aws-ses-provision-status" class="space-y-2" aria-live="polite">
      <p
        :if={@provision.running?}
        id="aws-ses-provision-running"
        class="text-sm text-base-content/70"
      >
        <span class="loading loading-spinner loading-xs"></span>
        {running_text(@provision.stage)}
        <strong id="aws-ses-provision-keep-open">
          {gettext("Keep this page open until the result shows.")}
        </strong>
        <span :if={@provision.stage == :provisioning} id="aws-ses-provision-closed-note">
          {gettext(
            "If this page closes first, nothing is saved. The site then tries to delete the new key and, if the box is checked, the admin key. Check the user's access keys afterwards."
          )}
        </span>
      </p>

      <.outcome :if={@provision.outcome} outcome={@provision.outcome} provision={@provision} />

      <div
        :if={@provision.copy}
        id="aws-ses-provision-copy-box"
        class="alert alert-error text-sm flex-col items-start"
        role="alert"
      >
        <span>
          {gettext("Copy it now: AWS will not show the secret again.")}
        </span>
        <IntegrationsUI.copy_block
          id="aws-ses-provision-copy-text"
          text={"Access Key ID:     #{@provision.copy.access_key_id}\nSecret Access Key: #{@provision.copy.secret_access_key}"}
        />
      </div>
    </div>
    """
  end

  defp running_text(:activating),
    do: gettext("The connection is saved. Waiting for AWS to accept the new key…")

  defp running_text(_stage), do: gettext("Asking AWS to make the user and the key…")

  attr :outcome, :any, required: true
  attr :provision, :map, required: true

  defp outcome(%{outcome: {:error, code}} = assigns) do
    pending = assigns.provision.pending

    assigns =
      assigns
      |> assign(:code, code)
      |> assign(:user_name, pending && pending.user_name)
      |> assign(:root_credentials, @root_credentials)
      # No pending: the run never started, nothing was sent to AWS.
      |> assign(
        :admin_key_left?,
        admin_key_left?(code) and not is_nil(pending) and not pending.admin_temporary?
      )

    ~H"""
    <div id="aws-ses-provision-error" class="alert alert-error text-sm" role="alert">
      <.icon name="hero-x-circle" class="w-5 h-5 shrink-0" />
      <span>
        {error_text(@code, @user_name)}
        <a
          :if={shows_keys_link?(@code)}
          id="aws-ses-provision-keys-link"
          href={keys_url(@user_name)}
          target="_blank"
          rel="noopener noreferrer"
          class="link link-primary"
        >
          {gettext("Open the user's access keys")}
        </a>
        <span :if={@code == :root_key} id="aws-ses-provision-root-key">
          {gettext("The site made no change with it. Delete this root access key in the AWS console.")}
          <a
            id="aws-ses-provision-root-key-link"
            href={@root_credentials}
            target="_blank"
            rel="noopener noreferrer"
            class="link link-primary"
          >
            {gettext("Open the security credentials")}
          </a>
        </span>
      </span>
    </div>
    <.admin_key_warning :if={@admin_key_left?} admin={:kept} />
    """
  end

  defp outcome(%{outcome: {:save_failed, details}} = assigns) do
    assigns = assign(assigns, :details, details)

    ~H"""
    <div id="aws-ses-provision-save-failed" class="alert alert-error text-sm" role="alert">
      <.icon name="hero-x-circle" class="w-5 h-5 shrink-0" />
      <span>
        {gettext(
          "The IAM user %{name} and its access key were made, but the connection could not be saved. The temporary admin key was not deleted, so you can try again.",
          name: @details.user_name
        )}
      </span>
    </div>
    <.admin_key_warning
      :if={!@provision.pending.admin_temporary?}
      admin_user={@details.admin_user}
      admin={:kept}
    />
    """
  end

  defp outcome(%{outcome: {:done, details}} = assigns) do
    assigns = assign(assigns, :details, details)

    ~H"""
    <div id="aws-ses-provision-done" class="alert alert-success text-sm" role="status">
      <.icon name="hero-check-circle" class="w-5 h-5 shrink-0" />
      <span>
        {gettext("The connection now uses a new access key of the IAM user %{name}.",
          name: @details.user_name
        )}
        <span :if={@details.admin == :deleted} id="aws-ses-provision-admin-deleted">
          {gettext("The temporary key is deleted.")}
          <.delete_user_line admin_user={@details.admin_user} />
        </span>
        <span :if={@details.admin == :temporary} id="aws-ses-provision-admin-expires">
          {gettext("The temporary credentials expire on their own.")}
        </span>
      </span>
    </div>
    <.admin_key_warning
      :if={@details.admin not in [:deleted, :temporary]}
      admin_user={@details.admin_user}
      admin={@details.admin}
    />
    <p :if={!@details.ready?} id="aws-ses-provision-not-ready" class="text-sm text-base-content/70">
      {gettext(
        "AWS does not accept the new key yet. This can take a minute: press Test Connection then."
      )}
    </p>
    """
  end

  attr :admin_user, :string, default: nil

  defp delete_user_line(assigns) do
    ~H"""
    <%= if @admin_user do %>
      {gettext("Delete the user %{name} too.", name: @admin_user)}
      <a
        id="aws-ses-provision-admin-user-link"
        href={keys_url(@admin_user)}
        target="_blank"
        rel="noopener noreferrer"
        class="link link-primary"
      >
        {gettext("Open the user")}
      </a>
    <% else %>
      {gettext("Delete the IAM user the admin key belonged to too.")}
    <% end %>
    """
  end

  attr :admin_user, :string, default: nil
  attr :admin, :atom, required: true

  defp admin_key_warning(assigns) do
    ~H"""
    <div id="aws-ses-provision-admin-key-warning" class="alert alert-warning text-sm" role="alert">
      <.icon name="hero-exclamation-triangle" class="w-5 h-5 shrink-0" />
      <span>
        {gettext("Delete the temporary admin key now: it can still do anything in your AWS account.")}
        <span :if={@admin == :delete_failed}>
          {gettext("The site tried to delete it and could not.")}
        </span>
        <span :if={@admin == :unknown}>{gettext("It is not known whether it was deleted.")}</span>
        <a
          id="aws-ses-provision-admin-key-link"
          href={keys_url(@admin_user)}
          target="_blank"
          rel="noopener noreferrer"
          class="link link-primary"
        >
          {gettext("Open the user's access keys")}
        </a>
      </span>
    </div>
    """
  end

  # The errors that come after AWS took the admin key: the site did not delete it
  # (it deletes it only after the connection is saved), and it can still do anything.
  defp admin_key_left?(code),
    do:
      code in [:foreign_user, :two_keys, :unreachable, :stopped, :unexpected] or
        match?({:access_denied, _}, code) or match?({:aws_error, _}, code)

  # The errors after which a key may exist in AWS that the site does not hold.
  defp shows_keys_link?(code),
    do: code in [:two_keys, :unreachable, :stopped, :unexpected] or match?({:aws_error, _}, code)

  # --- error texts ---------------------------------------------------------------------

  defp error_text(:missing_admin_key, _user),
    do: gettext("Enter the admin Access Key ID and the Secret Access Key.")

  defp error_text(:region_required, _user), do: gettext("Choose the region first")

  defp error_text(:unsupported_region, _user),
    do:
      gettext(
        "The temporary admin key can set up only the regions of the SES region list. For this region use the CloudShell script or the console."
      )

  defp error_text(:invalid_user_name, _user),
    do:
      gettext(
        "That IAM user name is not allowed. Use letters, digits and + = , . @ _ - only, up to 64 characters, starting with a letter or digit."
      )

  defp error_text(:empty_name, _user), do: gettext("Please enter a connection name.")

  defp error_text(:invalid_admin_key, _user),
    do:
      gettext(
        "AWS does not accept this admin key. Check the Access Key ID, the secret and, for a temporary key, the session token."
      )

  defp error_text(:root_key, _user),
    do:
      gettext(
        "This is the root user's key. Use the key of a temporary IAM user, not the root user's."
      )

  defp error_text({:access_denied, action}, _user),
    do:
      gettext(
        "The admin key is not allowed to call %{action}. Give its user IAMFullAccess, or the permissions listed above.",
        action: action
      )

  defp error_text(:user_name_taken, _user),
    do:
      gettext(
        "Another Amazon SES connection already uses this IAM user name. Two connections must not share one user — choose a different connection name or IAM user name."
      )

  defp error_text(:foreign_user, user),
    do:
      gettext(
        "An IAM user named %{name} exists and was not made by PhoenixKit. Choose another IAM user name.",
        name: user
      )

  defp error_text(:two_keys, user),
    do:
      gettext(
        "The IAM user %{name} already has two access keys. Delete one of them, then try again.",
        name: user
      )

  defp error_text({:aws_error, code}, _user),
    do:
      gettext(
        "AWS answered with an error (%{code}). Nothing was saved. If it made a key before the error, delete that key on the user's page: nobody holds its secret.",
        code: code
      )

  defp error_text(:unreachable, _user),
    do:
      gettext(
        "Could not reach AWS. Nothing was saved. If it made a key before the connection broke, delete that key on the user's page: nobody holds its secret."
      )

  defp error_text(_other, _user),
    do:
      gettext(
        "The setup stopped unexpectedly. Nothing was saved. If AWS made a key before it stopped, delete that key on the user's page: nobody holds its secret."
      )
end
