defmodule PhoenixKit.SignInMethod do
  @moduledoc """
  A sign-in method a module adds to the log-in and registration pages: one
  more button in the block of other ways in (`PhoenixKitWeb.Components.AuthMethods`),
  after passkey, magic link, QR code and the OAuth providers.

  The button is a plain link (`href`, not `navigate`) to a controller of the
  module, which starts its own flow and ends it the way the OAuth callback
  does. A module returns the entries from `c:PhoenixKit.Module.sign_in_methods/0`;
  they are offered only while the module is enabled.

      def sign_in_methods do
        [
          %{
            id: :smart_id,
            # `use Gettext, backend: MyModule.Gettext` in this module; called
            # on every render, after the request's locale is set
            label: fn -> gettext("Smart-ID") end,
            icon: "hero-identification",
            path: "/users/smart-id/start",
            pages: [:login, :register],
            visible: fn %{host: host} -> host == "example.com" end
          }
        ]
      end

  ## What the module's controller must do

  The pages only link to the controller; everything that decides who gets in
  happens there.

    * Check `enabled?/0` itself. The URL exists whether or not the module is on,
      and a page that is already open keeps its buttons until it is reloaded.
    * Treat `return_to` as untrusted. Pass it on in the params
      (`"return_to"`) to `PhoenixKitWeb.Users.Auth.log_in_user/4`, which
      resolves it safely; never redirect to it directly.
    * Respect the `allow_registration` setting if the flow creates accounts.
    * Do not lean on `:visible` or the host: they decide only what is shown,
      never who gets in (the host is supplied by the client on the connected
      mount).
    * Keep `enabled?/0`, `sign_in_methods/0`, the label function and `:visible`
      cheap: they run synchronously on the public page, twice per visit (the
      label function even more often). No network and no slow I/O.

  ## Fields

    * `:id` (required) — an atom or a string of letters, digits, `-` and `_`,
      unique among the methods; the button's DOM id is `sign-in-method-<id>`.
      When two methods declare one id, the first wins and the other is
      dropped with a warning.
    * `:label` (required) — a non-empty string or a zero-arity function, called
      on every render so it can return the module's own `gettext("Smart-ID")` in
      the request's locale. A function that raises or returns anything but a
      non-empty string hides the method (with one warning).
    * `:icon` — a heroicon name (`"hero-identification"`), or none.
    * `:path` (required) — where the button goes: a local path WITHOUT the URL
      prefix, starting with `/`, with no query or fragment
      (`"/users/smart-id/start"`). The page adds the prefix and its `return_to`
      (`?return_to=...`) when it has one.
    * `:pages` — where the button shows: a non-empty list of `:login` and
      `:register`. Default `[:login]`.
    * `:visible` — a one-argument function, called with the page's context
      `%{page: :login | :register, host: binary | nil, scope: term | nil}`;
      the button shows when it returns `true`. One that raises hides the
      method (with one warning). Default: always visible. On these pages
      `scope` is the anonymous scope (`PhoenixKit.Users.Auth.Scope` with
      `authenticated?: false`; `nil` when the host mounts the page without
      PhoenixKit's scope hook): a signed-in visitor is redirected before the
      methods are resolved.
    * `:priority` — an integer; lower comes first among the module methods,
      declaration order within one priority. Default `500`.
  """

  require Logger

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Utils.Routes

  @type label :: String.t() | (-> String.t())
  @type page :: :login | :register
  @type context :: %{page: page(), host: String.t() | nil, scope: term()}

  @type t :: %__MODULE__{
          id: atom() | String.t(),
          label: label(),
          icon: String.t() | nil,
          path: String.t(),
          pages: [page()],
          visible: (context() -> boolean()) | nil,
          priority: integer(),
          module: module() | nil
        }

  @enforce_keys [:id, :label, :path]
  defstruct [:id, :label, :icon, :path, :visible, :module, pages: [:login], priority: 500]

  @fields ~w(id label icon path pages visible priority)a
  @pages [:login, :register]

  @id_format ~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z/
  @icon_format ~r/\Ahero-[a-z0-9-]+\z/
  # A segment a browser reads as `..`, however it is written.
  @dot_dot_segment ~r/\A(\.|%2e){2}\z/i

  @doc """
  The methods to offer on one page: those of the enabled modules that list the
  page, whose `:visible` check passes, ordered by priority. `context` is the
  map `:visible` receives; any other page than `:login` and `:register` is
  offered nothing.
  """
  @spec list(context()) :: [t()]
  def list(%{page: page} = context) when page in @pages do
    ModuleRegistry.all_sign_in_methods()
    |> Enum.filter(&(page in &1.pages and visible?(&1, context) and label(&1) != nil))
    |> Enum.sort_by(& &1.priority)
  end

  def list(_context), do: []

  @doc """
  The methods of a LiveView's page: `list/1` with the host the page is served
  on (`nil` outside a router) and the current scope.
  """
  @spec for_socket(page(), Phoenix.LiveView.Socket.t()) :: [t()]
  def for_socket(page, %Phoenix.LiveView.Socket{} = socket) do
    host =
      case socket.host_uri do
        %URI{host: host} when is_binary(host) -> host
        _ -> nil
      end

    list(%{page: page, host: host, scope: socket.assigns[:phoenix_kit_current_scope]})
  end

  @doc false
  # Whether `mod` is enabled. A check that raises, throws or exits reads as
  # "not enabled"; only the exception's name or the kind is logged, never the
  # message or the reason, which can carry data.
  def enabled?(mod) do
    mod.enabled?() not in [false, nil]
  rescue
    error ->
      warn_once(
        {:enabled, mod},
        "#{inspect(mod)}.enabled?/0 raised #{inspect(error.__struct__)}"
      )

      false
  catch
    kind, _reason ->
      warn_once({:enabled, mod}, "#{inspect(mod)}.enabled?/0 failed (#{kind})")
      false
  end

  @doc """
  The methods `mod.sign_in_methods/0` declares, normalised. A callback that
  raises contributes nothing (one warning).
  """
  @spec from_module(module()) :: [t()]
  def from_module(mod) do
    mod.sign_in_methods()
    |> List.wrap()
    |> normalize_all(mod, "#{inspect(mod)}.sign_in_methods/0")
  rescue
    error ->
      warn_once(
        {:failed, mod},
        "#{inspect(mod)}.sign_in_methods/0 raised #{inspect(error.__struct__)}"
      )

      []
  catch
    kind, _reason ->
      warn_once({:failed, mod}, "#{inspect(mod)}.sign_in_methods/0 failed (#{kind})")
      []
  end

  defp normalize_all(entries, mod, source) do
    entries
    |> Enum.with_index()
    |> Enum.flat_map(fn {entry, index} ->
      case new(entry) do
        {:ok, method} ->
          [%{method | module: mod}]

        {:error, reason} ->
          # Keyed on the position, not the id: the id is the module's and
          # unvalidated, and one generated at runtime would grow without bound.
          warn_once(
            {:invalid, mod, index},
            "#{source}: sign-in method #{inspect(entry_id(entry))} ignored, #{reason}"
          )

          []
      end
    end)
  end

  defp entry_id(entry) when is_map(entry), do: Map.get(entry, :id)
  defp entry_id(entry) when is_list(entry), do: if(Keyword.keyword?(entry), do: entry[:id])
  defp entry_id(_entry), do: nil

  @doc """
  Normalise one entry (a map or a keyword list). Returns `{:error, reason}`
  (a string) for anything that is not a valid sign-in method.
  """
  @spec new(term()) :: {:ok, t()} | {:error, String.t()}
  def new(entry) when is_list(entry) do
    if Keyword.keyword?(entry),
      do: new(Map.new(entry)),
      else: {:error, "expected a map or a keyword list"}
  end

  def new(entry) when is_map(entry) and not is_struct(entry) do
    with :ok <- check_keys(entry),
         :ok <- check_id(entry[:id]),
         :ok <- check_label(entry[:label]),
         :ok <- check_icon(entry[:icon]),
         :ok <- check_path(entry[:path]),
         {:ok, pages} <- check_pages(Map.get(entry, :pages, [:login])),
         :ok <- check_visible(entry[:visible]),
         {:ok, priority} <- check_priority(Map.get(entry, :priority, 500)) do
      {:ok,
       %__MODULE__{
         id: entry.id,
         label: entry.label,
         icon: entry[:icon],
         path: entry.path,
         pages: pages,
         visible: entry[:visible],
         priority: priority
       }}
    end
  end

  def new(_entry), do: {:error, "expected a map or a keyword list"}

  defp check_keys(entry) do
    case Map.keys(entry) -- @fields do
      [] -> :ok
      unknown -> {:error, "unknown keys #{inspect(unknown)}"}
    end
  end

  defp check_id(id) when is_atom(id) and not is_nil(id) and not is_boolean(id),
    do: check_id(Atom.to_string(id))

  defp check_id(id) when is_binary(id) do
    if Regex.match?(@id_format, id),
      do: :ok,
      else: {:error, "the id is not made of letters, digits, - and _"}
  end

  defp check_id(_id), do: {:error, "the id must be an atom or a string"}

  defp check_label(label) when is_binary(label) and label != "", do: :ok
  defp check_label(label) when is_function(label, 0), do: :ok

  defp check_label(_label),
    do: {:error, "the label must be a string or a zero-arity function"}

  defp check_icon(nil), do: :ok

  defp check_icon(icon) when is_binary(icon) do
    if Regex.match?(@icon_format, icon),
      do: :ok,
      else: {:error, "the icon must be a heroicon name (\"hero-...\")"}
  end

  defp check_icon(_icon), do: {:error, "the icon must be a heroicon name (\"hero-...\")"}

  defp check_path(path) when is_binary(path) do
    cond do
      not Routes.local_path?(path) or String.contains?(path, ["?", "#"]) ->
        {:error, "the path must be a local path (/...) with no query or fragment"}

      dot_dot?(path) ->
        {:error, "the path must not contain a .. segment"}

      true ->
        :ok
    end
  end

  defp check_path(_path), do: {:error, "the path must be a string"}

  # `..` climbs out of the URL prefix; browsers also read `%2e%2e` and a
  # backslash separator that way.
  defp dot_dot?(path) do
    path
    |> String.split(["/", "\\"])
    |> Enum.any?(&Regex.match?(@dot_dot_segment, &1))
  end

  defp check_pages([_ | _] = pages) do
    if Enum.all?(pages, &(&1 in @pages)),
      do: {:ok, Enum.uniq(pages)},
      else: {:error, "pages must be a list of :login and :register"}
  end

  defp check_pages(_pages), do: {:error, "pages must be a list of :login and :register"}

  defp check_visible(nil), do: :ok
  defp check_visible(fun) when is_function(fun, 1), do: :ok
  defp check_visible(_visible), do: {:error, "visible must be a one-argument function"}

  defp check_priority(priority) when is_integer(priority), do: {:ok, priority}
  defp check_priority(_priority), do: {:error, "the priority must be an integer"}

  @doc false
  def drop_duplicates(methods) do
    {kept, _seen} =
      Enum.reduce(methods, {[], MapSet.new()}, fn method, {kept, seen} ->
        key = to_string(method.id)

        if MapSet.member?(seen, key) do
          warn_once(
            {:duplicate, key, method.module},
            "the sign-in method #{inspect(method.id)} of #{inspect(method.module)} " <>
              "is already declared, ignored"
          )

          {kept, seen}
        else
          {[method | kept], MapSet.put(seen, key)}
        end
      end)

    Enum.reverse(kept)
  end

  @doc """
  The method's label for this render, or `nil` (with one warning) when the
  label function raises, throws, exits or returns something that is not a
  non-empty string: such a method is not offered.
  """
  @spec label(t()) :: String.t() | nil
  def label(%__MODULE__{label: label}) when is_binary(label), do: label

  def label(%__MODULE__{id: id, label: label}) do
    case label.() do
      text when is_binary(text) and text != "" -> text
      _other -> unusable_label(id, "returned something that is not a non-empty string")
    end
  rescue
    error -> unusable_label(id, "raised #{inspect(error.__struct__)}")
  catch
    kind, _reason -> unusable_label(id, "failed (#{kind})")
  end

  defp unusable_label(id, detail) do
    warn_once({:label, id}, "the label of the sign-in method #{inspect(id)} #{detail}")
    nil
  end

  # Fails closed: a check that raises hides the method. Only the exception's
  # name is logged, never its message, which can carry the scope.
  defp visible?(%{visible: nil}, _context), do: true

  defp visible?(%{id: id, visible: visible}, context) do
    visible.(context) == true
  rescue
    error ->
      warn_once(
        {:visible, id},
        "the visibility check of the sign-in method #{inspect(id)} raised #{inspect(error.__struct__)}"
      )

      false
  catch
    kind, _reason ->
      warn_once(
        {:visible, id},
        "the visibility check of the sign-in method #{inspect(id)} failed (#{kind})"
      )

      false
  end

  # The pages render on every visit; one line per problem is enough.
  defp warn_once(key, message) do
    pterm = {__MODULE__, :warned, key}

    unless :persistent_term.get(pterm, false) do
      :persistent_term.put(pterm, true)
      Logger.warning("[SignInMethod] " <> message)
    end

    :ok
  end
end
