defmodule PhoenixKitWeb.Live.Settings.Sections do
  @moduledoc """
  The sections of Settings one viewer can open, and the search across them.

  A section is a subtab of the Settings entry of the admin menu, whoever
  declared it: core (`PhoenixKit.Dashboard.AdminTabs`), a module
  (`c:PhoenixKit.Module.settings_tabs/0`) or the host application. The list is
  the one the sidebar draws, through the same two gates
  (`PhoenixKit.Dashboard.Registry.get_admin_tabs/1`, then
  `PhoenixKitWeb.Components.Dashboard.AdminSidebar.reachable_tabs/2`), so
  nothing is offered here that the menu would hide.

  Three readers:

    * the Settings overview (`PhoenixKitWeb.Live.Settings.Overview`) lists the
      sections and searches them with `search/2`;
    * the admin header puts `switcher/2` beside the section's name on every
      settings page (`with_switcher/1`), the ▾ that jumps to another section;
    * `PhoenixKitWeb.Users.Auth` does not read this: the overview is open to
      whoever sees the Settings entry
      (`PhoenixKit.Dashboard.AdminTabs.settings_visible?/1`).

  What a section says about itself beyond its label comes from the tab's
  `metadata`: see `PhoenixKit.Dashboard.SettingsCatalog` for the shape. That
  metadata may be written by a module or a host, so it is read defensively: a
  malformed part is left out, never raised on.

  Paths in the returned maps are canonical (`/admin/settings/users?tab=roles`);
  pass them through `PhoenixKit.Utils.Routes.path/1` to link.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Dashboard.{Registry, Tab, TabHelpers}
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.Dashboard.AdminSidebar

  @parent :admin_settings
  @root "/admin/settings"
  @default_icon "hero-cog-6-tooth"
  @max_results 40

  @type item :: %{label: String.t(), msgid: String.t(), keywords: String.t()}

  @type group :: %{
          label: String.t(),
          msgid: String.t(),
          path: String.t(),
          keywords: String.t(),
          items: [item()]
        }

  @type section :: %{
          id: atom(),
          label: String.t(),
          msgid: String.t(),
          icon: String.t(),
          path: String.t(),
          description: String.t() | nil,
          keywords: String.t(),
          groups: [group()],
          module?: boolean(),
          tab: Tab.t()
        }

  @type result :: %{
          kind: :section | :group | :item,
          label: String.t(),
          context: [String.t()],
          description: String.t() | nil,
          icon: String.t(),
          path: String.t()
        }

  @doc "The canonical path of the Settings overview."
  @spec root_path() :: String.t()
  def root_path, do: @root

  @doc "The settings sections `scope` can open, in menu order."
  @spec for_scope(map() | nil) :: [section()]
  def for_scope(scope) do
    [scope: scope]
    |> Registry.get_admin_tabs()
    |> AdminSidebar.reachable_tabs(scope)
    |> from_tabs()
  end

  @doc """
  The sections among `tabs`: the navigable subtabs of the Settings entry, by
  priority. `for_scope/1` without the menu's gates, for a list of tabs at hand.

  A section a module declared (`c:PhoenixKit.Module.settings_tabs/0`) is
  marked `module?: true`, and when its tab says nothing about itself it is
  described by the module (`description` of `permission_metadata/0`), so a
  module written before the overview existed is listed with a sentence and
  found by it. `opts` replace what is read from the module registry:
  `:module_tab_ids` (a list of tab ids) and `:module_descriptions` (a map of
  permission key to description).
  """
  @spec from_tabs([Tab.t()], keyword()) :: [section()]
  def from_tabs(tabs, opts \\ []) do
    modules = %{
      tab_ids: MapSet.new(Keyword.get_lazy(opts, :module_tab_ids, &module_tab_ids/0)),
      descriptions: Keyword.get_lazy(opts, :module_descriptions, &module_descriptions/0)
    }

    @parent
    |> TabHelpers.get_subtabs_for(tabs)
    |> Enum.filter(&section_tab?/1)
    |> Enum.map(&section(&1, modules))
  end

  defp module_tab_ids, do: Enum.map(ModuleRegistry.all_settings_tabs(), & &1.id)

  # Read leniently: this runs on every settings page (the header's ▾), and one
  # module with an unusual `permission_metadata/0` must not take them down.
  defp module_descriptions do
    for %{key: key, description: description} when is_binary(key) and is_binary(description) <-
          ModuleRegistry.all_permission_metadata(),
        into: %{},
        do: {key, description}
  end

  defp section_tab?(%Tab{external: true}), do: false
  defp section_tab?(%Tab{label: label} = tab), do: is_binary(label) and Tab.navigable?(tab)
  defp section_tab?(_other), do: false

  defp section(%Tab{} = tab, modules) do
    metadata = if is_map(tab.metadata), do: tab.metadata, else: %{}

    %{
      id: tab.id,
      label: translate(tab, tab.label),
      msgid: tab.label,
      icon: if(is_binary(tab.icon), do: tab.icon, else: @default_icon),
      path: tab.path,
      description: description(tab, metadata, modules.descriptions),
      keywords: keywords(metadata),
      groups: groups(tab, metadata),
      module?: MapSet.member?(modules.tab_ids, tab.id),
      tab: tab
    }
  end

  defp description(tab, %{description: description}, _by_module) when is_binary(description),
    do: translate(tab, description)

  # The module's own sentence, read by the key that gates the tab. A core key
  # is in no module's metadata, so a core tab is never described this way.
  defp description(%Tab{permission: key} = tab, _metadata, by_module) when is_binary(key) do
    case Map.get(by_module, key) do
      description when is_binary(description) and description != "" ->
        translate(tab, description)

      _none ->
        nil
    end
  end

  defp description(_tab, _metadata, _by_module), do: nil

  defp groups(tab, %{search: groups}) when is_list(groups) do
    for %{label: label} = group when is_binary(label) <- groups do
      %{
        label: translate(tab, label),
        msgid: label,
        path: group_path(tab, group),
        keywords: keywords(group),
        items: items(tab, group)
      }
    end
  end

  defp groups(_tab, _metadata), do: []

  # A page of its own wins over a tab of the section's page; with neither the
  # group opens the section.
  defp group_path(_tab, %{path: path}) when is_binary(path) and path != "",
    do: Tab.resolve_path_string(path, :settings)

  defp group_path(tab, %{tab: id}) when is_binary(id) and id != "",
    do: tab.path <> "?tab=" <> URI.encode_www_form(id)

  defp group_path(tab, _group), do: tab.path

  defp items(tab, %{items: items}) when is_list(items) do
    Enum.flat_map(items, fn
      label when is_binary(label) ->
        [%{label: translate(tab, label), msgid: label, keywords: ""}]

      %{label: label} = item when is_binary(label) ->
        [%{label: translate(tab, label), msgid: label, keywords: keywords(item)}]

      _malformed ->
        []
    end)
  end

  defp items(_tab, _group), do: []

  defp keywords(%{keywords: keywords}) when is_binary(keywords), do: keywords
  defp keywords(_map), do: ""

  # The same rule as `Tab.localized_label/1`, for any msgid of the tab's
  # catalogue: no backend means the string is shown as written.
  defp translate(%Tab{} = tab, msgid) do
    case Map.get(tab, :gettext_backend) do
      nil -> msgid
      backend -> Gettext.dgettext(backend, Map.get(tab, :gettext_domain) || "default", msgid)
    end
  end

  # ── Search ─────────────────────────────────────────────────────────

  @doc """
  What in `sections` answers `query`, best first: sections, their groups (the
  tabs of a page) and the settings inside them.

  Every word of the query has to be found: in the label, in the keywords (for
  a section, its description too) or in the names of the section and group
  around it, and at least one of them in the first two. Case and accents are
  ignored, and both the shown label and its msgid are searched. A word found
  in the label counts for more than one found beside it, and a word the label
  starts with for the most. A blank query answers `[]`.
  """
  @spec search([section()], String.t() | nil) :: [result()]
  def search(sections, query) when is_binary(query) do
    case query |> fold() |> String.split() do
      [] ->
        []

      words ->
        sections
        |> Enum.flat_map(&candidates/1)
        |> Enum.with_index()
        |> Enum.flat_map(fn {candidate, order} ->
          case score(candidate, words) do
            0 -> []
            score -> [{-score, order, candidate.result}]
          end
        end)
        |> Enum.sort()
        |> Enum.map(&elem(&1, 2))
        |> Enum.uniq_by(&{&1.label, &1.path})
        |> Enum.take(@max_results)
    end
  end

  def search(_sections, _query), do: []

  # A candidate is searched in three places: its `names` (the label as shown
  # and its msgid), what is its `own` beside the name (keywords, a section's
  # description) and its `context` (the section and group it sits in).
  defp candidates(section) do
    section_context = [section.label, section.msgid, section.keywords]

    section_candidate = %{
      names: fold_all([section.label, section.msgid]),
      own: fold_all([section.keywords, section.description]),
      context: [],
      result: result(:section, section, section.label, [], section.path)
    }

    group_candidates =
      Enum.flat_map(section.groups, fn group ->
        group_candidate = %{
          names: fold_all([group.label, group.msgid]),
          own: fold_all([group.keywords]),
          context: fold_all(section_context),
          result: result(:group, section, group.label, [section.label], group.path)
        }

        item_context = [group.label, group.msgid, group.keywords | section_context]

        item_candidates =
          Enum.map(group.items, fn item ->
            %{
              names: fold_all([item.label, item.msgid]),
              own: fold_all([item.keywords]),
              context: fold_all(item_context),
              result: result(:item, section, item.label, [section.label, group.label], group.path)
            }
          end)

        [group_candidate | item_candidates]
      end)

    [section_candidate | group_candidates]
  end

  defp result(kind, section, label, context, path) do
    %{
      kind: kind,
      label: label,
      context: context,
      description: if(kind == :section, do: section.description),
      icon: section.icon,
      path: path
    }
  end

  # 0 unless every word is found. At least one word has to be about the
  # candidate itself: a word found only in its context (the section's name,
  # for each of the section's settings) would list a whole page for its name.
  defp score(candidate, words) do
    scores = Enum.map(words, &word_score(&1, candidate))

    if Enum.all?(scores, &(&1 > 0)) and Enum.any?(scores, &(&1 > 1)),
      do: Enum.sum(scores),
      else: 0
  end

  defp word_score(word, %{names: names, own: own, context: context}) do
    cond do
      Enum.any?(names, &String.starts_with?(&1, word)) -> 8
      Enum.any?(names, &word_start?(&1, word)) -> 5
      Enum.any?(names, &String.contains?(&1, word)) -> 3
      Enum.any?(own, &String.contains?(&1, word)) -> 2
      Enum.any?(context, &String.contains?(&1, word)) -> 1
      true -> 0
    end
  end

  defp word_start?(text, word), do: String.contains?(" " <> text, " " <> word)

  defp fold_all(texts) do
    for text <- texts, is_binary(text), text != "", uniq: true, do: fold(text)
  end

  # Lower case, accents dropped, punctuation read as a space: "Zeitzöne" is
  # found by "zeitzone", "Sign-in (OAuth)" by "oauth".
  defp fold(text) do
    text
    |> String.downcase()
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.trim()
  end

  # ── The ▾ of the header trail ──────────────────────────────────────

  @doc """
  The switcher of the admin header for a settings page at `current_path`: the
  other sections beside the open one (`PhoenixKitWeb.Components.Core.CrumbSwitcher`).
  `nil` when `current_path` is no section's page, or when there is nowhere
  else to go.
  """
  @spec switcher([section()], String.t() | nil) :: map() | nil
  def switcher(sections, current_path) when is_binary(current_path) do
    current = Enum.find(sections, &Tab.matches_path?(&1.tab, current_path))

    if current && length(sections) > 1 do
      %{
        title: gettext("Settings"),
        items:
          Enum.map(sections, fn section ->
            %{
              label: section.label,
              navigate: Routes.path(section.path),
              current: section.id == current.id
            }
          end)
      }
    end
  end

  def switcher(_sections, _current_path), do: nil

  @doc """
  Adds the section switcher to the header trail of a settings page.

  Takes the assigns a page gave the admin layout and answers
  `{page_crumbs, page_title_switcher}`. A settings page is one whose
  `page_section_path` is the Settings overview and whose `current_path` is a
  section the viewer can open; anything else comes back unchanged.

  The ▾ goes on the level right under Settings, which names the section: the
  first crumb when the page has crumbs (`Settings / Media ▾ / Buckets`), else
  the title (`Settings / Users ▾`). A switcher the page set there itself is
  kept.
  """
  @spec with_switcher(map()) :: {[map()], map() | nil}
  def with_switcher(assigns) do
    crumbs = assigns[:page_crumbs] || []
    title_switcher = assigns[:page_title_switcher]

    with true <- settings_trail?(assigns[:page_section_path]),
         false <- taken?(crumbs, title_switcher),
         %{} = switcher <-
           switcher(for_scope(assigns[:phoenix_kit_current_scope]), assigns[:current_path]) do
      case crumbs do
        [] -> {[], switcher}
        [first | rest] -> {[Map.put(first, :switcher, switcher) | rest], title_switcher}
      end
    else
      _ -> {crumbs, title_switcher}
    end
  end

  # Asked of a tab, so the mount prefix, the locale segment and a renamed
  # admin area are read the way the menu reads them.
  defp settings_trail?(path) when is_binary(path) do
    Tab.matches_path?(
      %Tab{id: @parent, label: "Settings", path: @root, match: :exact, level: :admin},
      path
    )
  end

  defp settings_trail?(_path), do: false

  defp taken?([], title_switcher), do: not is_nil(title_switcher)
  defp taken?([%{switcher: switcher} | _], _title_switcher), do: not is_nil(switcher)
  defp taken?([first | _], _title_switcher), do: not is_map(first)
end
