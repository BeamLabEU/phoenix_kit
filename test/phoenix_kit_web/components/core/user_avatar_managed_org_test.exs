defmodule PhoenixKitWeb.Components.Core.UserAvatarManagedOrgTest do
  @moduledoc """
  A managed organization's `email` is an `org-<uuid>@organization.invalid`
  placeholder. An avatar without a picture takes its letters from the
  organization's name, or from its contact address, never the placeholder —
  also when the caller passes a plain map instead of a `%User{}`.
  """

  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias PhoenixKitWeb.Components.Core.UserInfo

  @placeholder "zz-0190f5e2@organization.invalid"

  defp initials(user) do
    html = render_component(&UserInfo.user_avatar/1, user: user, gravatar: false)
    [span] = html |> Floki.parse_fragment!() |> Floki.find("span")
    span |> Floki.text() |> String.trim()
  end

  test "a plain map of a managed organization uses its name" do
    assert initials(%{
             uuid: "0190f5e2-0000-7000-8000-000000000001",
             managed_by_members: true,
             organization_name: "Acme Works",
             email: @placeholder,
             custom_fields: %{}
           }) == "AW"
  end

  test "without a name, the contact address stands in, never the placeholder" do
    assert initials(%{
             uuid: "0190f5e2-0000-7000-8000-000000000002",
             managed_by_members: true,
             email: @placeholder,
             contact_email: "kontor@acme.example",
             custom_fields: %{}
           }) == "K"
  end

  test "with neither, the placeholder is not used" do
    refute initials(%{
             uuid: "0190f5e2-0000-7000-8000-000000000003",
             managed_by_members: true,
             email: @placeholder,
             custom_fields: %{}
           }) == "Z"
  end
end
