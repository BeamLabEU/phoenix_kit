defmodule PhoenixKitWeb.Users.AccountGateTest do
  @moduledoc """
  `account_gate_path/1` and `account_gate_ok?/1`: what a host endpoint that answers by itself
  (JSON, a page of its own) asks instead of copying the rule of the redirecting plugs.
  """
  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog
  import PhoenixKit.Test.Fixtures

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Users.Auth, as: WebAuth

  defmodule InviteOnly do
    @moduledoc false
    def module_key, do: "referrals"
    def get_config, do: %{enabled: true, required: true}
  end

  defp put_setting(key, value) do
    capture_log(fn -> {:ok, _} = Settings.update_boolean_setting(key, value) end)
  end

  defp require_codes! do
    ModuleRegistry.register(InviteOnly)
    on_exit(fn -> ModuleRegistry.unregister(InviteOnly) end)

    put_setting("referral_codes_required", true)
    put_setting("referral_grandfather_existing", false)
  end

  # Both forms of the subject, and the yes/no beside the path: they never disagree.
  defp gate(user) do
    scope = Scope.for_user(user)
    path = WebAuth.account_gate_path(scope)

    assert WebAuth.account_gate_path(user) == path
    assert WebAuth.account_gate_ok?(scope) == is_nil(path)
    assert WebAuth.account_gate_ok?(user) == is_nil(path)

    path
  end

  test "an admitted account has no path" do
    assert gate(confirmed_user_fixture()) == nil
  end

  test "an unconfirmed account goes to the confirmation page while confirmation is required" do
    user = user_fixture()
    assert gate(user) == Routes.path("/users/confirm")

    put_setting("require_email_confirmation", false)
    assert gate(user) == nil
  end

  test "an account without a referral code goes to the code page while codes are required" do
    require_codes!()
    user = confirmed_user_fixture()
    assert gate(user) == Routes.path("/users/referral")

    put_setting("referral_codes_required", false)
    assert gate(user) == nil
  end

  test "with both missing the e-mail comes first, then the code" do
    require_codes!()
    user = user_fixture()
    assert gate(user) == Routes.path("/users/confirm")

    put_setting("require_email_confirmation", false)
    assert gate(user) == Routes.path("/users/referral")
  end

  # `nil` would read as "let them in": nobody signed in is not an admitted account.
  test "with nobody signed in it is the sign-in page" do
    for subject <- [nil, Scope.for_user(nil), %Scope{}] do
      assert WebAuth.account_gate_path(subject) == Routes.path("/users/log-in")
      refute WebAuth.account_gate_ok?(subject)
    end
  end

  # `gate/1` builds the scope by hand here. The plugs drop a deactivated user
  # earlier, when they fetch the scope, so this asserts the path functions'
  # own answer — not plug parity for a hand-built scope (see the review doc).
  test "a deactivated user is not signed in" do
    user = %{confirmed_user_fixture() | is_active: false}

    assert gate(user) == Routes.path("/users/log-in")
  end

  test "the path is the one the redirecting plug sends to" do
    user = user_fixture()

    conn =
      Phoenix.ConnTest.build_conn()
      |> Plug.Test.init_test_session(%{})
      |> Phoenix.Controller.fetch_flash()
      |> Plug.Conn.assign(:phoenix_kit_current_scope, Scope.for_user(user))
      |> WebAuth.require_authenticated_scope([])

    assert Phoenix.ConnTest.redirected_to(conn) == gate(user)
  end
end
