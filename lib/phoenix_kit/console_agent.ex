defmodule PhoenixKit.ConsoleAgent do
  @moduledoc """
  The site side of PhoenixKit Console: links this site to a console (phoenixkit.eu by
  default, or any site running the `phoenix_kit_console` module) and reports to it.

  Off until an admin connects a console on Settings → Console. By default a linked site
  sends a heartbeat only; everything else it shares is switched on per item, per link.

  ## Linking

  1. `start_linking/3` creates an `enrolling` link with a fresh Ed25519 key pair and a
     single-use state, bound to the admin, and returns the console URL to send them to.
  2. The admin approves on the console, which redirects back to the callback with a code.
     `complete_linking/3` checks the state against the admin and exchanges the code with a
     request signed by the site's key. The link is now `awaiting_confirmation`.
  3. The admin compares the console, organization and key fingerprint and calls
     `confirm_linking/2`: the first check-in (presenting no token) activates the link.

  ## Check-ins

  `PhoenixKit.ConsoleAgent.CheckIn` runs each check-in. The Oban worker schedules one
  job per active link, and the watchdog cron replaces lost jobs.

  ## Notices

  `notify/2` and `resolve/2` let the site's own code tell its console that something
  happened ("Shelly signed out all accounts"), for the console to tell its people:
  `PhoenixKit.ConsoleAgent.Notices`. Off for a link until a site admin turns notices on.

  A link is never deleted by the agent itself. A console that revokes the link pauses it;
  an admin forgets it (`forget/2`).
  """

  import Ecto.Query

  alias PhoenixKit.ConsoleAgent.{CheckIn, CheckInWorker, Client, Crypto, Link, Live, Notices}
  alias PhoenixKit.Integrations.Encryption
  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  require Logger

  @default_console_url "https://phoenixkit.eu"
  @linking_ttl_seconds 15 * 60
  @protocol_version 1

  @doc "The protocol version this agent speaks."
  @spec protocol_version() :: pos_integer()
  def protocol_version, do: @protocol_version

  @doc """
  The console offered by default: `config :phoenix_kit, :console_url` or
  `#{@default_console_url}`.
  """
  @spec default_console_url() :: String.t()
  def default_console_url,
    do: Application.get_env(:phoenix_kit, :console_url, @default_console_url)

  @doc """
  Tells the console that something happened on this site, in the site's words. `key`
  names the condition (`"shelly.signed_out"`); options `:level` (`:info`, `:warning` (the
  default), `:critical`), `:title` (required) and `:message`. Cheap to call on every poll:
  a repeat of what the console was last told writes nothing. See
  `PhoenixKit.ConsoleAgent.Notices`.

      PhoenixKit.ConsoleAgent.notify("shelly.signed_out",
        level: :critical,
        title: "Shelly signed out all accounts",
        message: "Boilers can't be controlled until someone signs in again on the Devices page."
      )
  """
  @spec notify(String.t(), keyword()) :: :ok | {:error, atom()}
  defdelegate notify(key, opts \\ []), to: Notices

  @doc "Says the condition `key` raised with `notify/2` is over (option `:message`)."
  @spec resolve(String.t(), keyword()) :: :ok | {:error, atom()}
  defdelegate resolve(key, opts \\ []), to: Notices

  @doc "Every link, newest first."
  @spec list_links() :: [Link.t()]
  def list_links, do: repo().all(from(l in Link, order_by: [desc: l.inserted_at]))

  @doc "A link by uuid, or nil."
  @spec get_link(String.t()) :: Link.t() | nil
  def get_link(uuid) do
    case Ecto.UUID.cast(uuid) do
      {:ok, uuid} -> repo().get(Link, uuid)
      :error -> nil
    end
  end

  @doc """
  The link the settings page shows: the newest one past enrolling, else the newest enrolling
  one. The v1 page shows one link; the table allows several.
  """
  @spec current_link() :: Link.t() | nil
  def current_link do
    links = list_links()
    Enum.find(links, &(&1.status != "enrolling")) || List.first(links)
  end

  @doc """
  The origin of a console URL typed by an admin: `https://host[:port]`, no path. Plain http
  is accepted only for `localhost`/loopback, or when `config :phoenix_kit,
  :console_allow_http` is true (development consoles).
  """
  @spec normalize_console_url(String.t()) :: {:ok, String.t()} | {:error, :invalid_url}
  def normalize_console_url(url) when is_binary(url) do
    url = String.trim(url)
    url = if String.contains?(url, "://"), do: url, else: "https://" <> url

    case URI.new(url) do
      {:ok, %URI{scheme: scheme, userinfo: nil, host: host, port: port}}
      when is_binary(scheme) and is_binary(host) and host != "" and
             (is_nil(port) or port in 1..65_535) ->
        scheme = String.downcase(scheme)
        host = String.downcase(host)

        # An IPv6 address goes back in brackets (`http://[::1]:4000`).
        url_host = if String.contains?(host, ":"), do: "[" <> host <> "]", else: host

        if scheme == "https" or (scheme == "http" and http_allowed?(host)),
          do: {:ok, origin(scheme, url_host, port)},
          else: {:error, :invalid_url}

      _ ->
        {:error, :invalid_url}
    end
  end

  def normalize_console_url(_), do: {:error, :invalid_url}

  defp http_allowed?(host),
    do:
      host in ["localhost", "127.0.0.1", "::1"] or
        Application.get_env(:phoenix_kit, :console_allow_http, false) == true

  defp origin("https", host, 443), do: "https://" <> host
  defp origin("http", host, 80), do: "http://" <> host
  defp origin(scheme, host, nil), do: scheme <> "://" <> host
  defp origin(scheme, host, port), do: "#{scheme}://#{host}:#{port}"

  @doc "This site's public origin, as it reports itself to a console."
  @spec site_url() :: String.t()
  def site_url, do: Routes.base_url()

  @doc "The URL the console sends the admin back to."
  @spec callback_url() :: String.t()
  def callback_url, do: Routes.url("/admin/settings/console/callback")

  @doc """
  Starts linking to `console_url` for the admin `user`.

  First asks the address whether a PhoenixKit Console answers there (`probe_console/2`), so
  an admin isn't sent to a page that doesn't exist; nothing is written when none does. Then
  replaces any earlier unfinished enrolment, creates the link with a new key pair, and
  returns `{:ok, link, url}`: the console page to send the admin to.

  Errors besides the address checks: `{:error, :no_console}`, `{:error, :console_off}`
  (the console module is switched off there) and `{:error, :protocol_mismatch}` (a console
  that speaks no protocol this site knows). Option `probe: false` skips the question.
  """
  @spec start_linking(String.t(), %{uuid: String.t()}, keyword()) ::
          {:ok, Link.t(), String.t()} | {:error, term()}
  def start_linking(console_url, %{uuid: user_uuid}, opts \\ []) do
    # One console at a time: a linked site forgets its link before connecting elsewhere.
    with :ok <- no_other_link(),
         {:ok, console} <- normalize_console_url(console_url),
         :ok <- maybe_probe(console, opts) do
      {public, private} = Crypto.generate_key_pair()
      state = Crypto.random_token()
      now = now()

      attrs = %{
        console_url: console,
        status: "enrolling",
        public_key: Crypto.encode(public),
        key_id: Crypto.key_id(public),
        private_key: Encryption.encrypt_value(Crypto.encode(private)),
        state_hash: Crypto.hash(state),
        state_expires_at: DateTime.add(now, @linking_ttl_seconds),
        linking_user_uuid: user_uuid,
        bound_url: Keyword.get_lazy(opts, :site_url, &site_url/0)
      }

      result =
        repo().transaction(fn ->
          repo().delete_all(from(l in Link, where: l.status == "enrolling"))
          repo().insert!(struct(Link, attrs))
        end)

      with {:ok, link} <- result do
        params = %{
          "v" => @protocol_version,
          "public_key" => link.public_key,
          "site_url" => link.bound_url,
          "name" => Keyword.get_lazy(opts, :name, &site_name/0),
          "callback" => Keyword.get_lazy(opts, :callback, &callback_url/0),
          "state" => state
        }

        {:ok, link, console <> "/console/link?" <> URI.encode_query(params)}
      end
    end
  end

  defp maybe_probe(console, opts) do
    if Keyword.get(opts, :probe, true), do: probe_console(console, opts), else: :ok
  end

  @doc """
  Whether a PhoenixKit Console answers at `console` (an origin from
  `normalize_console_url/1`) and speaks this site's protocol.

  Asks `GET <console>/console/api/v1/hello`, which answers
  `{"console": "phoenix_kit_console", "protocols": [1, …]}`. A console from before that
  address existed (its 404) is recognised by its linking entry point, `GET /console/link`,
  which redirects into its admin area; such a console speaks protocol 1.

  Returns `:ok`, `{:error, :no_console}`, `{:error, :console_off}` or
  `{:error, :protocol_mismatch}`. Never raises.
  """
  @spec probe_console(String.t(), keyword()) ::
          :ok | {:error, :no_console | :console_off | :protocol_mismatch}
  def probe_console(console, opts \\ []) do
    client_opts = Keyword.take(opts, [:req_options])

    case Client.get(console, "/console/api/v1/hello", client_opts) do
      {:ok, 200, %{"console" => "phoenix_kit_console", "protocols" => protocols}}
      when is_list(protocols) ->
        if @protocol_version in protocols, do: :ok, else: {:error, :protocol_mismatch}

      {:ok, 503, %{"reason" => "console_disabled"}} ->
        {:error, :console_off}

      # Anything else that answered (a 404, or a site that answers every path with a page
      # or a redirect): perhaps a console from before the hello address.
      {:ok, _status, _} ->
        legacy_console(console, client_opts)

      _ ->
        {:error, :no_console}
    end
  end

  # A console older than the hello address: its `/console/link` redirects into its own
  # console pages (the approval page, or sign-in on the way there).
  defp legacy_console(console, client_opts) do
    case Client.get(console, "/console/link", client_opts) do
      {:ok, status, %{"location" => location}}
      when status in [301, 302, 303, 307, 308] and is_binary(location) ->
        if console_link_page?(console, location), do: :ok, else: {:error, :no_console}

      {:ok, 503, _} ->
        {:error, :console_off}

      _ ->
        {:error, :no_console}
    end
  end

  # An old console sends `/console/link` on to its approval page, `…/console/link` under
  # the host's admin path (or to sign-in first, carrying that page as the return address):
  # on the console's own origin, the path ending in `/console/link`.
  defp console_link_page?(console, location) do
    origin = URI.parse(console)
    target = URI.merge(origin, location)

    same_origin?(origin, target) and
      (String.ends_with?(target.path || "", "/console/link") or
         return_to_console_link?(target.query))
  rescue
    _ -> false
  end

  defp same_origin?(%URI{} = a, %URI{} = b) do
    down = &(&1 && String.downcase(&1))
    down.(a.scheme) == down.(b.scheme) and down.(a.host) == down.(b.host) and a.port == b.port
  end

  # Sign-in first: the return address is a path on the same site (no host of its own).
  defp return_to_console_link?(nil), do: false

  defp return_to_console_link?(query) do
    case URI.decode_query(query) do
      %{"return_to" => "/" <> _ = path} ->
        uri = URI.parse(path)
        is_nil(uri.host) and String.ends_with?(uri.path || "", "/console/link")

      _ ->
        false
    end
  end

  defp no_other_link do
    if Enum.any?(list_links(), &(&1.status != "enrolling")),
      do: {:error, :already_linked},
      else: :ok
  end

  @doc """
  Finishes the console's redirect: checks that `state` belongs to an enrolment started by
  `user` and not expired, then exchanges `code` with the console. The link becomes
  `awaiting_confirmation`, holding the console's ids, name, organization and public key.
  """
  @spec complete_linking(String.t(), String.t(), %{uuid: String.t()}, keyword()) ::
          {:ok, Link.t()} | {:error, term()}
  def complete_linking(state, code, user, opts \\ [])

  def complete_linking(state, code, %{uuid: user_uuid}, opts)
      when is_binary(state) and is_binary(code) do
    link = repo().get_by(Link, state_hash: Crypto.hash(state), status: "enrolling")

    cond do
      is_nil(link) ->
        {:error, :unknown_state}

      link.linking_user_uuid != user_uuid ->
        {:error, :other_user}

      DateTime.compare(link.state_expires_at, now()) == :lt ->
        {:error, :expired}

      true ->
        case claim_state(link) do
          :ok -> exchange(%{link | state_hash: nil}, code, opts)
          error -> error
        end
    end
  end

  def complete_linking(_state, _code, _user, _opts), do: {:error, :unknown_state}

  # The state is single use: cleared before the exchange, by a statement only one of two
  # concurrent callbacks wins (the other gets :unknown_state). A failed exchange leaves the
  # row without a state; connecting again starts over.
  defp claim_state(link) do
    case repo().update_all(
           from(l in Link,
             where:
               l.uuid == ^link.uuid and l.state_hash == ^link.state_hash and
                 l.status == "enrolling"
           ),
           set: [state_hash: nil, updated_at: now()]
         ) do
      {1, _} -> :ok
      _ -> {:error, :unknown_state}
    end
  end

  defp exchange(link, code, opts) do
    body = %{
      "protocol_version" => @protocol_version,
      "code" => code,
      "public_key" => link.public_key,
      "site_url" => link.bound_url,
      "callback" => Keyword.get_lazy(opts, :callback, &callback_url/0)
    }

    with {:ok, private} <- private_key(link),
         {:ok, reply} <-
           Client.post(link.console_url, "/console/api/v1/link/exchange", "link_exchange", body,
             link_id: "",
             public_key: decode!(link.public_key),
             private_key: private
           ),
         {:ok, fields} <- exchange_fields(reply) do
      transition(link, [status: "awaiting_confirmation"] ++ Map.to_list(fields))
    end
  end

  defp exchange_fields(
         %{
           "status" => "ok",
           "site_id" => site_id,
           "link_id" => link_id,
           "console_public_key" => console_key
         } = reply
       )
       when is_binary(site_id) and is_binary(link_id) do
    # The ids go into request headers and the signed text: short plain tokens only.
    with true <- id_token?(site_id) and id_token?(link_id),
         {:ok, key} <- Crypto.decode_public_key(console_key) do
      {:ok,
       %{
         console_site_id: site_id,
         console_link_id: link_id,
         console_public_key: console_key,
         console_key_id: Crypto.key_id(key),
         console_name: text(reply["console_name"]),
         org_name: text(reply["org_name"])
       }}
    else
      _ -> {:error, :bad_reply}
    end
  end

  defp exchange_fields(%{"status" => "error", "reason" => reason}) when is_binary(reason),
    do: {:error, {:console_refused, String.slice(reason, 0, 64)}}

  defp exchange_fields(_), do: {:error, :bad_reply}

  defp id_token?(id), do: Regex.match?(~r/\A[A-Za-z0-9_-]{1,64}\z/, id)

  defp text(value) when is_binary(value), do: String.slice(value, 0, 200)
  defp text(_), do: nil

  @doc """
  The admin confirmed the console, organization and fingerprint: runs the first check-in,
  which activates the link on both sides, and schedules the next ones.
  """
  @spec confirm_linking(Link.t(), keyword()) :: {:ok, Link.t()} | {:error, term()}
  def confirm_linking(link, opts \\ [])

  def confirm_linking(%Link{status: "awaiting_confirmation"} = link, opts) do
    with {:ok, active} <- transition(link, status: "active", next_due_at: now()) do
      first_check_in(active, opts)
    end
  end

  def confirm_linking(%Link{}, _opts), do: {:error, :not_awaiting_confirmation}

  defp first_check_in(link, opts) do
    case CheckIn.run(link, opts) do
      {:ok, link} ->
        CheckInWorker.schedule(link)
        {:ok, link}

      {:error, reason} ->
        # Back to waiting, unless the link was already settled (a revoked link is paused,
        # or another check-in already succeeded).
        repo().update_all(
          from(l in Link,
            where: l.uuid == ^link.uuid and l.status == "active" and is_nil(l.last_success_at)
          ),
          set: [status: "awaiting_confirmation", updated_at: now()]
        )

        {:error, reason}
    end
  end

  # An open settings page or a slow exchange may have fallen behind a
  # deletion, another admin's action, or a verdict from the console.
  @doc false
  def transition(link, changes) do
    query =
      from(l in Link,
        where: l.uuid == ^link.uuid and l.status == ^link.status,
        where: coalesce(l.last_reply_status, "") == ^(link.last_reply_status || ""),
        select: l
      )

    case repo().update_all(query, set: Keyword.put(changes, :updated_at, now())) do
      {1, [updated]} -> {:ok, updated}
      {0, _} -> {:error, :gone}
    end
  end

  @doc "Stops check-ins without forgetting anything (`resume/1` starts them again)."
  @spec pause(Link.t(), String.t()) :: {:ok, Link.t()} | {:error, term()}
  def pause(link, reason \\ "paused_by_admin")

  def pause(%Link{status: "active"} = link, reason) do
    with {:ok, paused} <-
           transition(link, status: "paused", last_reply_status: Link.local_status(link, reason)) do
      Live.disconnect(link.uuid)
      {:ok, paused}
    end
  end

  # Only a link that checks in can be paused; an enrolling one is another admin's linking.
  def pause(%Link{}, _reason), do: {:error, :not_active}

  @doc "Starts check-ins again on a link paused here. A link the console revoked stays paused."
  @spec resume(Link.t()) :: {:ok, Link.t()} | {:error, term()}
  def resume(%Link{status: "paused", last_reply_status: "revoked"}), do: {:error, :revoked}

  def resume(%Link{status: "paused"} = link) do
    with {:ok, link} <- transition(link, status: "active", next_due_at: now(), failures: 0) do
      CheckInWorker.schedule(link)
      {:ok, link}
    end
  end

  def resume(%Link{}), do: {:error, :not_paused}

  @doc """
  Forgets a link: tells the console (best effort, signed) and deletes the row with its key.
  The console marks the site unlinked; if it can't be told, it sees the check-ins stop.

  The notice carries the link's chain tokens as the row held them when it was deleted
  (`"presented"`, `"next"`, the same pair a check-in sends), so the console can tell this
  installation from a copy of its database: a copy presents a token the console has moved
  past, and its notice is refused. Check-ins advertise this with the `unlink_token`
  capability.
  """
  @spec forget(Link.t(), keyword()) :: :ok
  def forget(%Link{} = link, opts \\ []) do
    # The deleted row, not the caller's struct: a check-in may have moved the tokens on
    # since the caller read it.
    {_count, deleted} =
      repo().delete_all(from(l in Link, where: l.uuid == ^link.uuid, select: l))

    Live.disconnect(link.uuid)

    case deleted do
      [%Link{status: status, console_link_id: id} = row]
      when status in ["active", "paused"] and not is_nil(id) ->
        _ = notify_unlink(row, opts)

      _ ->
        :ok
    end

    :ok
  end

  @doc false
  # The signed body of an unlink notice. Wire format shared with phoenix_kit_console's
  # `CheckIns.unlink/2`.
  @spec unlink_body(Link.t()) :: map()
  def unlink_body(%Link{} = link) do
    %{
      "protocol_version" => @protocol_version,
      "presented" => link.chain_current || "",
      "next" => link.chain_next
    }
  end

  defp notify_unlink(link, opts) do
    with {:ok, private} <- private_key(link) do
      Client.post(
        link.console_url,
        "/console/api/v1/unlink",
        "unlink",
        unlink_body(link),
        Keyword.merge(opts,
          link_id: link.console_link_id,
          public_key: decode!(link.public_key),
          private_key: private
        )
      )
    end
  rescue
    e ->
      Logger.warning("PhoenixKit.ConsoleAgent: unlink notice failed: #{inspect(e.__struct__)}")
      {:error, :failed}
  end

  @doc """
  The link's private key. `{:error, :key_unreadable}` when it can't be decrypted: the
  encryption key changed, or this database came from another environment.
  """
  @spec private_key(Link.t()) :: {:ok, binary()} | {:error, :key_unreadable}
  def private_key(%Link{private_key: stored}) do
    with {:ok, encoded} when is_binary(encoded) <- Encryption.decrypt_value(stored),
         {:ok, key} when byte_size(key) == 32 <- Crypto.decode(encoded) do
      {:ok, key}
    else
      _ -> {:error, :key_unreadable}
    end
  end

  @doc "The fingerprint of this site's key on a link."
  @spec fingerprint(Link.t()) :: String.t() | nil
  def fingerprint(%Link{public_key: key}), do: key_fingerprint(key)

  @doc "The fingerprint of the console's key on a link."
  @spec console_fingerprint(Link.t()) :: String.t() | nil
  def console_fingerprint(%Link{console_public_key: key}), do: key_fingerprint(key)

  defp key_fingerprint(key) do
    case Crypto.decode_public_key(key) do
      {:ok, key} -> Crypto.fingerprint(key)
      :error -> nil
    end
  end

  @doc """
  The URL the site currently believes it lives at differs from the one it was linked with
  (`bound_url`). Shown on the settings page; check-ins keep reporting `bound_url`.
  """
  @spec moved?(Link.t()) :: boolean()
  def moved?(%Link{bound_url: bound}), do: bound != site_url()

  @doc "The site's name as reported to a console: the project title."
  @spec site_name() :: String.t()
  def site_name do
    Settings.get_project_title()
  rescue
    _ -> "PhoenixKit site"
  end

  @doc false
  def decode!(encoded) do
    {:ok, bin} = Crypto.decode(encoded)
    bin
  end

  @doc false
  def repo, do: RepoHelper.repo()

  @doc false
  def now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
