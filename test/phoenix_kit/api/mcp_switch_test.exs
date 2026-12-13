defmodule PhoenixKit.API.MCPSwitchTest do
  @moduledoc """
  The MCP switch (`api_mcp_enabled`, `PhoenixKit.API.Config.mcp_enabled?/0`): it decides
  whether an audience that is on is also served over MCP, and opens nothing by itself.

  Off must mean off everywhere: the two MCP endpoints, the body guard in front of them,
  OAuth (which exists for the admin MCP endpoint only) and what the public documents say.
  REST is never affected.
  """
  use PhoenixKit.DataCase, async: false

  import PhoenixKit.Test.ApiHarness
  import PhoenixKit.Test.McpHarness
  import Plug.Test, only: [conn: 3]

  alias PhoenixKit.API.BodyGuard
  alias PhoenixKit.API.Config
  alias PhoenixKit.API.OAuth.Status
  alias PhoenixKit.API.PublicDiscovery
  alias PhoenixKit.API.PublicDiscovery.Guide
  alias PhoenixKit.API.PublicDiscovery.GuideHTML
  alias PhoenixKit.API.PublicDiscovery.GuideMarkdown
  alias PhoenixKit.API.REST
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.DiscoveryTools
  alias PhoenixKit.Utils.Routes

  @origin "https://shop.test"
  @ping ~s({"jsonrpc":"2.0","id":1,"method":"ping"})

  setup do
    setup_api()
    put_setting("site_url", @origin)
    {owner, _role} = user_with(["dashboard", "settings"])
    {_key, token} = issue_key(owner, ["testkit.items:read"])
    %{token: token}
  end

  defp mcp(on?), do: put_setting("api_mcp_enabled", to_string(on?))

  defp ping(audience, opts \\ []), do: post_rpc(audience, message("ping"), opts)

  defp rest(audience, opts \\ []),
    do: :get |> api_conn("/", opts) |> REST.call(REST.init(audience: audience))

  describe "Config.mcp_enabled?/0" do
    test "is on while the setting was never written: an upgrade keeps MCP as it was" do
      assert Settings.get_setting("api_mcp_enabled") == nil
      assert Config.mcp_enabled?()
    end

    test "follows the setting once it is written" do
      mcp(false)
      refute Config.mcp_enabled?()

      mcp(true)
      assert Config.mcp_enabled?()
    end

    test "a written value that is not exactly true counts as off" do
      # An empty value is not in the list: Settings reads it as a row that was never written.
      for value <- ["yes", "TRUE", "1", "on"] do
        put_setting("api_mcp_enabled", value)
        refute Config.mcp_enabled?(), "#{inspect(value)} read as on"
      end
    end

    test "an unreadable Settings store counts as off" do
      assert Config.mcp_enabled?()

      previous = Application.get_env(:phoenix_kit, :update_mode, false)
      Application.put_env(:phoenix_kit, :update_mode, true)
      on_exit(fn -> Application.put_env(:phoenix_kit, :update_mode, previous) end)

      refute Config.mcp_enabled?()
      refute Config.endpoint_enabled?(:admin, :mcp)
    end
  end

  describe "Config.endpoint_enabled?/2" do
    test "REST follows its audience alone; MCP needs its audience and the MCP switch" do
      mcp(false)

      assert Config.endpoint_enabled?(:admin, :rest)
      assert Config.endpoint_enabled?(:public, :rest)
      refute Config.endpoint_enabled?(:admin, :mcp)
      refute Config.endpoint_enabled?(:public, :mcp)

      mcp(true)
      assert Config.endpoint_enabled?(:admin, :mcp)
      assert Config.endpoint_enabled?(:public, :mcp)
    end

    test "MCP on opens nothing while both audiences are off" do
      switch(:admin, false)
      switch(:public, false)
      assert Config.mcp_enabled?()

      for audience <- [:admin, :public], transport <- [:rest, :mcp] do
        refute Config.endpoint_enabled?(audience, transport)
      end
    end

    test "each MCP endpoint follows its own audience" do
      switch(:public, false)

      assert Config.endpoint_enabled?(:admin, :mcp)
      refute Config.endpoint_enabled?(:public, :mcp)
    end
  end

  describe "the MCP endpoints" do
    test "answer while MCP is on", %{token: token} do
      assert ping(:admin, token: token).status == 200
      assert ping(:public).status == 200
    end

    test "answer the API's bare 404 while MCP is off, a valid key included", %{token: token} do
      mcp(false)

      for conn <- [ping(:admin, token: token), ping(:admin), ping(:public)] do
        assert conn.status == 404
        assert conn.halted
        assert %{"code" => "not_found"} = json(conn)
        # Not the 401 of a missing key: an endpoint that is off says nothing about keys.
        assert Plug.Conn.get_resp_header(conn, "www-authenticate") == []
      end
    end

    test "come back when the switch is turned on again", %{token: token} do
      mcp(false)
      assert ping(:admin, token: token).status == 404

      mcp(true)
      assert ping(:admin, token: token).status == 200
    end
  end

  describe "REST" do
    test "is not affected by the MCP switch", %{token: token} do
      mcp(false)

      assert rest(:admin, token: token).status == 200
      assert rest(:public).status == 200
    end
  end

  describe "the body guard" do
    defp guard(path), do: :post |> conn(path, @ping) |> BodyGuard.call(BodyGuard.init([]))

    test "does not read the body of an MCP path while MCP is off, and still reads REST" do
      mcp(false)

      for path <- ["/mcp/admin", "/mcp/public"] do
        guarded = guard(Routes.prefix_base() <> path)
        assert guarded.body_params == %{}
        refute guarded.halted
      end

      rest_path = Routes.path("/api/admin/v1/system.get_identity")
      assert %{"method" => "ping"} = guard(rest_path).body_params
    end

    test "reads the body of an MCP path while MCP is on" do
      assert %{"method" => "ping"} = guard(Routes.prefix_base() <> "/mcp/admin").body_params
    end
  end

  describe "OAuth" do
    setup do
      put_setting("api_oauth_enabled", "true")
      :ok
    end

    test "is on only while the admin MCP endpoint answers" do
      assert Config.oauth_enabled?()

      mcp(false)
      refute Config.oauth_enabled?()
      refute Config.oauth_dcr_enabled?()

      mcp(true)
      switch(:admin, false)
      refute Config.oauth_enabled?()
    end

    test "the status report names MCP as what stops a connection" do
      refute :mcp_off in Status.report().warnings

      mcp(false)
      report = Status.report()

      refute report.mcp_enabled
      refute report.oauth_enabled
      assert :mcp_off in report.warnings
      refute :admin_api_off in report.warnings
    end
  end

  describe "the public documents" do
    defp tools do
      [
        DiscoveryTools.public_tool("zzdisc.a_first", title: "First"),
        DiscoveryTools.public_tool("zzdisc.z_last", title: "Last")
      ]
    end

    defp build(mcp?), do: Guide.build(@origin, "en", tools(), "Acme Print", mcp?: mcp?)

    test "mcp?/0 follows the switch" do
      assert PublicDiscovery.mcp?()
      mcp(false)
      refute PublicDiscovery.mcp?()
    end

    test "the guide built without MCP has no MCP section, name or address" do
      guide = build(false)

      assert Enum.map(guide.sections, & &1.id) == ["rest", "tools", "answers", "links"]
      assert guide.title == "Acme Print — public API"

      for body <- [GuideHTML.render(guide), GuideMarkdown.render(guide)] do
        refute body =~ "/mcp/public"
        refute body =~ "MCP name"
        refute body =~ "zzdisc_a_first"
        refute body =~ "claude mcp add"
        # What REST needs is all still there.
        assert body =~ "/api/public/v1"
        assert body =~ "zzdisc.a_first"
      end
    end

    test "the guide built with MCP is as before" do
      guide = build(true)

      assert Enum.map(guide.sections, & &1.id) == ["mcp", "rest", "tools", "answers", "links"]
      assert guide.title == "Acme Print — public API and MCP server"
      assert GuideMarkdown.render(guide) =~ "zzdisc_a_first"
      assert Guide.build(@origin, "en", tools(), "Acme Print") == guide
    end

    test "the llms.txt section lists REST only while MCP is off" do
      mcp(false)
      prefix = Routes.prefix_base()

      assert PublicDiscovery.llms_section(@origin) == """
             ## Public API

             - [How to connect](#{@origin}#{prefix}/mcp): REST API, no key needed
             - [OpenAPI](#{@origin}#{prefix}/api/public/v1/openapi.json)
             """
    end
  end
end
