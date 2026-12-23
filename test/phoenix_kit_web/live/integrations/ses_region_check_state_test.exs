defmodule PhoenixKitWeb.Live.Integrations.SESRegionCheckStateTest do
  use ExUnit.Case, async: true

  alias PhoenixKit.AWS.KeyPair
  alias PhoenixKitWeb.Live.Integrations.SESRegionCheckState

  @saved %{"access_key" => "AKIASAVEDSAVEDSAVED12", "secret_key" => "saved-secret"}

  describe "key_pair/2" do
    test "the typed pair is used as typed, trimmed" do
      assert {:ok, %KeyPair{access_key_id: "AKIATYPED", secret_access_key: "typed"}} =
               SESRegionCheckState.key_pair(
                 %{"access_key" => " AKIATYPED ", "secret_key" => " typed "},
                 %{}
               )
    end

    test "a typed secret wins over the saved one" do
      assert {:ok, %KeyPair{secret_access_key: "typed"}} =
               SESRegionCheckState.key_pair(
                 %{"access_key" => "AKIASAVEDSAVEDSAVED12", "secret_key" => "typed"},
                 @saved
               )
    end

    test "a blank secret is the saved one for the saved key ID, and only for it" do
      assert {:ok,
              %KeyPair{access_key_id: "AKIASAVEDSAVEDSAVED12", secret_access_key: "saved-secret"}} =
               SESRegionCheckState.key_pair(
                 %{"access_key" => "AKIASAVEDSAVEDSAVED12", "secret_key" => ""},
                 @saved
               )

      assert {:error, :retype_secret} =
               SESRegionCheckState.key_pair(
                 %{"access_key" => "AKIAOTHEROTHEROTHER12", "secret_key" => ""},
                 @saved
               )
    end

    test "nothing saved and nothing typed asks for what is missing" do
      assert {:error, :missing_secret} =
               SESRegionCheckState.key_pair(
                 %{"access_key" => "AKIATYPED", "secret_key" => ""},
                 %{}
               )

      assert {:error, :missing_key_id} =
               SESRegionCheckState.key_pair(%{"access_key" => "  ", "secret_key" => "x"}, @saved)

      assert {:error, :missing_key_id} = SESRegionCheckState.key_pair(%{}, %{})
    end

    test "values that are not text are blank" do
      assert {:error, :missing_key_id} =
               SESRegionCheckState.key_pair(%{"access_key" => 5, "secret_key" => ["x"]}, @saved)
    end
  end

  describe "credentials_saved/1 and finished/2" do
    defp socket(assigns),
      do: %Phoenix.LiveView.Socket{assigns: Map.merge(%{__changed__: %{}}, assigns)}

    test "a save drops the previous key's results and cooldown" do
      socket =
        socket(%{
          credentials_generation: 0,
          region_probe: %{results: [:old], error: nil, notice: nil, auto_selected: nil},
          region_probe_ready_at: 123
        })

      socket = SESRegionCheckState.credentials_saved(socket)

      assert socket.assigns.credentials_generation == 1
      assert socket.assigns.region_probe == nil
      assert socket.assigns.region_probe_ready_at == nil
    end

    test "a check that finishes after its credentials were saved is dropped" do
      socket =
        socket(%{
          credentials_generation: 1,
          region_probe_generation: 0,
          region_probing?: true,
          region_probe: nil
        })

      socket = SESRegionCheckState.finished(socket, {:ok, {:ok, []}})

      assert socket.assigns.region_probing? == false
      assert socket.assigns.region_probe == nil
    end

    test "a check that finishes on the same generation keeps its results" do
      socket =
        socket(%{
          credentials_generation: 0,
          region_probe_generation: 0,
          region_probing?: true,
          aws_region: "eu-west-1",
          region_probe: nil,
          region_probe_ready_at: nil
        })

      socket = SESRegionCheckState.finished(socket, {:ok, {:ok, []}})

      assert socket.assigns.region_probing? == false
      assert socket.assigns.region_probe.results == []
      assert is_integer(socket.assigns.region_probe_ready_at)
    end
  end
end
