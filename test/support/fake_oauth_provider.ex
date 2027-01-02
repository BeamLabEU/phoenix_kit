defmodule PhoenixKit.Test.FakeOAuthProvider do
  @moduledoc """
  Google, GitHub and Facebook behind the HTTP adapter of the `oauth2` library, so the real
  Ueberauth strategies run and nothing reaches the network.

  The fake sits below the strategies on purpose: they keep their own endpoint URLs, so nothing of
  the test lives in `config :ueberauth` and a reload of that configuration cannot point them back
  at the network.

  What the provider knows about a person is a map (`person/2`); `serve/2` installs it for the
  calling process, and every request made is sent to that process as
  `{:provider_request, %Tesla.Env{}}`. A request nobody expects raises.

  Install the adapter once per test with `install/0` from an `async: false` test.
  """

  @behaviour Tesla.Adapter

  @providers [:google, :github, :facebook]

  @doc "The authorize endpoint each strategy sends the browser to."
  def authorize_url(:google), do: "https://accounts.google.com/o/oauth2/v2/auth"
  def authorize_url(:github), do: "https://github.com/login/oauth/authorize"
  def authorize_url(:facebook), do: "https://www.facebook.com/dialog/oauth"

  @doc "Puts the fake in front of `oauth2` until the test ends."
  def install do
    previous = Application.fetch_env(:oauth2, :adapter)
    Application.put_env(:oauth2, :adapter, __MODULE__)

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, adapter} -> Application.put_env(:oauth2, :adapter, adapter)
        :error -> Application.delete_env(:oauth2, :adapter)
      end
    end)
  end

  @doc """
  A person at the provider. `:email` may be `nil`; `:verified` is what the provider says about
  the address.
  """
  def person(provider, overrides \\ %{}) when provider in @providers do
    n = System.unique_integer([:positive])

    Map.merge(
      %{
        provider: provider,
        # GitHub's `id` is a number in its JSON, the other two send strings.
        uid: if(provider == :github, do: n, else: "uid-#{n}"),
        email: "sso_#{n}@example.com",
        verified: true,
        first_name: "Ada",
        last_name: "Lovelace",
        picture: "https://pictures.example.com/#{n}.png",
        access_token: "access-#{n}",
        refresh_token: "refresh-#{n}"
      },
      overrides
    )
  end

  @doc """
  Makes the provider of `person` answer for them. `overrides` replaces a whole answer:
  `token: {status, body}` for the code exchange, `user: {status, body}` for the profile,
  `emails: {status, body}` for GitHub's list of addresses.
  """
  def serve(person, overrides \\ []) do
    Process.put(__MODULE__, {person, Map.new(overrides)})
    :ok
  end

  @doc "The body of the code exchange."
  def token_body(%{provider: :google} = person) do
    %{
      "access_token" => person.access_token,
      "refresh_token" => person.refresh_token,
      "expires_in" => 3600,
      "token_type" => "Bearer",
      "scope" => "email"
    }
  end

  def token_body(%{provider: :github} = person) do
    %{"access_token" => person.access_token, "token_type" => "bearer", "scope" => "user:email"}
  end

  def token_body(%{provider: :facebook} = person) do
    %{"access_token" => person.access_token, "token_type" => "bearer", "expires_in" => 5_184_000}
  end

  @doc "The profile as the provider's user endpoint returns it (GitHub: without `emails`)."
  def profile(%{provider: :google} = person) do
    drop_nil(%{
      "sub" => person.uid,
      "email" => person.email,
      "email_verified" => person.email && person.verified,
      "given_name" => person.first_name,
      "family_name" => person.last_name,
      "name" => "#{person.first_name} #{person.last_name}",
      "picture" => person.picture
    })
  end

  def profile(%{provider: :github} = person) do
    %{
      "id" => person.uid,
      "login" => "ada#{person.uid}",
      "name" => "#{person.first_name} #{person.last_name}",
      "email" => nil,
      "avatar_url" => person.picture
    }
  end

  def profile(%{provider: :facebook} = person) do
    drop_nil(%{
      "id" => person.uid,
      "email" => person.email,
      "verified" => person.verified,
      "first_name" => person.first_name,
      "last_name" => person.last_name,
      "name" => "#{person.first_name} #{person.last_name}",
      "picture" => %{"data" => %{"url" => person.picture}}
    })
  end

  @doc "GitHub's `/user/emails` for `person`."
  def emails(%{email: nil}), do: []

  def emails(person),
    do: [%{"email" => person.email, "primary" => true, "verified" => person.verified}]

  @impl Tesla.Adapter
  def call(%Tesla.Env{} = env, _opts) do
    send(self(), {:provider_request, env})

    case Process.get(__MODULE__) do
      {person, overrides} -> respond(env, person, overrides)
      nil -> raise "no fake provider is serving, asked for #{env.method} #{env.url}"
    end
  end

  defp respond(env, person, overrides) do
    %URI{host: host, path: path, query: query} = URI.parse(env.url)

    case {person.provider, env.method, host, path} do
      {:google, :post, "www.googleapis.com", "/oauth2/v4/token"} ->
        answer(env, Map.get(overrides, :token, {200, token_body(person)}))

      {:google, :get, "www.googleapis.com", "/oauth2/v3/userinfo"} ->
        answer(env, Map.get(overrides, :user, {200, profile(person)}))

      {:github, :post, "github.com", "/login/oauth/access_token"} ->
        answer(env, Map.get(overrides, :token, {200, token_body(person)}))

      {:github, :get, "api.github.com", "/user"} ->
        answer(env, Map.get(overrides, :user, {200, profile(person)}))

      {:github, :get, "api.github.com", "/user/emails"} ->
        answer(env, Map.get(overrides, :emails, {200, emails(person)}))

      {:facebook, :post, "graph.facebook.com", "/oauth/access_token"} ->
        answer(env, Map.get(overrides, :token, {200, token_body(person)}))

      {:facebook, :get, "graph.facebook.com", "/me"} ->
        # The Graph API returns only the fields asked for.
        fields = requested_fields(env, query)
        answer(env, Map.get(overrides, :user, {200, Map.take(profile(person), fields)}))

      _ ->
        raise "unexpected request to the provider: #{env.method} #{env.url}"
    end
  end

  defp requested_fields(env, query) do
    params = Map.merge(URI.decode_query(query || ""), Map.new(env.query || []))

    params
    |> Map.get("fields", "")
    |> String.split(",")
    |> Enum.map(&(&1 |> String.split(".") |> hd()))
  end

  defp answer(env, {status, body}) do
    {:ok,
     %{
       env
       | status: status,
         headers: [{"content-type", "application/json"}],
         body: Jason.encode!(body)
     }}
  end

  defp drop_nil(map), do: Map.reject(map, fn {_key, value} -> is_nil(value) end)
end
