defmodule PhoenixKitWeb.Components.SignInProviderSetup do
  @moduledoc false
  # How to get the keys, for PhoenixKit's own three providers: the `setup` of their
  # declarations. Each renders `<li>` items only; the page draws the list around them.

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  def google(assigns) do
    ~H"""
    <li>
      {gettext("Visit")}
      <a
        href="https://console.cloud.google.com/apis/credentials"
        target="_blank"
        class="link link-primary"
      >
        Google Cloud Console
      </a>
    </li>
    <li>{gettext("Create project or select existing one")}</li>
    <li>
      {gettext("Go to")} <strong>{gettext("Credentials")}</strong>
      → <strong>{gettext("Create Credentials")}</strong>
      → <strong>{gettext("OAuth client ID")}</strong>
    </li>
    <li>
      {gettext("Select")}
      <strong>{gettext("Web application")}</strong> {gettext("type")}
    </li>
    <li>
      {gettext("Add callback URL above to")}
      <strong>{gettext("Authorized redirect URIs")}</strong>
    </li>
    <li>{gettext("Copy Client ID and Secret to fields above")}</li>
    <li>
      {gettext("Click")}
      <strong>{gettext("Test Credentials")}</strong> {gettext("to verify setup")}
    </li>
    """
  end

  def github(assigns) do
    ~H"""
    <li>
      {gettext("Visit")}
      <a
        href="https://github.com/settings/developers"
        target="_blank"
        class="link link-primary"
      >
        GitHub Developer Settings
      </a>
    </li>
    <li>
      {gettext("Go to")} <strong>{gettext("OAuth Apps")}</strong>
      → <strong>{gettext("New OAuth App")}</strong>
    </li>
    <li>
      {gettext("Enter")} <strong>{gettext("Application name")}</strong>
      {gettext("and")} <strong>{gettext("Homepage URL")}</strong>
    </li>
    <li>
      {gettext("Add callback URL above to")}
      <strong>{gettext("Authorization callback URL")}</strong>
    </li>
    <li>
      {gettext("Click")} <strong>{gettext("Register application")}</strong>
    </li>
    <li>
      {gettext("Copy")} <strong>{gettext("Client ID")}</strong>
      {gettext("and generate/copy")} <strong>{gettext("Client Secret")}</strong>
    </li>
    <li>
      {gettext("Click")}
      <strong>{gettext("Test Credentials")}</strong> {gettext("to verify setup")}
    </li>
    """
  end

  def facebook(assigns) do
    ~H"""
    <li>
      {gettext("Visit")}
      <a
        href="https://developers.facebook.com/apps"
        target="_blank"
        class="link link-primary"
      >
        Facebook Developers Console
      </a>
    </li>
    <li>
      {gettext("Create a new app or select existing one")}
    </li>
    <li>
      {gettext("Add")} <strong>Facebook Login</strong> {gettext("product")}
    </li>
    <li>
      {gettext("Go to")} <strong>Facebook Login</strong> → <strong>{gettext("Settings")}</strong>
    </li>
    <li>
      {gettext("Add callback URL above to")}
      <strong>{gettext("Valid OAuth Redirect URIs")}</strong>
    </li>
    <li>
      {gettext("Go to")} <strong>{gettext("Settings")}</strong> → <strong>{gettext("Basic")}</strong>
    </li>
    <li>
      {gettext("Copy")} <strong>{gettext("App ID")}</strong>
      {gettext("and")} <strong>{gettext("App Secret")}</strong>
      {gettext("to fields above")}
    </li>
    <li>
      {gettext("Switch app from")} <strong>{gettext("Development")}</strong>
      {gettext("to")} <strong>{gettext("Live")}</strong>
      {gettext("mode")}
    </li>
    <li>
      {gettext("Click")}
      <strong>{gettext("Test Credentials")}</strong> {gettext("to verify setup")}
    </li>
    """
  end
end
