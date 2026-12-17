defmodule PhoenixKitWeb.Live.Users.RelationshipTypeForm do
  @moduledoc """
  Add or edit a relationship type: its translated names and, on creation, what it joins.
  The key comes from the name and stays out of the way unless the name has no Latin
  letters to make one from.

  A type joins a person and an organization (the person acts for it, and may manage it),
  or two organizations (a link that grants nothing, two-sided or mutual). What a type is
  is fixed at creation, so the edit form shows it as text.
  """
  use PhoenixKitWeb, :live_view

  import PhoenixKitWeb.Components.MultilangForm

  alias PhoenixKit.Users.RelationshipType
  alias PhoenixKit.Users.RelationshipTypes
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Actor
  alias PhoenixKitWeb.PageHeading

  @translatable_fields ["name", "inverse_name"]
  @acting %{
    "from_kind" => "person",
    "to_kind" => "organization",
    "can_act" => "true",
    "mutual" => "false"
  }
  @between_organizations %{
    "from_kind" => "organization",
    "to_kind" => "organization",
    "can_act" => "false",
    "can_manage" => "false"
  }

  @impl true
  def mount(_params, _session, socket), do: {:ok, mount_multilang(socket, open_on: :primary)}

  @impl true
  def handle_params(params, _uri, socket) do
    case load_type(socket.assigns.live_action, params) do
      nil ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Relationship type not found"))
         |> push_navigate(to: index_path())}

      type ->
        {:noreply,
         socket
         |> assign(
           type: type,
           page_section: gettext("Users"),
           page_section_path: Routes.path("/admin/users"),
           page_crumbs: [
             %{label: gettext("Relationship types"), path: index_path()}
           ],
           derived_key: nil
         )
         |> assign_titles(socket.assigns.live_action, type)
         |> assign_changeset(RelationshipTypes.change_type(type, starting_attrs(type)))}
    end
  end

  defp load_type(:new, _params), do: %RelationshipType{}
  defp load_type(:edit, %{"uuid" => uuid}), do: RelationshipTypes.get_type(uuid)

  defp starting_attrs(%RelationshipType{uuid: nil}), do: @acting
  defp starting_attrs(_type), do: %{}

  # A new type has no name yet; an edited one is named in the tab ("Edit
  # Manager") and stands alone in the header.
  defp assign_titles(socket, :new, _type),
    do: assign(socket, page_title: gettext("New relationship type"), page_heading: nil)

  defp assign_titles(socket, :edit, type),
    do: PageHeading.assign_edit(socket, RelationshipTypes.name(type))

  defp index_path, do: Routes.path("/admin/users/relationship-types")

  defp assign_changeset(socket, %Ecto.Changeset{} = changeset) do
    assign(socket, changeset: changeset, form: to_form(changeset, as: :relationship_type))
  end

  @impl true
  def handle_event("switch_language", %{"lang" => lang_code}, socket) do
    {:noreply, handle_switch_language(socket, lang_code)}
  end

  def handle_event("validate", %{"relationship_type" => params}, socket) do
    {params, derived?} = prepare(params, socket)

    changeset =
      socket.assigns.type
      |> RelationshipTypes.change_type(params)
      |> Map.put(:action, :validate)

    {:noreply,
     socket
     |> assign(:derived_key, derived? && Ecto.Changeset.get_field(changeset, :key))
     |> assign_changeset(changeset)}
  end

  def handle_event("save", %{"relationship_type" => params}, socket) do
    {params, _derived?} = prepare(params, socket)
    save(socket, socket.assigns.live_action, params)
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # Folds the language tabs into `data`. On create a key the form merely echoes back
  # (blank, or the one derived last time) counts as not given, so the next name edit
  # derives a fresh one. On edit nothing fixed at creation is taken from the form.
  defp prepare(params, socket) do
    params =
      merge_translatable_params(params, socket, @translatable_fields,
        changeset: socket.assigns.changeset
      )

    if socket.assigns.live_action == :new do
      params = params |> Map.delete("joins") |> Map.merge(shape(params))

      if params["key"] in [nil, "", socket.assigns.derived_key],
        do: {Map.delete(params, "key"), true},
        else: {params, false}
    else
      {Map.drop(params, ["key", "joins", "can_manage", "mutual"]), false}
    end
  end

  # The form asks what the type joins; the kinds and `can_act` follow from the answer
  # and are never read from the form.
  defp shape(%{"joins" => "organizations"} = params),
    do: Map.put(@between_organizations, "mutual", params["mutual"] || "false")

  defp shape(_params), do: @acting

  defp save(socket, :new, params) do
    finish(socket, RelationshipTypes.create_type(params, actor(socket)), gettext("Type created"))
  end

  defp save(socket, :edit, params) do
    finish(
      socket,
      RelationshipTypes.update_type(socket.assigns.type, params, actor(socket)),
      gettext("Type updated")
    )
  end

  defp finish(socket, {:ok, _type}, message) do
    {:noreply, socket |> put_flash(:info, message) |> push_navigate(to: index_path())}
  end

  defp finish(socket, {:error, %Ecto.Changeset{} = changeset}, _message) do
    {:noreply, assign_changeset(socket, Map.put(changeset, :action, :validate))}
  end

  defp actor(socket), do: [actor_uuid: Actor.uuid(socket)]

  # A new form has no key yet, which is not an error until someone tries.
  defp key_error?(%{action: nil}), do: false
  defp key_error?(changeset), do: Keyword.has_key?(changeset.errors, :key)

  defp can_manage?(changeset), do: Ecto.Changeset.get_field(changeset, :can_manage) == true
  defp mutual?(changeset), do: Ecto.Changeset.get_field(changeset, :mutual) == true

  defp between_organizations?(changeset),
    do: Ecto.Changeset.get_field(changeset, :from_kind) == "organization"

  # The two names mean different things for the two shapes: singular and plural for
  # people, each end's reading for two organizations.
  defp name_label(true, false), do: gettext("Name on the first organization's side")
  defp name_label(_between?, _mutual?), do: gettext("Name")

  defp name_placeholder(true, false), do: gettext("For example: Client of")
  defp name_placeholder(true, true), do: gettext("For example: Partner")
  defp name_placeholder(_between?, _mutual?), do: gettext("For example: Warehouse staff")

  defp what_it_is(%RelationshipType{can_manage: true}),
    do: gettext("Act for an organization and manage its people and profile.")

  defp what_it_is(%RelationshipType{can_act: true}),
    do: gettext("Act for an organization, but not manage it.")

  defp what_it_is(%RelationshipType{mutual: true}),
    do: gettext("Links two organizations, the same for both. It grants no access.")

  defp what_it_is(%RelationshipType{}),
    do: gettext("Links two organizations, each with its own name for it. It grants no access.")

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(
        :lang_data,
        get_lang_data(assigns.changeset, assigns.current_lang, assigns.multilang_enabled)
      )
      |> assign(:new?, assigns.live_action == :new)
      |> assign(:between?, between_organizations?(assigns.changeset))
      |> assign(:mutual?, mutual?(assigns.changeset))

    ~H"""
    <PhoenixKitWeb.Components.LayoutWrapper.app_layout
      socket={@socket}
      flash={@flash}
      phoenix_kit_current_scope={@phoenix_kit_current_scope}
      page_title={@page_title}
      page_heading={assigns[:page_heading]}
      page_heading_path={assigns[:page_heading_path]}
      page_section={@page_section}
      page_section_path={@page_section_path}
      page_crumbs={@page_crumbs}
      current_path={index_path()}
    >
      <div class="max-w-2xl mx-auto px-4 py-6">
        <.form for={@form} id="relationship-type-form" phx-change="validate" phx-submit="save">
          <div class="card bg-base-100 shadow-sm">
            <%!-- What the type joins comes first: the name fields below are worded by it. --%>
            <fieldset :if={@new?} class="card-body pb-0">
              <legend class="font-semibold mb-2">{gettext("What does this type join?")}</legend>
              <label class="flex items-start gap-3 py-1 cursor-pointer">
                <input
                  type="radio"
                  name="relationship_type[joins]"
                  value="person"
                  class="radio radio-sm mt-0.5"
                  checked={not @between?}
                />
                <span>
                  <span class="block">{gettext("A person and an organization")}</span>
                  <span class="block text-sm text-base-content/70">
                    {gettext("The person can act for the organization.")}
                  </span>
                </span>
              </label>
              <label class="flex items-start gap-3 py-1 cursor-pointer">
                <input
                  type="radio"
                  name="relationship_type[joins]"
                  value="organizations"
                  class="radio radio-sm mt-0.5"
                  checked={@between?}
                />
                <span>
                  <span class="block">{gettext("Two organizations")}</span>
                  <span class="block text-sm text-base-content/70">
                    {gettext("A recorded link, such as client and supplier. It grants no access.")}
                  </span>
                </span>
              </label>
            </fieldset>

            <.multilang_tabs
              multilang_enabled={@multilang_enabled}
              language_tabs={@language_tabs}
              current_lang={@current_lang}
              class="card-body pb-0 pt-4"
            />

            <.multilang_fields_wrapper
              multilang_enabled={@multilang_enabled}
              current_lang={@current_lang}
              skeleton_class="card-body pt-0"
            >
              <div class="card-body pb-0 flex flex-col gap-5">
                <.translatable_field
                  field_name="name"
                  form_prefix="relationship_type"
                  changeset={@changeset}
                  schema_field={:name}
                  multilang_enabled={@multilang_enabled}
                  current_lang={@current_lang}
                  primary_language={@primary_language}
                  lang_data={@lang_data}
                  label={name_label(@between?, @mutual?)}
                  placeholder={name_placeholder(@between?, @mutual?)}
                  required={not @type.builtin}
                  class="w-full"
                />
                <p :if={@between? and not @mutual?} class="text-sm text-base-content/70 -mt-3">
                  {gettext(
                    "Both names read before the other organization's name: \"Client of Acme\" on one page, \"Supplier of Borealis\" on the other."
                  )}
                </p>
                <.translatable_field
                  :if={not @between?}
                  field_name="inverse_name"
                  form_prefix="relationship_type"
                  changeset={@changeset}
                  schema_field={:inverse_name}
                  multilang_enabled={@multilang_enabled}
                  current_lang={@current_lang}
                  primary_language={@primary_language}
                  lang_data={@lang_data}
                  label={gettext("Name for several people")}
                  placeholder={gettext("Optional. For example: Warehouse team")}
                  class="w-full"
                />
                <.translatable_field
                  :if={@between? and not @mutual?}
                  field_name="inverse_name"
                  form_prefix="relationship_type"
                  changeset={@changeset}
                  schema_field={:inverse_name}
                  multilang_enabled={@multilang_enabled}
                  current_lang={@current_lang}
                  primary_language={@primary_language}
                  lang_data={@lang_data}
                  label={gettext("Name on the other organization's side")}
                  placeholder={gettext("For example: Supplier of")}
                  required
                  class="w-full"
                />
              </div>
            </.multilang_fields_wrapper>

            <div class="card-body flex flex-col gap-5">
              <fieldset :if={@new? and @between?}>
                <legend class="font-semibold mb-2">
                  {gettext("How do the two organizations read it?")}
                </legend>
                <label class="flex items-start gap-3 py-1 cursor-pointer">
                  <input
                    type="radio"
                    name="relationship_type[mutual]"
                    value="false"
                    class="radio radio-sm mt-0.5"
                    checked={not @mutual?}
                  />
                  <span>
                    <span class="block">{gettext("Each has its own name for it")}</span>
                    <span class="block text-sm text-base-content/70">
                      {gettext("One is a client of the other, which is its supplier.")}
                    </span>
                  </span>
                </label>
                <label class="flex items-start gap-3 py-1 cursor-pointer">
                  <input
                    type="radio"
                    name="relationship_type[mutual]"
                    value="true"
                    class="radio radio-sm mt-0.5"
                    checked={@mutual?}
                  />
                  <span>
                    <span class="block">{gettext("The same for both")}</span>
                    <span class="block text-sm text-base-content/70">
                      {gettext("Each is a partner of the other. The link has no direction.")}
                    </span>
                  </span>
                </label>
                <p class="text-sm text-base-content/70 mt-2">
                  {gettext("This can't be changed later. To change it, make a new type.")}
                </p>
              </fieldset>

              <fieldset :if={@new? and not @between?}>
                <legend class="font-semibold mb-2">
                  {gettext("What can people of this type do?")}
                </legend>
                <label class="flex items-start gap-3 py-1 cursor-pointer">
                  <input
                    type="radio"
                    name="relationship_type[can_manage]"
                    value="false"
                    class="radio radio-sm mt-0.5"
                    checked={not can_manage?(@changeset)}
                  />
                  <span>
                    <span class="block">{gettext("Act for an organization")}</span>
                    <span class="block text-sm text-base-content/70">
                      {gettext("They use the roles on their link, and nothing more.")}
                    </span>
                  </span>
                </label>
                <label class="flex items-start gap-3 py-1 cursor-pointer">
                  <input
                    type="radio"
                    name="relationship_type[can_manage]"
                    value="true"
                    class="radio radio-sm mt-0.5"
                    checked={can_manage?(@changeset)}
                  />
                  <span>
                    <span class="block">{gettext("Act for it and manage it")}</span>
                    <span class="block text-sm text-base-content/70">
                      {gettext("They can also invite and remove people and edit its profile.")}
                    </span>
                  </span>
                </label>
                <p class="text-sm text-base-content/70 mt-2">
                  {gettext("This can't be changed later. To change it, make a new type.")}
                </p>
              </fieldset>

              <div :if={not @new?}>
                <div class="font-semibold mb-1">
                  {if @type.can_act,
                    do: gettext("What people of this type can do"),
                    else: gettext("What this type is")}
                </div>
                <p>{what_it_is(@type)}</p>
                <p class="text-sm text-base-content/70 mt-1">
                  {gettext("This can't be changed. To change it, make a new type.")}
                </p>
              </div>

              <details :if={@new?} open={key_error?(@changeset)}>
                <summary class="cursor-pointer text-sm text-base-content/70">
                  {gettext("Technical key")}
                </summary>
                <div class="mt-3">
                  <.input
                    field={@form[:key]}
                    label={gettext("Key")}
                    maxlength={RelationshipType.key_max()}
                    class="font-mono"
                  />
                  <p class="text-sm text-base-content/70 mt-1">
                    {gettext(
                      "Used by code, and never shown to people. It is made from the name and can't be changed later."
                    )}
                  </p>
                </div>
              </details>

              <div class="flex justify-end gap-2">
                <.pk_link_button navigate="/admin/users/relationship-types" variant="ghost">
                  {gettext("Cancel")}
                </.pk_link_button>
                <button type="submit" class="btn btn-primary">{gettext("Save")}</button>
              </div>
            </div>
          </div>
        </.form>
      </div>
    </PhoenixKitWeb.Components.LayoutWrapper.app_layout>
    """
  end
end
