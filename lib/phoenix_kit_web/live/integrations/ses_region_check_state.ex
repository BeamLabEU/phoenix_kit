defmodule PhoenixKitWeb.Live.Integrations.SESRegionCheckState do
  @moduledoc """
  The state of the Amazon SES region select and its "Check regions" button on a
  connection form, shared by `Live.Settings.IntegrationForm` and
  `Live.Integrations.MyIntegrationForm`.

  Assigns:

    * `:aws_region` - the region the form has chosen. It starts as the saved one
      (edit) or empty (new), and only `region_changed/2` moves it, or a check
      that finds the one production region. It is the single source for what
      depends on the region: the policies shown, the links, and later the setup
      script.
    * `:region_probe` - `nil`, or the last check: `%{results: [...], error:
      nil | code, notice: nil | :cooldown, auto_selected: nil | region}`.
    * `:region_probing?` - a check is running.
    * `:credentials_generation` - raised by `credentials_saved/1` on every
      successful save, so the key and secret fieldsets (kept as typed through
      every other re-render, see `SESRegionCheck.credential_attrs/5`) become new
      elements and show the saved state.
    * `:region_probe_ready_at` - monotonic milliseconds before which no new check
      starts (30 seconds after one finished: it makes about 35 calls).

  The check uses the key typed in the form, which reaches the server only when
  the button is pressed. In an edit form a blank secret means the saved one, but
  only while the typed key ID is the saved one. The key goes into the task as a
  `PhoenixKit.AWS.KeyPair`, and nothing of it comes back: the results hold regions
  and statuses.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [start_async: 3]

  alias PhoenixKit.AWS.KeyPair
  alias PhoenixKit.AWS.Region
  alias PhoenixKit.AWS.SESRegionProbe
  alias PhoenixKitWeb.Components.Core.SESRegionCheck

  @cooldown_ms 30_000

  @type socket :: Phoenix.LiveView.Socket.t()

  @doc "Starts the state for a form whose connection holds `data` (`%{}` when new)."
  @spec init(socket(), map()) :: socket()
  def init(socket, data) do
    socket
    |> assign(:aws_region, SESRegionCheck.saved_region(data))
    |> assign(:region_probe, nil)
    |> assign(:region_probing?, false)
    |> assign(:region_probe_ready_at, nil)
    |> assign(:credentials_generation, Map.get(socket.assigns, :credentials_generation, 0))
  end

  @doc "A save succeeded: the key and secret fieldsets are rendered anew."
  @spec credentials_saved(socket()) :: socket()
  def credentials_saved(socket),
    do: assign(socket, :credentials_generation, socket.assigns.credentials_generation + 1)

  @doc """
  The region select changed. Only `aws_region` is read from `params`: the event
  carries the whole form, secret included, and nothing else of it is kept.

  A malformed region is refused and the choice stays as it was. The choice of
  the empty prompt, and of the connection's own saved region (which may be one
  the list lacks), are taken.
  """
  @spec region_changed(socket(), map()) :: socket()
  def region_changed(socket, params) do
    case Map.get(params, "aws_region") do
      "" -> assign(socket, :aws_region, "")
      region when is_binary(region) -> choose(socket, region)
      _other -> socket
    end
  end

  defp choose(socket, region) do
    region = String.trim(region)

    if Region.valid?(region) or region == SESRegionCheck.saved_region(socket.assigns.data),
      do: assign(socket, :aws_region, region),
      else: socket
  end

  @doc """
  The "Check regions" button was pressed with `params` (the form's, typed
  values included). A press while a check runs, or inside the cooldown, starts
  nothing.
  """
  @spec probe(socket(), map()) :: socket()
  def probe(socket, params) do
    cond do
      socket.assigns.region_probing? ->
        socket

      cooling_down?(socket) ->
        assign(socket, :region_probe, %{
          (socket.assigns.region_probe || empty_probe())
          | notice: :cooldown,
            error: nil,
            auto_selected: nil
        })

      true ->
        case key_pair(params, socket.assigns.data) do
          {:ok, keys} -> start(socket, keys)
          {:error, reason} -> assign(socket, :region_probe, %{empty_probe() | error: reason})
        end
    end
  end

  defp start(socket, keys) do
    socket
    |> assign(:region_probing?, true)
    |> assign(:region_probe, nil)
    |> start_async(:probe_regions, fn -> SESRegionProbe.run(keys) end)
  end

  @doc "Takes the result of the `:probe_regions` async task."
  @spec finished(socket(), {:ok, term()} | {:exit, term()}) :: socket()
  def finished(socket, {:ok, {:ok, results}}) when is_list(results) do
    {socket, auto_selected} = auto_select(socket, results)

    socket
    |> assign(:region_probing?, false)
    |> assign(:region_probe_ready_at, System.monotonic_time(:millisecond) + @cooldown_ms)
    |> assign(:region_probe, %{empty_probe() | results: results, auto_selected: auto_selected})
  end

  # A key AWS refused, or STS not answering, cost one call: no cooldown.
  def finished(socket, {:ok, {:error, reason}}), do: failed(socket, reason)
  def finished(socket, _crashed), do: failed(socket, :failed)

  defp failed(socket, reason) do
    socket
    |> assign(:region_probing?, false)
    |> assign(:region_probe, %{empty_probe() | error: reason})
  end

  # With no region chosen and exactly one production region with a verified
  # identity, that is the answer the person is looking for.
  defp auto_select(%{assigns: %{aws_region: ""}} = socket, results) do
    case for(
           %{status: :production, region: region, account: %{verified: [_ | _]}} <- results,
           do: region
         ) do
      [region] -> {assign(socket, :aws_region, region), region}
      _none_or_several -> {socket, nil}
    end
  end

  defp auto_select(socket, _results), do: {socket, nil}

  defp empty_probe, do: %{results: [], error: nil, notice: nil, auto_selected: nil}

  defp cooling_down?(%{assigns: %{region_probe_ready_at: nil}}), do: false

  defp cooling_down?(%{assigns: %{region_probe_ready_at: ready_at}}),
    do: System.monotonic_time(:millisecond) < ready_at

  @doc false
  # The typed pair. A blank secret is the saved one only for the saved key ID.
  @spec key_pair(map(), map()) ::
          {:ok, KeyPair.t()} | {:error, :missing_key_id | :missing_secret | :retype_secret}
  def key_pair(params, data) do
    id = text(params["access_key"])
    secret = text(params["secret_key"])
    saved_id = text(data["access_key"])
    saved_secret = text(data["secret_key"])

    cond do
      id == "" -> {:error, :missing_key_id}
      secret != "" -> {:ok, KeyPair.new(id, secret)}
      saved_secret != "" and id == saved_id -> {:ok, KeyPair.new(id, saved_secret)}
      saved_secret != "" -> {:error, :retype_secret}
      true -> {:error, :missing_secret}
    end
  end

  defp text(value) when is_binary(value), do: String.trim(value)
  defp text(_value), do: ""
end
