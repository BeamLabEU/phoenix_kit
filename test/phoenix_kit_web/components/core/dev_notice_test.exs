defmodule PhoenixKitWeb.Components.Core.DevNoticeTest do
  # Mutates global :phoenix_kit mailer config.
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

  alias PhoenixKitWeb.Components.Core.DevNotice

  # A host whose endpoint runs a code reloader (a development server) or not.
  defmodule DevHost.Endpoint do
    def url, do: "http://localhost:4000"
    def config(:code_reloader), do: true
    def config(_), do: nil
  end

  defmodule ProdHost.Endpoint do
    def url, do: "https://example.com"
    def config(_), do: nil
  end

  setup do
    prev_own = Application.get_env(:phoenix_kit, PhoenixKit.Mailer)
    prev_delegate = Application.get_env(:phoenix_kit, :mailer)
    prev_parent = Application.get_env(:phoenix_kit, :parent_module)
    Application.delete_env(:phoenix_kit, :mailer)
    Application.put_env(:phoenix_kit, :parent_module, __MODULE__.DevHost)

    on_exit(fn ->
      if prev_parent,
        do: Application.put_env(:phoenix_kit, :parent_module, prev_parent),
        else: Application.delete_env(:phoenix_kit, :parent_module)

      Application.delete_env(:phoenix_kit, PhoenixKit.Mailer)
      Application.delete_env(:phoenix_kit, :mailer)
      if prev_own, do: Application.put_env(:phoenix_kit, PhoenixKit.Mailer, prev_own)
      if prev_delegate, do: Application.put_env(:phoenix_kit, :mailer, prev_delegate)
    end)

    :ok
  end

  defp render_notice do
    render_component(&DevNotice.dev_mailbox_notice/1, %{})
  end

  test "does not render when the resolved mailer is not local" do
    Application.put_env(:phoenix_kit, PhoenixKit.Mailer, adapter: Swoosh.Adapters.SMTP)
    refute render_notice() =~ "Development mode"
  end

  test "gate closed: points at the server log, never links the mailbox" do
    Application.put_env(:phoenix_kit, PhoenixKit.Mailer, adapter: Swoosh.Adapters.Local)
    html = render_notice()
    assert html =~ "written to the server log"
    refute html =~ "/dev/mailbox"
  end

  test "not on a production server, even with the local adapter" do
    Application.put_env(:phoenix_kit, PhoenixKit.Mailer, adapter: Swoosh.Adapters.Local)
    Application.put_env(:phoenix_kit, :parent_module, __MODULE__.ProdHost)
    refute render_notice() =~ "Development mode"
  end

  # The gate-open variant needs the settings row in the DB and is covered by
  # the email-sending LV test (dev_mailbox_toggle_test.exs); here we pin the
  # DB-less default, which must read as "closed".
end
