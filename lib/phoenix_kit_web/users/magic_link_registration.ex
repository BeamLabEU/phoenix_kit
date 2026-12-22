defmodule PhoenixKitWeb.Users.MagicLinkRegistration do
  @moduledoc """
  LiveView for magic link registration completion form.
  """

  use PhoenixKitWeb, :live_view

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.MagicLinkRegistration
  alias PhoenixKit.Users.Referrals
  alias PhoenixKit.Users.Setup
  alias PhoenixKit.Utils.IpAddress
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Users.Auth, as: WebAuth
  alias PhoenixKitWeb.Users.BotCheck

  @impl true
  def mount(%{"token" => token} = params, session, socket) do
    case WebAuth.maybe_redirect_authenticated(socket, params, session) do
      {:redirect, socket} ->
        {:ok, socket}

      :cont ->
        # Gate the completion page too, not just the request page. Otherwise a
        # link already sitting in an inbox still creates an account after an
        # admin has switched magic-link registration off.
        #
        # BOTH switches, matching the request page. `allow_registration` is the
        # broader one — "no new accounts at all" — so honouring only the
        # magic-link-specific setting here left the wider switch as exactly the
        # kind of button-hiding-without-route-closing this page was fixed for.
        cond do
          not PhoenixKit.Settings.get_boolean_setting("allow_registration", true) ->
            # Registration is closed outright, so /users/register is no help.
            {:ok,
             socket
             |> put_flash(:error, gettext("Registration is currently disabled."))
             |> redirect(to: Routes.path("/users/log-in"))}

          not WebAuth.magic_link_registration_enabled?() ->
            {:ok,
             socket
             |> put_flash(:error, gettext("Magic link registration is currently disabled."))
             |> redirect(to: Routes.path("/users/register"))}

          true ->
            mount_completion_form(token, params, socket)
        end
    end
  end

  defp mount_completion_form(token, params, socket) do
    case MagicLinkRegistration.verify_registration_token(token) do
      {:ok, email} ->
        # Get referral codes configuration
        referral_codes_config = Referrals.get_config()

        # Generate username suggestion from email
        suggested_username = User.generate_username_from_email(email)

        # What this form may create. There is no picker here (the visitor
        # already proved the address; the site decides the type), so the mode
        # is applied straight to the seed struct and enforced again on submit.
        account_type_mode = Auth.registration_account_type()

        changeset =
          Auth.change_user_registration(%User{
            email: email,
            username: suggested_username,
            account_type: default_account_type(account_type_mode)
          })

        # Extract IP address for geolocation. The shared reader, not a hand-rolled
        # one: a peer address is an :inet tuple, and an IPv6 peer is an 8-tuple
        # that `to_string/1` cannot print — the mount would crash for every IPv6
        # visitor. `extract_from_socket/1` formats any tuple (:inet.ntoa), unmaps
        # IPv4-mapped addresses, and reads the forwarding headers like every
        # other page does.
        ip_address = IpAddress.extract_from_socket(socket)

        {:ok,
         socket
         |> assign(:page_title, gettext("Complete Registration"))
         |> assign(:token, token)
         |> assign(:email, email)
         |> assign(:ip_address, ip_address)
         # Where the visitor was headed when they asked for the link; the
         # emailed URL carries it and the form posts it back as a hidden field,
         # so the sign-in after registration lands there. Sanitized like every
         # other door (`Routes.local_path?/1`).
         |> assign(
           :return_to,
           if(Routes.local_path?(params["return_to"]), do: params["return_to"])
         )
         # Mount is the only place the peer is readable (`PhoenixKit.Users.Setup`).
         |> assign(:first_owner_claim, Setup.claim_from_socket(socket, nil))
         |> assign(:account_type_mode, account_type_mode)
         |> assign(:referral_codes_enabled, referral_codes_config.enabled)
         |> assign(:referral_codes_required, referral_codes_config.required)
         |> assign(:referral_code, nil)
         |> assign(:referral_code_error, nil)
         |> assign(:trigger_submit, false)
         |> assign(:check_errors, false)
         |> assign(:remember_me_available, WebAuth.remember_me_enabled?())
         |> assign(:remember_me, WebAuth.remember_me_default?())
         |> assign_form(changeset)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, gettext("Registration link is invalid or has expired."))
         |> redirect(to: Routes.path("/users/register"))}
    end
  end

  @impl true
  def handle_event("validate", %{"user" => user_params} = params, socket) do
    referral_code = params["referral_code"]
    user_params = form_params(user_params, socket.assigns.account_type_mode)

    # Track the checkbox across re-renders so unticking it sticks.
    socket = assign(socket, :remember_me, user_params["remember_me"] == "true")

    case validate_referral_code(referral_code, socket, :change) do
      {:ok, _} ->
        socket =
          socket
          |> assign(referral_code: referral_code)
          |> assign(referral_code_error: nil)

        changeset =
          %User{email: socket.assigns.email}
          |> Auth.change_user_registration(user_params)
          |> Map.put(:action, :validate)

        {:noreply, assign_form(socket, changeset)}

      {:error, error_message} ->
        socket =
          socket
          |> assign(referral_code: referral_code)
          |> assign(referral_code_error: error_message)

        changeset =
          %User{email: socket.assigns.email}
          |> Auth.change_user_registration(user_params)
          |> Map.put(:action, :validate)

        {:noreply, assign_form(socket, changeset)}
    end
  end

  @impl true
  # Both switches are re-checked on the submit, not only at mount: a completion
  # page that sat open while an admin closed registration must not create the
  # account (the mount gates both, and says the same words).
  def handle_event("save", %{"user" => user_params} = params, socket) do
    cond do
      not PhoenixKit.Settings.get_boolean_setting("allow_registration", true) ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Registration is currently disabled."))
         |> redirect(to: Routes.path("/users/log-in"))}

      not WebAuth.magic_link_registration_enabled?() ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Magic link registration is currently disabled."))
         |> redirect(to: Routes.path("/users/register"))}

      true ->
        save_registration(user_params, params, socket)
    end
  end

  defp save_registration(user_params, params, socket) do
    referral_code = params["referral_code"]
    user_params = save_params(user_params, socket.assigns.account_type_mode)

    case validate_referral_code(referral_code, socket, :submit) do
      {:ok, _validated_code} ->
        # Add referral_code to user params
        user_params =
          if referral_code && String.trim(referral_code) != "" do
            Map.put(user_params, "referral_code", referral_code)
          else
            user_params
          end

        # Complete registration
        case MagicLinkRegistration.complete_registration(
               socket.assigns.token,
               user_params,
               socket.assigns.ip_address,
               first_owner: socket.assigns[:first_owner_claim]
             ) do
          {:ok, user} ->
            changeset = Auth.change_user_registration(user)

            {:noreply,
             socket
             |> assign(
               trigger_submit: true,
               login_handoff: BotCheck.sign_handoff(socket, :registered, user.email)
             )
             |> assign_form(changeset)}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply, socket |> assign(check_errors: true) |> assign_form(changeset)}

          # `complete_registration/3` also returns bare atoms — `:invalid_token`
          # once the token expires while the form sits open, and
          # `:email_already_exists` if the address is claimed in between.
          # Without these clauses either outcome was a CaseClauseError.
          {:error, reason} ->
            {:noreply,
             socket
             |> put_flash(:error, completion_error_message(reason))
             |> redirect(to: Routes.path("/users/register/magic-link"))}
        end

      {:error, error_message} ->
        socket =
          socket
          |> assign(referral_code: referral_code)
          |> assign(referral_code_error: error_message)
          |> assign(check_errors: true)

        {:noreply, socket}
    end
  end

  defp completion_error_message(:email_already_exists),
    do: gettext("That email is already registered. Please log in instead.")

  defp completion_error_message(_),
    do: gettext("Registration link is invalid or has expired. Please request a new one.")

  # Only what this form legitimately owns. `registration_changeset/3` also casts
  # `custom_fields` and the geo columns — fine for server-side callers, but a
  # phx-submit payload is whatever the client sends.
  @form_fields ~w(email username password first_name last_name account_type
                  organization_name user_timezone remember_me return_to)

  # While the visitor types, LiveView's `_unused_<field>` markers pass too: they
  # are how the form knows which fields have not been touched yet, to keep their
  # errors hidden (`PhoenixKitWeb.Components.Core.Input.field_errors/1`).
  # Nothing casts them.
  @form_keys @form_fields ++ Enum.map(@form_fields, &"_unused_#{&1}")

  defp form_params(user_params, mode, keys \\ @form_keys)

  defp form_params(user_params, mode, keys) when is_map(user_params) do
    user_params
    |> Map.take(keys)
    |> Auth.enforce_registration_account_type(mode)
  end

  defp form_params(other, _mode, _keys), do: other

  # A browser submit carries no `_unused_` markers; one sent anyway must not hide
  # the errors of the save it failed.
  defp save_params(user_params, mode), do: form_params(user_params, mode, @form_fields)

  defp default_account_type("organization"), do: "organization"
  defp default_account_type(_mode), do: "person"

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    form = to_form(changeset, as: "user")

    if changeset.valid? do
      assign(socket, form: form, check_errors: false)
    else
      assign(socket, form: form)
    end
  end

  # `context` is `:change` while the user types and `:submit` on the final
  # attempt. See `PhoenixKit.Users.Referrals.validate_for_signup/2` for why the
  # two differ and why every rejection reads the same.
  defp validate_referral_code(referral_code, socket, context) do
    Referrals.validate_for_signup(referral_code,
      enabled?: socket.assigns.referral_codes_enabled,
      required?: socket.assigns.referral_codes_required,
      context: context,
      ip_address: socket.assigns[:ip_address]
    )
  end
end
