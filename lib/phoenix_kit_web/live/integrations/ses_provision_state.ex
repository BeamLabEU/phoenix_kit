defmodule PhoenixKitWeb.Live.Integrations.SESProvisionState do
  @moduledoc """
  The state of the "Temporary admin key" way of the Amazon SES instructions on
  `Live.Settings.IntegrationForm`: the form that hands a temporary admin key to
  `PhoenixKit.AWS.IamProvisioner`, which makes the IAM user and its access key,
  the connection that keeps the key, and the deletion of the admin key afterwards.

  The assign is `:provision`:

    * `:running?` and `:stage` (`:provisioning` while AWS is asked for the user
      and the key, `:activating` while the new key is waited for and the admin key
      deleted),
    * `:attempt` - a counter in the DOM ids of the admin key fields: each run
      renders them anew, which empties them,
    * `:pending` - what the run needs after the task: the mode, the connection (its
      uuid and name), the region, the IAM user name, the checkbox and whether the admin
      key is a temporary one. Fixed when the run starts, because the page may show
      another connection by the time the tasks answer. None of it is secret,
    * `:outcome` - what the page says about the last run (see `view/4`),
    * `:copy` - a `PhoenixKit.AWS.IssuedKey`, only when the new key could not be
      saved: the one place a secret is rendered. The next event of the page clears it.

  ## Where the secrets are

  The admin secret comes off the form in `start/2`, which turns the params into a
  `PhoenixKit.AWS.AdminCredentials` on its first line and passes only that struct
  into the task. The task returns it with the `PhoenixKit.AWS.IssuedKey` it made,
  and `provisioned/2` hands both to the second task (`finish/3`) through its
  closure. So they are never in an assign: they live in the two task processes and
  in the one `handle_async` turn between them, and every message that carries
  them holds structs whose `Inspect` prints the key ID only. The second task
  reads no assign: it takes the admin credentials from the closure because
  the only other place they could come from is the socket, which must not
  hold them. After it ends nothing holds them but the garbage collector.

  What this cannot cover: if the LiveView process itself crashes while it handles
  the `provision_ses` event, the crash report prints the event's params, the admin
  secret included (they are plain strings in the channel message). That is why
  `start/2` does nothing that can fail (and answers an exception it did not expect
  with a stopped run, not a crash) and `handle_event/3` is a thin clause. The
  param names carry `password`, which Phoenix's default parameter filter covers.
  """

  require Logger

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, push_patch: 2, start_async: 3]

  alias PhoenixKit.Activity
  alias PhoenixKit.AWS.AdminCredentials
  alias PhoenixKit.AWS.IamProvisioner
  alias PhoenixKit.AWS.IssuedKey
  alias PhoenixKit.AWS.Region
  alias PhoenixKit.AWS.SESRegions
  alias PhoenixKit.AWS.SetupScript
  alias PhoenixKit.Integrations
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Actor
  alias PhoenixKitWeb.Live.Integrations.SESRegionCheckState
  alias PhoenixKitWeb.Live.Integrations.SESSetupScriptState

  @type socket :: Phoenix.LiveView.Socket.t()

  @max_name 200
  @doc """
  Starts the state, and the hook that clears the one-time copy box on the next
  event. For `mount/3`, and only there: a hook can be attached once, and the state
  must not be reset by `handle_params/3`, which runs again when Create moves the
  page to the saved connection.
  """
  @spec attach(socket()) :: socket()
  def attach(socket) do
    socket
    |> assign(:provision, idle())
    |> attach_hook(:ses_provision_copy, :handle_event, &clear_copy_on_event/3)
  end

  defp idle do
    %{running?: false, stage: nil, attempt: 0, pending: nil, outcome: nil, copy: nil}
  end

  @doc """
  The reader went back to the list of providers: what the last run said belongs to
  the form they left. A run that is going is not touched (its answer still comes).
  """
  @spec reset(socket()) :: socket()
  def reset(%{assigns: %{provision: %{running?: false}}} = socket),
    do: put(socket, outcome: nil, copy: nil, pending: nil)

  def reset(socket), do: socket

  defp clear_copy_on_event(_event, _params, %{assigns: %{provision: %{copy: nil}}} = socket),
    do: {:cont, socket}

  defp clear_copy_on_event(_event, _params, %{assigns: %{provision: provision}} = socket),
    do: {:cont, assign(socket, :provision, %{provision | copy: nil})}

  defp clear_copy_on_event(_event, _params, socket), do: {:cont, socket}

  @doc "Whether a run is going: the connection form refuses to save then."
  @spec running?(socket()) :: boolean()
  def running?(%{assigns: %{provision: %{running?: true}}}), do: true
  def running?(_socket), do: false

  # --- the form -----------------------------------------------------------------

  @doc """
  The provision form was submitted with `params`. The first line turns them into
  the credentials; the rest only checks what the page knows (a run is not going,
  the form is complete, the region and the names are allowed) and starts the task,
  or says what is wrong. Nothing here can fail or touch AWS.
  """
  @spec start(socket(), map()) :: socket()
  def start(socket, params) do
    admin = AdminCredentials.from_params(params)
    start_safely(socket, params, admin)
  end

  # Whatever goes wrong here must not take the LiveView down: its crash report
  # prints the event's params, the admin secret in them. Only the exception's
  # module is logged, and the page says the run stopped.
  defp start_safely(socket, params, admin) do
    start(socket, params, admin)
  rescue
    error ->
      Logger.warning("SES provisioning could not start: #{inspect(error.__struct__)}")
      put(socket, outcome: {:error, :stopped}, pending: nil, copy: nil)
  catch
    _kind, _reason ->
      Logger.warning("SES provisioning could not start")
      put(socket, outcome: {:error, :stopped}, pending: nil, copy: nil)
  end

  defp start(%{assigns: %{provision: %{running?: true}}} = socket, _params, _admin), do: socket

  defp start(socket, params, admin) do
    with :ok <- check_admin(admin),
         {:ok, region} <- check_region(socket.assigns.aws_region),
         {:ok, typed_user} <- check_user_name(socket, params),
         {:ok, name} <- check_name(socket, params) do
      # One IAM user per connection: a name nobody chose is made from the name the
      # connection gets, which on a new form is this form's own field. Two
      # connections sharing a user would overwrite each other's policy.
      user_name =
        if typed_user == :proposed,
          do: SESSetupScriptState.default_user_name(name),
          else: typed_user

      case check_user_name_free(socket, user_name) do
        :ok ->
          # What the run needs later, fixed now: the page may move to another
          # connection while AWS is asked (`uuid` is the saved connection, nil for a new one).
          pending = %{
            mode: if(socket.assigns.name == nil, do: :new, else: :edit),
            uuid: socket.assigns[:uuid],
            name: name,
            region: region,
            user_name: user_name,
            delete_admin_key?: params["delete_admin_key"] == "true",
            admin_temporary?: AdminCredentials.temporary?(admin)
          }

          run(socket, admin, pending)

        {:error, code} ->
          put(socket, outcome: {:error, code}, copy: nil)
      end
    else
      {:error, code} -> put(socket, outcome: {:error, code}, copy: nil)
    end
  end

  # The user a run targets must not be the one another Amazon SES connection's
  # name derives — two connections sharing a user would overwrite each other's
  # policy (the derivation is deterministic, so the offered default name of a
  # second connection would collide with the first one's user). The connection
  # being edited keeps its own user. A typed name that collides is refused too.
  defp check_user_name_free(socket, user_name) do
    taken? =
      Integrations.list_connections("aws_ses", owner: :system)
      |> Enum.any?(fn connection ->
        connection.uuid != socket.assigns[:uuid] and
          SESSetupScriptState.default_user_name(connection.name) == user_name
      end)

    if taken?, do: {:error, :user_name_taken}, else: :ok
  end

  defp run(socket, admin, pending) do
    opts = [region: pending.region, user_name: pending.user_name]
    provision = socket.assigns.provision
    page = self()

    socket
    |> assign(:provision, %{
      provision
      | running?: true,
        stage: :provisioning,
        attempt: provision.attempt + 1,
        pending: pending,
        outcome: nil,
        copy: nil
    })
    |> start_async(:provision_ses, fn -> provision_task(admin, opts, pending, page) end)
  end

  # The task returns the admin credentials with the key: see the moduledoc.
  #
  # It traps exits. `start_async` links the task to the page, so a closed tab, a
  # reconnect or a crash of the page would kill it with AWS possibly having made the
  # key already, and the admin key (which can do anything in the account) would stay
  # active. Trapping makes that signal a message: the task finishes its calls, and
  # if the page is gone by then it deletes the key it made, and the admin key if the
  # run was to, with nobody to tell. The same when the run fails after AWS took the
  # admin key: the page would have said to delete it. Every call is a single try or
  # two with a timeout (up to 15 s each), so this ends in a few minutes at worst.
  # (A page that dies in the instant between the check and the answer reaching it
  # is not covered: the key is lost, see the guide.)
  defp provision_task(admin, opts, pending, page) do
    Process.flag(:trap_exit, true)

    case IamProvisioner.provision(admin, opts) do
      {:ok, provisioned} ->
        if page_gone?(page) do
          abandon(admin, provisioned, pending)
          {:error, :stopped}
        else
          {:ok, provisioned, admin}
        end

      {:error, code} = error ->
        if admin_key_active?(code) and page_gone?(page), do: delete(admin, pending)
        error
    end
  end

  # The errors after which AWS accepted the admin key and the site did not touch it
  # (the page then says "delete it now"). A key AWS refuses is not an active key,
  # and a root key is never deleted by the site.
  defp admin_key_active?(code),
    do:
      code in [:foreign_user, :two_keys, :unreachable] or match?({:access_denied, _}, code) or
        match?({:aws_error, _}, code)

  defp page_gone?(page) do
    receive do
      {:EXIT, ^page, _reason} -> true
    after
      0 -> not Process.alive?(page)
    end
  end

  # Nobody holds the new secret: the key is deleted, then the admin key as the run
  # was to. Neither answer is read: there is nobody to show it to.
  defp abandon(admin, provisioned, pending) do
    _ = IamProvisioner.delete_issued_key(admin, provisioned.key, provisioned.user_name)
    _ = delete(admin, pending)
    :ok
  end

  defp check_admin(admin),
    do: if(AdminCredentials.valid?(admin), do: :ok, else: {:error, :missing_admin_key})

  # A GovCloud or China region is another partition: its keys are not the
  # commercial ones this tool asks IAM about. Said by the region itself, not by
  # the list, which a host may extend (`config :phoenix_kit, :ses_extra_regions`).
  defp check_region(region) do
    cond do
      not Region.valid?(region) -> {:error, :region_required}
      not Region.commercial?(region) -> {:error, :unsupported_region}
      not SESRegions.known?(region) -> {:error, :unsupported_region}
      true -> {:ok, region}
    end
  end

  # Blank, or the page's own proposal left as it was, is `:proposed`: the name is
  # then made from the connection's name (see `start/3`). A typed one that is not
  # allowed is refused, so the user made is the one that was asked for.
  defp check_user_name(socket, params) do
    typed = text(params["user_name"])

    cond do
      typed == "" -> {:ok, :proposed}
      untouched_proposal?(socket, typed) -> {:ok, :proposed}
      SetupScript.valid_user_name?(typed) -> {:ok, typed}
      true -> {:error, :invalid_user_name}
    end
  end

  # The input comes prefilled with the proposal. It counts as the person's own
  # only when they typed a name for the script, or changed what was offered.
  defp untouched_proposal?(%{assigns: assigns}, typed) do
    text(assigns[:ses_user_name]) == "" and
      typed ==
        proposed_user_name(assigns.name, typed_connection_name(assigns), provider_name(assigns))
  end

  defp typed_connection_name(assigns),
    do:
      SESSetupScriptState.connection_name(nil, assigns[:new_name], assigns[:ses_connection_name])

  defp provider_name(%{provider: %{name: name}}), do: name
  defp provider_name(_assigns), do: nil

  # The name a new connection is offered: the one typed so far in either form,
  # else the provider's.
  defp offered_connection_name(typed_name, provider_name),
    do: Enum.find([typed_name, provider_name], &(text(&1) != "")) || ""

  defp proposed_user_name(name, typed_name, provider_name) do
    SESSetupScriptState.default_user_name(
      if(is_binary(name), do: name, else: offered_connection_name(typed_name, provider_name))
    )
  end

  # A saved connection keeps its name; a new one is named in the form.
  defp check_name(%{assigns: %{name: name}}, _params) when is_binary(name), do: {:ok, name}

  defp check_name(_socket, params) do
    case text(params["connection_name"]) do
      "" -> {:error, :empty_name}
      name -> {:ok, String.slice(name, 0, @max_name)}
    end
  end

  # --- after the first task ---------------------------------------------------------

  @doc "Takes the result of the `:provision_ses` task."
  @spec provisioned(socket(), {:ok, term()} | {:exit, term()}) :: socket()
  def provisioned(socket, {:ok, {:ok, provisioned, %AdminCredentials{} = admin}}),
    do: save(socket, provisioned, admin)

  def provisioned(socket, {:ok, {:error, code}}), do: failed(socket, code)

  # An exit's reason is not read: it could carry what the task held.
  def provisioned(socket, _crashed), do: failed(socket, :stopped)

  defp failed(socket, code), do: put(socket, running?: false, stage: nil, outcome: {:error, code})

  # The key is saved straight away, in this turn, so a closed tab cannot lose a
  # secret AWS will never show again. Not through the form's `apply_save_outcome/2`:
  # it would test the connection at once, before the key works, and record
  # "error" on a new connection.
  defp save(socket, provisioned, admin) do
    %{key: key, user_name: user_name} = provisioned
    pending = socket.assigns.provision.pending

    case persist(socket, key, pending) do
      {:ok, socket, uuid} ->
        pending = Map.merge(pending, %{uuid: uuid, admin_user: provisioned.admin_user})

        socket
        |> put(stage: :activating, pending: pending)
        |> log(provisioned, true)
        |> start_async(:activate_ses, fn -> finish(admin, key, pending) end)

      :error ->
        socket
        |> log(provisioned, false)
        |> put(
          running?: false,
          stage: nil,
          copy: key,
          outcome: {:save_failed, %{user_name: user_name, admin_user: provisioned.admin_user}}
        )
    end
  end

  # A new connection is made and, if the page still shows a new form, the page moves
  # to it. A saved one is the one the run started on, wherever the page is now.
  defp persist(socket, key, %{mode: :new} = pending) do
    attrs = IssuedKey.to_connection_attrs(key, pending.region)

    case Integrations.add_configured_connection(
           "aws_ses",
           pending.name,
           attrs,
           Actor.uuid(socket),
           owner: :system
         ) do
      {:ok, %{uuid: uuid, data: data}} ->
        {:ok, show_new(socket, pending.name, uuid, data), uuid}

      {:error, _reason} ->
        :error
    end
  rescue
    _error -> :error
  catch
    _kind, _reason -> :error
  end

  # Only the three attributes of the key: the connection's other fields stay.
  defp persist(socket, key, %{mode: :edit} = pending) do
    attrs = IssuedKey.to_connection_attrs(key, pending.region)

    case Integrations.update_connection(pending.uuid, pending.name, attrs, Actor.uuid(socket)) do
      {:ok, data} ->
        {:ok, show_saved(socket, pending.uuid, data), pending.uuid}

      {:error, _reason} ->
        :error
    end
  rescue
    _error -> :error
  catch
    _kind, _reason -> :error
  end

  # The page moves to the new connection only while it still shows the Amazon
  # SES new form: the operator may have gone back to the picker or chosen
  # another provider while AWS was asked, and the run's answer must not rip
  # them out of the form they are typing in (the connection is still created).
  defp show_new(%{assigns: %{name: nil, selected_provider: "aws_ses"}} = socket, name, uuid, data) do
    socket
    |> assign(:name, name)
    |> assign(:uuid, uuid)
    |> assign(:data, data)
    |> assign(:error, nil)
    |> assign(:form_values, %{})
    |> SESRegionCheckState.credentials_saved()
    |> push_patch(to: Routes.path("/admin/settings/integrations/#{uuid}"))
  end

  defp show_new(socket, _name, _uuid, _data), do: socket

  defp show_saved(%{assigns: %{uuid: uuid}} = socket, uuid, data) do
    socket
    |> assign(:data, data)
    |> assign(:error, nil)
    |> assign(:form_values, %{})
    |> SESRegionCheckState.credentials_saved()
  end

  defp show_saved(socket, _uuid, _data), do: socket

  # The second task: deletes the admin key (if asked) with the key itself, then
  # waits until AWS knows the new key. Both steps are total, and both take a bounded
  # time. The deletion comes first: the connection is saved and nothing in the wait
  # needs the admin key, so it does not stay active through up to a minute of it (a
  # deploy or a restart in that wait would have left it active with nobody told).
  #
  # It traps exits. `start_async` links the task to the LiveView, so a closed tab, a
  # reconnect or a crash of the page would kill it in the wait, and the admin key
  # (which can do anything in the account) would stay active with nobody told. Trapping
  # makes the signal a message nobody reads: the task finishes its few seconds of
  # work, deletes the key and ends. (The first task does the same: `provision_task/4`.)
  @doc false
  @spec finish(AdminCredentials.t(), IssuedKey.t(), map()) :: %{ready?: boolean(), admin: atom()}
  def finish(%AdminCredentials{} = admin, %IssuedKey{} = key, pending) do
    Process.flag(:trap_exit, true)
    deleted = delete(admin, pending)
    ready = IamProvisioner.await_key(IssuedKey.to_key_pair(key), pending.region)

    %{ready?: ready == :ready, admin: deleted}
  end

  # A temporary (ASIA) key expires on its own and cannot be deleted: not tried.
  defp delete(_admin, %{admin_temporary?: true}), do: :temporary
  defp delete(_admin, %{delete_admin_key?: false}), do: :kept

  defp delete(admin, %{delete_admin_key?: true}) do
    case IamProvisioner.delete_admin_key(admin) do
      :ok -> :deleted
      {:error, :admin_key_not_deleted} -> :delete_failed
    end
  end

  @doc "Takes the result of the `:activate_ses` task: the connection is saved, the page says how it ended."
  @spec activated(socket(), {:ok, term()} | {:exit, term()}) :: socket()
  def activated(socket, {:ok, %{ready?: ready?, admin: admin}}),
    do: done(socket, %{ready?: ready?, admin: admin})

  # The admin key's fate is not known: it is not claimed deleted.
  def activated(socket, _crashed), do: done(socket, %{ready?: false, admin: :unknown})

  defp done(socket, result) do
    pending = socket.assigns.provision.pending

    details =
      Map.merge(result, %{user_name: pending.user_name, admin_user: pending[:admin_user]})

    socket = put(socket, running?: false, stage: nil, outcome: {:done, details})

    if result.ready? and testable?(socket, pending) do
      # The normal connection check, now that the key works.
      send(self(), :do_test_connection)

      socket
      |> assign(:testing, true)
      |> assign(:success, nil)
    else
      socket
    end
  end

  # The check runs on the connection the page shows, and only if it is the one
  # the run saved: the page may have moved on (Back, another connection) during the wait.
  defp testable?(socket, %{uuid: uuid}) when is_binary(uuid), do: socket.assigns[:uuid] == uuid
  defp testable?(_socket, _pending), do: false

  # --- activity log --------------------------------------------------------------------

  # The key ID only: the secret is never in the log.
  defp log(socket, provisioned, saved?) do
    %{key: key, user_name: user_name, user_created?: created?} = provisioned
    verb = if created?, do: "created", else: "reused"

    Activity.log(
      "integrations",
      "integration.ses_key_issued",
      Actor.opts(socket) ++
        [
          resource_type: "integration",
          resource_uuid: socket.assigns.provision.pending.uuid,
          metadata: %{
            "provider" => "aws_ses",
            "connection" => socket.assigns.provision.pending.name,
            "description" =>
              "IAM user #{user_name} #{verb}, access key #{key.access_key_id} created",
            "iam_user" => user_name,
            "iam_user_created" => created?,
            "access_key_id" => key.access_key_id,
            "saved" => saved?
          }
        ]
    )

    socket
  end

  # --- the page ------------------------------------------------------------------------

  @doc """
  What the component renders: the state, with what the page knows around it: whether
  the connection is saved (`edit?`), the saved key's ID and the provider's name (the
  connection name offered in a new form) and the name typed so far for a new
  connection (`typed_name`, in the connection form or in this one).

  `user_name_default` is the IAM user name proposed here: made from the saved name,
  or from the name the new connection is offered. `start/2` makes the same name
  from the connection name that is actually submitted.
  """
  @spec view(map(), String.t() | nil, String.t() | nil, String.t() | nil, String.t() | nil) ::
          map()
  def view(provision, name, saved_key_id, provider_name, typed_name \\ nil) do
    Map.merge(provision, %{
      edit?: is_binary(name),
      saved_key_id: saved_key_id,
      default_connection_name: offered_connection_name(typed_name, provider_name),
      user_name_default: proposed_user_name(name, typed_name, provider_name)
    })
  end

  defp put(socket, changes),
    do: assign(socket, :provision, Enum.into(changes, socket.assigns.provision))

  defp text(value) when is_binary(value), do: String.trim(value)
  defp text(_value), do: ""
end
