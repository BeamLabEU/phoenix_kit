defmodule PhoenixKit.SignInProvider do
  @moduledoc """
  A sign-in provider (Google, GitHub, Facebook) as a module brings it: PhoenixKit runs the
  sign-in, the module talks to the provider.

  A module declares its providers in `c:PhoenixKit.Module.sign_in_providers/0`:

      def sign_in_providers do
        [
          %{
            id: :github,
            name: "GitHub",
            icon: &MyModule.Components.github_logo/1,
            handler: MyModule.Handler,
            credentials: [
              %{name: :client_id, label: fn -> gettext("Client ID") end, hint: fn -> ... end},
              %{name: :client_secret, label: fn -> gettext("Client Secret") end, hint: fn -> ... end}
            ],
            setup: &MyModule.Components.setup_steps/1
          }
        ]
      end

  Everything about who gets in stays in PhoenixKit: the routes `/users/auth/:provider`, the
  session, the switches, the keys, the accounts and the links
  (`phoenix_kit_user_oauth_providers`). The module's `PhoenixKit.SignInProvider.Handler` answers
  two questions only: where to send the browser, and what the provider said when it came back.

  This is not `PhoenixKit.SignInMethod`: there the module runs the whole sign-in itself, and the
  page only links to it. PhoenixKit does not read `sign_in_methods/0` of a module that has at
  least one valid declaration, which would show two buttons. A module whose declarations are all
  refused, one written for a later PhoenixKit with another `:id` say, keeps its
  `sign_in_methods/0`.

  ## Fields

  All are required. A key that is not listed here, in a declaration or in a credential, is
  ignored with a warning, so a module can also say what a later PhoenixKit reads.

    * `:id` — `:google`, `:github` or `:facebook`. It is also the part of the address, the
      settings keys and the provider name of stored links.
    * `:name` — the provider's name, not translated.
    * `:icon` — the logo: a function component that takes the assign `class`.
    * `:handler` — a module implementing `PhoenixKit.SignInProvider.Handler`.
    * `:credentials` — one map per field of the provider, `%{name:, label:, hint:}`. The names
      are PhoenixKit's and must be exactly these; `label` and `hint` are zero-arity functions, so
      that they answer in the language of the request. The hint is the field's placeholder.

      | Provider | Names |
      |---|---|
      | `:google`, `:github` | `:client_id`, `:client_secret` |
      | `:facebook` | `:app_id`, `:app_secret` |

    * `:setup` — how to get the keys: a function component that renders `<li>` items only.
      PhoenixKit draws the numbered list around them and, once for every provider, the callback
      address with its copy button and the note for sites behind a proxy, so a module repeats
      none of that. The assign `callback_url` is the address the person enters at the provider,
      for a step that wants to show it.

  `:icon` and `:setup` are to be finished HTML. They must use no `phx-` bindings or hooks: those
  do work here, and would reach a page that does not know them. A live component cannot be drawn.
  A fault in either, or in `label` or `hint`, leaves the page standing: a general icon, no steps,
  the field's name.

  ## Which one answers

  Declarations are read from every installed module, enabled or not: the switches are
  PhoenixKit's settings `oauth_enabled` and `oauth_<id>_enabled`, and `enabled?/0` of the module
  should read the latter. A valid declaration replaces PhoenixKit's own handler for that
  provider. Between two modules the alphabetically first module name wins. A declaration that is
  not valid (another `:id`, other credential names, a value of the wrong kind) is ignored with a
  warning, and PhoenixKit's handler answers if there is one.

  An installed module is trusted code, as PhoenixKit itself is: PhoenixKit cannot check that
  what a handler says is what the provider said.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  require Logger

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.SignInProvider.Context
  alias PhoenixKit.Users.OAuth.Identity
  alias PhoenixKitWeb.Components.Core.Icons
  alias PhoenixKitWeb.Components.SignInProviderSetup, as: Setup

  @type component :: (map() -> term())

  @type credential :: %{
          name: atom(),
          label: (-> String.t()),
          hint: (-> String.t())
        }

  @type t :: %__MODULE__{
          id: atom(),
          name: String.t(),
          icon: component(),
          handler: module(),
          credentials: [credential()],
          setup: component(),
          module: module() | nil
        }

  @typedoc "Why a phase did not go through."
  @type failure :: :cancelled | {:failed, String.t()}

  # `module` is `nil` for a provider PhoenixKit serves itself.
  @enforce_keys [:id, :name, :icon, :handler, :credentials, :setup]
  defstruct [:id, :name, :icon, :handler, :credentials, :setup, :module]

  # The order is the order of the buttons. A setting is `oauth_<id>_<name>`. Which field is a
  # secret is PhoenixKit's to say: a module that called one plain would have it shown as text.
  @table [
    google: [client_id: :plain, client_secret: :secret],
    github: [client_id: :plain, client_secret: :secret],
    facebook: [app_id: :plain, app_secret: :secret]
  ]

  @fields ~w(id name icon handler credentials setup)a
  @credential_fields ~w(name label hint)a

  @code_format ~r/\A[A-Za-z0-9_.-]{1,64}\z/
  @unsent [:unset, :set, :set_chunked, :set_file]

  @doc false
  def table, do: @table

  @doc false
  # The providers that can answer right now, in the order of the table. Read on each call.
  def list do
    chosen = choose(declared(), core())
    Enum.each(chosen, &log_choice/1)
    for {_id, %__MODULE__{} = provider, _shadowed} <- chosen, do: provider
  end

  @doc false
  # The provider an address names. Compared as text: no atom is made from a request.
  def fetch(name) when is_binary(name) do
    case Enum.find(list(), &(Atom.to_string(&1.id) == name)) do
      nil -> :error
      provider -> {:ok, provider}
    end
  end

  def fetch(_name), do: :error

  @doc false
  # For each row of the table: who answers (`nil` for nobody) and which declarations lost to
  # it. `declarations` come in the order of their module names.
  def choose(declarations, core) do
    for {id, _fields} <- @table do
      case Enum.filter(declarations, &(&1.id == id)) do
        [first | others] -> {id, first, others ++ List.wrap(core[id])}
        [] -> {id, core[id], []}
      end
    end
  end

  @doc false
  # PhoenixKit's own, by id. A handler is missing only when Ueberauth itself is not installed.
  # A missing strategy is not seen here; it fails at use.
  def core do
    [
      %__MODULE__{
        id: :google,
        name: "Google",
        icon: &Icons.icon_google/1,
        handler: PhoenixKit.SignInProvider.Google,
        credentials: [
          credential(:client_id, fn -> gettext("Client ID") end, fn ->
            gettext("Your Google OAuth Client ID")
          end),
          credential(:client_secret, fn -> gettext("Client Secret") end, fn ->
            gettext("Your Google OAuth Client Secret")
          end)
        ],
        setup: &Setup.google/1
      },
      %__MODULE__{
        id: :github,
        name: "GitHub",
        icon: &Icons.icon_github/1,
        handler: PhoenixKit.SignInProvider.Github,
        credentials: [
          credential(:client_id, fn -> gettext("Client ID") end, fn ->
            gettext("Your GitHub OAuth Client ID")
          end),
          credential(:client_secret, fn -> gettext("Client Secret") end, fn ->
            gettext("Your GitHub OAuth Client Secret")
          end)
        ],
        setup: &Setup.github/1
      },
      %__MODULE__{
        id: :facebook,
        name: "Facebook",
        icon: &Icons.icon_facebook/1,
        handler: PhoenixKit.SignInProvider.Facebook,
        credentials: [
          credential(:app_id, fn -> gettext("App ID") end, fn ->
            gettext("Your Facebook App ID")
          end),
          credential(:app_secret, fn -> gettext("App Secret") end, fn ->
            gettext("Your Facebook App Secret")
          end)
        ],
        setup: &Setup.facebook/1
      }
    ]
    |> Enum.filter(&handler?(&1.handler))
    |> Map.new(&{&1.id, &1})
  end

  defp credential(name, label, hint), do: %{name: name, label: label, hint: hint}

  @doc false
  # Whether PhoenixKit leaves `mod.sign_in_methods/0` unread: a module with a valid declaration
  # would otherwise show two buttons. With none the methods are what the module has left.
  def replaces_sign_in_methods?(mod) do
    replaces? = function_exported?(mod, :sign_in_providers, 0) and from_module(mod) != []

    if replaces? do
      warn_once(
        {:methods, mod},
        "#{inspect(mod)} declares a sign-in provider, so its sign_in_methods/0 is not read"
      )
    end

    replaces?
  end

  # ── What the modules declare ───────────────────────────────────────

  defp declared do
    ModuleRegistry.all_modules()
    |> Enum.filter(&(Code.ensure_loaded?(&1) and function_exported?(&1, :sign_in_providers, 0)))
    |> Enum.sort_by(&Atom.to_string/1)
    |> Enum.flat_map(&from_module/1)
  end

  @doc false
  # The valid declarations of one module, one per provider. A callback that raises, throws or
  # exits contributes nothing.
  def from_module(mod) do
    mod.sign_in_providers()
    |> List.wrap()
    |> Enum.with_index()
    |> Enum.flat_map(&from_entry(&1, mod))
    |> drop_duplicates(mod)
  rescue
    error ->
      warn_once(
        {:failed, mod},
        "#{inspect(mod)}.sign_in_providers/0 raised #{inspect(error.__struct__)}"
      )

      []
  catch
    kind, _reason ->
      warn_once({:failed, mod}, "#{inspect(mod)}.sign_in_providers/0 failed (#{kind})")
      []
  end

  defp from_entry({entry, index}, mod) do
    case new(entry) do
      {:ok, provider} ->
        warn_unknown_keys(Map.new(entry), mod, index)
        [%{provider | module: mod}]

      {:error, reason} ->
        warn_once(
          {:invalid, mod, index},
          "#{inspect(mod)}.sign_in_providers/0: entry #{index} ignored, #{reason}"
        )

        []
    end
  end

  defp warn_unknown_keys(entry, mod, index) do
    unknown =
      (Map.keys(entry) -- @fields) ++
        Enum.flat_map(entry.credentials, &(Map.keys(&1) -- @credential_fields))

    if unknown != [] do
      warn_once(
        {:unknown_keys, mod, index},
        "#{inspect(mod)}.sign_in_providers/0: entry #{index} has keys this PhoenixKit does " <>
          "not know, ignored: #{inspect(Enum.uniq(unknown))}"
      )
    end
  end

  defp drop_duplicates(providers, mod) do
    unique = Enum.uniq_by(providers, & &1.id)

    if unique != providers do
      warn_once({:duplicate, mod}, "#{inspect(mod)} declares one sign-in provider twice")
    end

    unique
  end

  defp log_choice({id, %__MODULE__{module: winner}, shadowed}) when not is_nil(winner) do
    Enum.each(shadowed, fn
      %{module: nil} ->
        info_once(
          {:replaced, winner, id},
          "#{inspect(winner)} serves the #{id} sign-in instead of PhoenixKit's handler"
        )

      %{module: loser} ->
        warn_once(
          {:shadowed, loser, id},
          "#{inspect(loser)} also declares the #{id} sign-in provider; " <>
            "#{inspect(winner)} is used"
        )
    end)
  end

  defp log_choice(_choice), do: :ok

  @doc false
  # A page calls a provider's parts on every render; one line in the log is enough.
  def log_part_fault(%__MODULE__{module: mod, id: id}, part, what) do
    warn_once(
      {:part, mod, id, part},
      "the #{part} of the #{id} sign-in provider#{if mod, do: " of #{inspect(mod)}"} #{what}"
    )
  end

  # ── One declaration ────────────────────────────────────────────────

  @doc false
  # Normalises one entry, a map or a keyword list; `{:error, reason}` says what is wrong.
  def new(entry) when is_list(entry) do
    if Keyword.keyword?(entry),
      do: new(Map.new(entry)),
      else: {:error, "expected a map or a keyword list"}
  end

  def new(entry) when is_map(entry) and not is_struct(entry) do
    with {:ok, fields} <- check_id(entry[:id]),
         :ok <- check_name(entry[:name]),
         :ok <- check_component(:icon, entry[:icon]),
         :ok <- check_handler(entry[:handler]),
         {:ok, credentials} <- check_credentials(entry[:credentials], fields),
         :ok <- check_component(:setup, entry[:setup]) do
      known = entry |> Map.take(@fields) |> Map.put(:credentials, credentials)
      {:ok, struct!(__MODULE__, known)}
    end
  end

  def new(_entry), do: {:error, "expected a map or a keyword list"}

  defp check_id(id) do
    case Enum.find(@table, fn {known, _fields} -> known == id end) do
      {_id, fields} -> {:ok, fields}
      nil -> {:error, "the id is not one of #{inspect(Keyword.keys(@table))}"}
    end
  end

  defp check_name(name) do
    if is_binary(name) and String.valid?(name) and String.trim(name) != "",
      do: :ok,
      else: {:error, "the name must be a string that is not blank"}
  end

  defp check_component(_field, component) when is_function(component, 1), do: :ok

  defp check_component(field, _component),
    do: {:error, "#{field} must be a function component (one argument)"}

  defp check_handler(handler) do
    if handler?(handler),
      do: :ok,
      else: {:error, "the handler must be a loaded module with request/2 and callback/2"}
  end

  # The one meaning of "has a handler", for PhoenixKit's own and for a module's.
  defp handler?(handler) do
    is_atom(handler) and Code.ensure_loaded?(handler) and
      function_exported?(handler, :request, 2) and function_exported?(handler, :callback, 2)
  end

  # The names are exactly the table's, each once; answered in the table's order.
  defp check_credentials(credentials, fields) when is_list(credentials) do
    given = Enum.map(credentials, &credential/1)
    names = Keyword.keys(fields)

    if Enum.all?(given) and Enum.sort(Enum.map(given, & &1.name)) == Enum.sort(names) do
      {:ok, Enum.map(names, fn name -> Enum.find(given, &(&1.name == name)) end)}
    else
      {:error,
       "credentials must be one %{name:, label:, hint:} for each of #{inspect(names)}, " <>
         "label and hint being zero-arity functions"}
    end
  end

  defp check_credentials(_credentials, _fields), do: {:error, "credentials must be a list"}

  defp credential(%{name: _, label: label, hint: hint} = credential)
       when is_function(label, 0) and is_function(hint, 0),
       do: Map.take(credential, @credential_fields)

  defp credential(_credential), do: nil

  # ── Calling a handler ──────────────────────────────────────────────

  @doc false
  # The first phase: `{:ok, conn}` with the redirect to the provider, already sent or not.
  # A handler that raises, or answers anything else, is a failed sign-in; the conn is then the
  # handler's own only where it has already sent a response, which cannot be taken back.
  @spec request(t(), Plug.Conn.t(), Context.t()) ::
          {:ok, Plug.Conn.t()} | {:error, Plug.Conn.t(), failure()}
  def request(%__MODULE__{handler: handler}, %Plug.Conn{} = conn, %Context{} = context) do
    case guarded(handler, :request, fn -> handler.request(conn, context) end) do
      {:ok, %Plug.Conn{status: status} = answered} when status in 300..399 ->
        if Plug.Conn.get_resp_header(answered, "location") == [],
          do: no_redirect(handler, answered, conn),
          else: {:ok, answered}

      {:ok, %Plug.Conn{} = answered} ->
        no_redirect(handler, answered, conn)

      {:ok, _other} ->
        bad_answer(handler, :request, "did not return a conn")
        {:error, conn, {:failed, "unknown"}}

      :error ->
        {:error, conn, {:failed, "unknown"}}
    end
  end

  defp no_redirect(handler, answered, conn) do
    bad_answer(handler, :request, "did not redirect")
    {:error, usable_conn(answered, conn), {:failed, "unknown"}}
  end

  @doc false
  # The second phase. A handler's answer counts only on a conn that is neither sent nor halted;
  # a failure code comes back fit for the log. The conn of a failure may be the handler's
  # own, already sent: the caller looks at its state before it answers.
  @spec callback(t(), Plug.Conn.t(), Context.t()) ::
          {:ok, Plug.Conn.t(), Identity.t()} | {:error, Plug.Conn.t(), failure()}
  def callback(%__MODULE__{handler: handler}, %Plug.Conn{} = conn, %Context{} = context) do
    case guarded(handler, :callback, fn -> handler.callback(conn, context) end) do
      {:ok, {:ok, %Plug.Conn{halted: false, state: state} = answered, %Identity{} = identity}}
      when state in @unsent ->
        {:ok, answered, identity}

      {:ok, {:error, %Plug.Conn{halted: false, state: state} = answered, :cancelled}}
      when state in @unsent ->
        {:error, answered, :cancelled}

      {:ok, {:error, %Plug.Conn{halted: false, state: state} = answered, {:failed, code}}}
      when state in @unsent ->
        {:error, answered, {:failed, fit_code(code)}}

      {:ok, answer} ->
        bad_answer(handler, :callback, "gave an answer PhoenixKit cannot use")
        {:error, answered_conn(answer, conn), {:failed, "unknown"}}

      :error ->
        {:error, conn, {:failed, "unknown"}}
    end
  end

  defp answered_conn({_tag, %Plug.Conn{} = answered, _rest}, conn),
    do: usable_conn(answered, conn)

  defp answered_conn(_answer, conn), do: conn

  defp usable_conn(%Plug.Conn{state: state}, conn) when state in @unsent, do: conn
  defp usable_conn(sent, _conn), do: sent

  defp fit_code(code) do
    if is_binary(code) and Regex.match?(@code_format, code), do: code, else: "unknown"
  end

  # Only the name of what was raised is logged, and where: a message or a reason can hold a token.
  defp guarded(handler, phase, fun) do
    {:ok, fun.()}
  rescue
    error ->
      bad_answer(handler, phase, "raised #{inspect(error.__struct__)}" <> where(__STACKTRACE__))
      :error
  catch
    kind, _reason ->
      bad_answer(handler, phase, "failed (#{kind})" <> where(__STACKTRACE__))
      :error
  end

  # The top frames, by function and line. Never the arguments: a frame can hold them in the
  # place of the arity, and a handler's hold codes, keys and tokens.
  defp where(stacktrace) do
    case stacktrace |> Enum.take(5) |> Enum.map_join(", ", &frame/1) do
      "" -> ""
      frames -> " at " <> frames
    end
  end

  defp frame({module, function, arguments, location}),
    do: Exception.format_mfa(module, function, arity(arguments)) <> line(location)

  defp frame({_fun, arguments, location}),
    do: "a function/#{arity(arguments)}" <> line(location)

  defp arity(arguments) when is_list(arguments), do: length(arguments)
  defp arity(arity), do: arity

  defp line(location) do
    if location[:file], do: " (#{location[:file]}:#{location[:line]})", else: ""
  end

  defp bad_answer(handler, phase, detail),
    do: Logger.warning("[SignInProvider] #{inspect(handler)}.#{phase}/2 #{detail}")

  defp warn_once(key, message), do: log_once(key, :warning, message)
  defp info_once(key, message), do: log_once(key, :info, message)

  # The log-in page asks on every visit; one line per problem is enough.
  defp log_once(key, level, message) do
    pterm = {__MODULE__, :logged, key}

    unless :persistent_term.get(pterm, false) do
      :persistent_term.put(pterm, true)
      Logger.log(level, "[SignInProvider] " <> message)
    end

    :ok
  end
end
