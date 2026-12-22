defmodule PhoenixKit.ConsoleAgent.ProbeTest do
  # Other console tests set `:console_agent_req_options` globally: not async.
  use ExUnit.Case, async: false

  alias PhoenixKit.ConsoleAgent

  @console "https://console.example"

  defp probe(routes) do
    plug = fn conn ->
      case Map.get(routes, conn.request_path) do
        nil ->
          Plug.Conn.send_resp(conn, 404, "Not Found")

        {status, body} when is_map(body) ->
          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(status, Jason.encode!(body))

        {status, location} when is_binary(location) ->
          conn
          |> Plug.Conn.put_resp_header("location", location)
          |> Plug.Conn.send_resp(status, "")
      end
    end

    ConsoleAgent.probe_console(@console, req_options: [plug: plug])
  end

  @hello "/console/api/v1/hello"

  test "a console that speaks protocol 1 answers" do
    assert :ok =
             probe(%{
               @hello => {200, %{"console" => "phoenix_kit_console", "protocols" => [1, 2]}}
             })
  end

  test "a console that speaks only newer protocols is a mismatch" do
    assert {:error, :protocol_mismatch} =
             probe(%{@hello => {200, %{"console" => "phoenix_kit_console", "protocols" => [2]}}})
  end

  test "nothing there is no console" do
    assert {:error, :no_console} = probe(%{})
  end

  test "a JSON answer from something else is no console" do
    assert {:error, :no_console} = probe(%{@hello => {200, %{"hello" => "world"}}})
  end

  test "a console older than the hello address is recognised by its link entry point" do
    assert :ok = probe(%{"/console/link" => {302, "/phoenix_kit/admin/console/link"}})
  end

  test "a site that answers every path, or redirects /console/link elsewhere, is no console" do
    assert {:error, :no_console} =
             probe(%{
               @hello => {200, %{"page" => true}},
               "/console/link" => {302, "/users/log-in"}
             })
  end

  test "an old console behind a host that answers unknown paths with a page is still found" do
    assert :ok =
             probe(%{
               @hello => {200, %{"page" => true}},
               "/console/link" => {302, "/admin/console/link?x=1"}
             })
  end

  test "a redirect that merely mentions console, or leaves the origin, is no console" do
    for location <- [
          "/products?category=console",
          "/pricing-console",
          "https://elsewhere.example/admin/console/link",
          "/login?return_to=%2F%2Fother.example%2Fadmin%2Fconsole%2Flink",
          "/shop?category=%2Fadmin%2Fconsole%2Flink"
        ] do
      assert {:error, :no_console} =
               probe(%{"/console/link" => {302, location}})
    end
  end

  test "an old console sending a signed-out visitor to sign-in first is still found" do
    assert :ok =
             probe(%{
               "/console/link" =>
                 {302, "/users/log-in?return_to=%2Fphoenix_kit%2Fadmin%2Fconsole%2Flink%3Fs%3D1"}
             })
  end

  test "the console's host in other letter case is the same origin" do
    assert :ok =
             probe(%{
               "/console/link" =>
                 {302,
                  String.replace(@console, "console", "CONSOLE", global: false) <>
                    "/admin/console/link"}
             })
  end

  test "a site whose /console/link is a plain page is no console" do
    assert {:error, :no_console} = probe(%{"/console/link" => {200, %{"page" => true}}})
  end

  test "a console switched off says so" do
    assert {:error, :console_off} =
             probe(%{@hello => {503, %{"status" => "error", "reason" => "console_disabled"}}})
  end

  test "an address that refuses connections is no console" do
    plug = fn _conn -> raise Req.TransportError, reason: :econnrefused end
    assert {:error, :no_console} = ConsoleAgent.probe_console(@console, req_options: [plug: plug])
  end
end
