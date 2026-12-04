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
    * `:pending` - what the run needs after the task: the mode, the connection
      name, the region, the IAM user name and the checkbox. None of it is secret,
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
      put(socket, outcome: {:error, :stopped})
  catch
    _kind, _reason ->
      Logger.warning("SES provisioning could not start")
      put(socket, outcome: {:error, :stopped})
  end

  defp start(%{assigns: %{provision: %{running?: true}}} = socket, _params, _admin), do: socket

  defp start(socket, params, admin) do
    with :ok <- check_admin(admin),
         {:ok, region} <- check_region(socket.assigns.aws_region),
         {:ok, user_name} <- check_user_name(socket, params),
         {:ok, name} <- check_name(socket, params) do
      pending = %{
        mode: if(socket.assigns.name == nil, do: :new, else: :edit),
        name: name,
        region: region,
        user_name: user_name,
        delete_admin_key?: params["delete_admin_key"] == "true"
      }

      run(socket, admin, pending)
    else
      {:error, code} -> put(socket, outcome: {:error, code}, copy: nil)
    end
  end

  defp run(socket, admin, pending) do
    opts = [region: pending.region, user_name: pending.user_name]
    provision = socket.assigns.provision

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
    |> start_async(:provision_ses, fn -> provision_task(admin, opts) end)
  end

  # The task returns the admin credentials with the key: see the moduledoc.
  defp provision_task(admin, opts) do
    case IamProvisioner.provision(admin, opts) do
      {:ok, provisioned} -> {:ok, provisioned, admin}
      {:error, _code} = error -> error
    end
  end

  defp check_admin(admin),
    do: if(AdminCredentials.valid?(admin), do: :ok, else: {:error, :missing_admin_key})

  defp check_region(region),
    do: if(Region.valid?(region), do: {:ok, region}, else: {:error, :region_required})

  # Blank is the proposed name; a typed one that is not allowed is refused, so the
  # user made is the one that was asked for.
  defp check_user_name(socket, params) do
    typed = text(params["user_name"])

    cond do
      typed == "" -> {:ok, default_user_name(socket)}
      SetupScript.valid_user_name?(typed) -> {:ok, typed}
      true -> {:error, :invalid_user_name}
    end
  end

  defp default_user_name(%{assigns: assigns}) do
    assigns.name
    |> SESSetupScriptState.connection_name(assigns.new_name, assigns[:ses_connection_name])
    |> SESSetupScriptState.default_user_name()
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
      {:ok, socket} ->
        socket
        |> log(provisioned, true)
        |> put(stage: :activating, pending: Map.put(pending, :admin_user, provisioned.admin_user))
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
        {:ok,
         socket
         |> assign(:name, pending.name)
         |> assign(:uuid, uuid)
         |> assign(:data, data)
         |> assign(:error, nil)
         |> assign(:form_values, %{})
         |> SESRegionCheckState.credentials_saved()
         |> push_patch(to: Routes.path("/admin/settings/integrations/#{uuid}"))}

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

    case Integrations.update_connection(
           socket.assigns.uuid,
           socket.assigns.name,
           attrs,
           Actor.uuid(socket)
         ) do
      {:ok, data} ->
        {:ok,
         socket
         |> assign(:data, data)
         |> assign(:error, nil)
         |> assign(:form_values, %{})
         |> SESRegionCheckState.credentials_saved()}

      {:error, _reason} ->
        :error
    end
  rescue
    _error -> :error
  catch
    _kind, _reason -> :error
  end

  # The second task: waits until AWS knows the new key, then deletes the admin key
  # (if asked) with the key itself. Both steps are total.
  @doc false
  @spec finish(AdminCredentials.t(), IssuedKey.t(), map()) :: %{ready?: boolean(), admin: atom()}
  def finish(%AdminCredentials{} = admin, %IssuedKey{} = key, pending) do
    ready = IamProvisioner.await_key(IssuedKey.to_key_pair(key), pending.region)

    %{ready?: ready == :ready, admin: delete(admin, pending.delete_admin_key?)}
  end

  defp delete(_admin, false), do: :kept

  defp delete(admin, true) do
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

    # The normal connection check, now that the key works (or has had its time).
    send(self(), :do_test_connection)

    socket
    |> put(running?: false, stage: nil, outcome: {:done, details})
    |> assign(:testing, true)
    |> assign(:success, nil)
  end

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
          resource_uuid: socket.assigns.uuid,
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
  connection name offered in a new form).
  """
  @spec view(map(), String.t() | nil, String.t() | nil, String.t() | nil) :: map()
  def view(provision, name, saved_key_id, provider_name) do
    Map.merge(provision, %{
      edit?: is_binary(name),
      saved_key_id: saved_key_id,
      default_connection_name: provider_name || ""
    })
  end

  defp put(socket, changes),
    do: assign(socket, :provision, Enum.into(changes, socket.assigns.provision))

  defp text(value) when is_binary(value), do: String.trim(value)
  defp text(_value), do: ""
end
