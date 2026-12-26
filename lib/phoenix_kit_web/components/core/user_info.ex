defmodule PhoenixKitWeb.Components.Core.UserInfo do
  @moduledoc """
  Provides user information display components.

  These components handle user-related data display including roles,
  statistics, avatars, and user counts. All components are designed to work
  with PhoenixKit's user and role system.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Modules.Storage.URLSigner
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.AvatarCrop
  alias PhoenixKit.Users.AvatarShape
  alias PhoenixKit.Users.Role
  alias PhoenixKit.Users.Roles

  # Gradient colors for avatar fallback (15 variants)
  @gradients [
    "from-red-400 to-pink-500",
    "from-orange-400 to-red-500",
    "from-amber-400 to-orange-500",
    "from-yellow-400 to-amber-500",
    "from-lime-400 to-green-500",
    "from-green-400 to-emerald-500",
    "from-emerald-400 to-teal-500",
    "from-teal-400 to-cyan-500",
    "from-cyan-400 to-sky-500",
    "from-sky-400 to-blue-500",
    "from-blue-400 to-indigo-500",
    "from-indigo-400 to-violet-500",
    "from-violet-400 to-purple-500",
    "from-purple-400 to-fuchsia-500",
    "from-fuchsia-400 to-pink-500"
  ]

  @doc """
  Displays user avatar with cascading fallback sources.

  Avatar sources are checked in priority order:
  1. Uploaded avatar (custom_fields["avatar_file_uuid"]) - PhoenixKit Storage
  2. OAuth avatar (custom_fields["oauth_avatar_url"]) - Google/GitHub/etc
  3. Gravatar - by email hash (with d=404 for fallback detection)
  4. Gradient initials - colored background based on email hash; the letters
     come from the name the page shows (`name`, else the user's display
     name), two of them: "Anna Kask" → "AK", a single name → its first
     letter. The email is used only when the account has no name at all.

  ## Attributes
  - `user` - User struct with email and optional custom_fields
  - `size` - Avatar size: "xs" (w-6), "sm" (w-8), "md" (w-10), "lg" (w-12), "card" (w-16, a grid card's header), "xl" (w-40). Defaults to "sm"
  - `class` - Additional CSS classes
  - `name` - The name shown beside the avatar, when it is not the user's own
    display name (a staff record's name, an organization's): the letters
    are taken from it, so they match what the reader sees
  - `peek` - Show the picture larger while the pointer is over it (lists of
    small avatars). The preview floats above the page, placed by
    `phoenix_kit_admin.js` (it shows on admin and dashboard pages, where that
    file loads; elsewhere the avatar is shown as usual), so a scrolling table
    does not clip it. Only an avatar
    with a picture gets one: enlarged initials show nothing new.
  - `shape` - An `AvatarShape` key to draw in; defaults to the site's shape
    (Settings → Users → Avatars). A border or ring on a masked shape is
    masked away along its curves (`AvatarShape.masked?/1`).
  - `gravatar` - Whether a person without a picture of their own may be shown
    their Gravatar (default `true`). A Gravatar URL carries a hash of the
    email, so pass `false` where the viewer may not see the email.

  ## Examples

      <.user_avatar user={user} />
      <.user_avatar user={user} size="lg" />
      <.user_avatar user={user} size="xs" class="ring ring-primary" />
  """
  attr :user, :map, required: true
  attr :size, :string, default: "sm"
  attr :class, :string, default: ""
  attr :name, :string, default: nil
  attr :shape, :string, default: nil
  attr :peek, :boolean, default: false
  attr :gravatar, :boolean, default: true

  # The size the hover preview is drawn at, in CSS pixels; phoenix_kit_admin.js
  # (AvatarPeek) draws it at the same size.
  @peek_px 176

  def user_avatar(assigns) do
    email = get_email(assigns.user)

    %{source: avatar_result, url: avatar_url, crop: crop} =
      picture(assigns.user, assigns.size, assigns.gravatar)

    peek_url = if assigns.peek, do: peek_url(avatar_result, crop, email)

    size_classes = size_classes(assigns.size)
    gradient = gradient_for_email(email)
    initial = initials_for(assigns.name, assigns.user)

    assigns =
      assigns
      |> assign(:avatar_url, avatar_url)
      |> assign(:peek_url, peek_url)
      |> assign(:crop_style, crop && AvatarCrop.img_style(crop))
      |> assign(:shape_class, AvatarShape.class(assigns.shape || AvatarShape.current()))
      |> assign(:size_classes, size_classes)
      |> assign(:gradient, gradient)
      |> assign(:initial, initial)

    ~H"""
    <div
      class={["avatar", if(@avatar_url, do: "", else: "placeholder")]}
      data-avatar-peek={@peek_url}
    >
      <div
        data-avatar-frame={@peek_url && true}
        class={[
          @shape_class,
          "overflow-hidden relative flex items-center justify-center",
          if(@avatar_url, do: "bg-neutral", else: ["bg-gradient-to-br", @gradient]),
          "text-white font-bold",
          @size_classes,
          @class
        ]}
      >
        <%= if @avatar_url do %>
          <%!-- Fallback initials (always rendered, shown when image fails) --%>
          <span
            class={[
              "absolute inset-0 flex items-center justify-center",
              "bg-gradient-to-br",
              @gradient
            ]}
            data-fallback="true"
          >
            {@initial}
          </span>
          <%!-- Image overlay (hides fallback when loaded successfully).
               With a stored crop the geometry arrives as an inline style;
               without one, classic object-cover. One tag either way, so
               future img attributes cannot drift between branches. --%>
          <img
            src={@avatar_url}
            alt={gettext("Avatar")}
            style={@crop_style}
            class={unless @crop_style, do: "absolute inset-0 w-full h-full object-cover"}
            data-pk-img-error="hide"
          />
        <% else %>
          <span>{@initial}</span>
        <% end %>
      </div>
    </div>
    """
  end

  # A person's picture, by the one rule every face follows (`user_avatar`,
  # `person_chip`, `avatar_brief`): an uploaded file (with its crop), the
  # OAuth provider's picture, Gravatar, or none. A stored crop only applies
  # to the uploaded file it was made against: OAuth and Gravatar pictures
  # have no variants and no crop.
  defp picture(user, size, gravatar?) do
    source = get_avatar_source(user, size, gravatar?)

    crop =
      case source do
        {:storage, _file_id, _variant} -> AvatarCrop.from_user(user)
        _ -> nil
      end

    url =
      case source do
        {:storage, file_id, variant} ->
          # A zoomed crop shows only part of the source, so it may need a
          # bigger variant than the box alone would: the geometry is free,
          # the sharpness has to come from somewhere.
          variant =
            if crop,
              do: AvatarCrop.variant_for(box_px(size), crop["zoom"], crop["ar"]),
              else: variant

          URLSigner.signed_url(file_id, variant)

        {:url, url} ->
          url

        {:gravatar, url} ->
          url

        nil ->
          nil
      end

    %{source: source, url: url, crop: crop}
  end

  # The hover preview loads a picture sized for itself; the small avatar's
  # would be blurry at that size. Enlarged initials show nothing new: nil.
  defp peek_url({:storage, file_id, _variant}, crop, _email) do
    variant =
      if crop,
        do: AvatarCrop.variant_for(@peek_px, crop["zoom"], crop["ar"]),
        else: AvatarCrop.variant_for(@peek_px)

    URLSigner.signed_url(file_id, variant)
  end

  defp peek_url({:gravatar, _url}, _crop, email), do: gravatar_url(email, @peek_px * 2)
  defp peek_url({:url, url}, _crop, _email), do: url
  defp peek_url(nil, _crop, _email), do: nil

  # Avatar source resolution (cascading priority)
  defp get_avatar_source(user, size, gravatar?) do
    cond do
      # 1. Custom uploaded avatar (highest priority)
      avatar_file_uuid = get_avatar_file_uuid(user) ->
        {:storage, avatar_file_uuid, storage_size(size)}

      # 2. OAuth avatar (Google/GitHub/etc)
      oauth_url = get_oauth_avatar_url(user) ->
        {:url, oauth_url}

      # 3. Gravatar (will try to load, fallback on error)
      email = gravatar? && get_email(user) ->
        {:gravatar, gravatar_url(email, gravatar_pixel_size(size))}

      # 4. No avatar sources available
      true ->
        nil
    end
  end

  defp get_avatar_file_uuid(nil), do: nil

  defp get_avatar_file_uuid(%{custom_fields: %{"avatar_file_uuid" => file_id}})
       when is_binary(file_id) and file_id != "",
       do: file_id

  defp get_avatar_file_uuid(_user), do: nil

  defp get_oauth_avatar_url(nil), do: nil

  defp get_oauth_avatar_url(%{custom_fields: %{"oauth_avatar_url" => url}})
       when is_binary(url) and url != "",
       do: url

  defp get_oauth_avatar_url(_user), do: nil

  defp get_email(nil), do: nil
  defp get_email(%{email: email}) when is_binary(email) and email != "", do: email
  defp get_email(_), do: nil

  # Gravatar URL generation
  # Using d=blank returns a transparent image when no Gravatar exists,
  # allowing the fallback initials to show through
  defp gravatar_url(email, pixel_size) do
    hash =
      :crypto.hash(:md5, String.downcase(String.trim(email)))
      |> Base.encode16(case: :lower)

    "https://www.gravatar.com/avatar/#{hash}?s=#{pixel_size}&d=blank"
  end

  defp gravatar_pixel_size(size) do
    case size do
      "xs" -> 48
      "sm" -> 64
      "md" -> 80
      "lg" -> 96
      "card" -> 128
      "xl" -> 320
      _ -> 64
    end
  end

  # The CSS box each size renders into, for picking a variant that stays
  # sharp under the crop's zoom (2x displays assumed).
  defp box_px(size) do
    case size do
      "xs" -> 24
      "sm" -> 32
      "md" -> 40
      "lg" -> 48
      "card" -> 64
      "xl" -> 160
      _ -> 32
    end
  end

  # Size classes for the avatar container
  defp size_classes(size) do
    case size do
      "xs" -> "w-6 h-6 text-[10px]"
      "sm" -> "w-8 h-8 text-xs"
      "md" -> "w-10 h-10 text-sm"
      "lg" -> "w-12 h-12 text-base"
      "card" -> "w-16 h-16 text-xl"
      "xl" -> "w-40 h-40 text-5xl"
      _ -> "w-8 h-8 text-xs"
    end
  end

  # Storage size for PhoenixKit Storage. The settings page's "xl" preview
  # was the reported blur: it used to load the 150px thumbnail into a 160px
  # (320px on 2x displays) circle. It gets "medium" (800px) like the admin
  # form always did.
  defp storage_size(size) do
    case size do
      "xs" -> "small"
      "sm" -> "small"
      "md" -> "medium"
      "lg" -> "medium"
      "card" -> "medium"
      "xl" -> "medium"
      _ -> "small"
    end
  end

  # Gradient color based on email hash (consistent per user)
  defp gradient_for_email(nil), do: Enum.at(@gradients, 0)

  defp gradient_for_email(email) when is_binary(email) do
    index = :erlang.phash2(email, length(@gradients))
    Enum.at(@gradients, index)
  end

  # The letters on an avatar without a picture: from the name the page shows,
  # else the user's display name, else the email (an account with no name).
  defp initials_for(name, user) do
    case initials(name) do
      "" -> user |> user_name() |> initials() |> blank_to("?")
      letters -> letters
    end
  end

  defp user_name(%User{} = user), do: User.display_name(user)

  defp user_name(%{} = user) do
    full =
      [Map.get(user, :first_name), Map.get(user, :last_name)]
      |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
      |> Enum.join(" ")

    # An organization is its name. A managed one's `email` is an `.invalid`
    # placeholder, so only its contact address may stand in for a name.
    managed? = Map.get(user, :managed_by_members) == true
    org? = managed? or Map.get(user, :account_type) == "organization"
    email = if managed?, do: Map.get(user, :contact_email), else: Map.get(user, :email)

    cond do
      org? and present?(Map.get(user, :organization_name)) -> user.organization_name
      full != "" -> full
      present?(Map.get(user, :name)) -> Map.get(user, :name)
      present?(Map.get(user, :username)) -> Map.get(user, :username)
      present?(email) -> email |> String.split("@") |> hd()
      true -> nil
    end
  end

  defp user_name(_), do: nil

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp blank_to("", fallback), do: fallback
  defp blank_to(text, _fallback), do: text

  @doc """
  The letters an avatar without a picture shows for `name`: the first
  letter of its first and of its last word ("Anna Kask" → "AK",
  "Anna-Liisa Kask" → "AK", "anna.kask" → "AK"), one letter for a single
  word ("Max" → "M"), "" for no name. Upper-cased, whole graphemes.

      iex> PhoenixKitWeb.Components.Core.UserInfo.initials("Anna Kask")
      "AK"

      iex> PhoenixKitWeb.Components.Core.UserInfo.initials("max")
      "M"
  """
  @spec initials(String.t() | nil) :: String.t()
  def initials(name) when is_binary(name) do
    words =
      name
      |> String.split(~r/[\s._]+/u, trim: true)
      |> Enum.map(&String.replace(&1, ~r/^[^\p{L}\p{N}]+/u, ""))
      |> Enum.reject(&(&1 == ""))

    case words do
      [] -> ""
      [one] -> one |> String.first() |> String.upcase()
      [first | rest] -> String.upcase(String.first(first) <> String.first(List.last(rest)))
    end
  end

  def initials(_), do: ""

  @doc """
  A person as a small chip: their face and name, one piece on a line of
  text. THE look for a person in running text and in lists of people: a
  mention (`<.mention_text>`), a task's assignees, a reviewer — so a tag
  and an assignee read the same.

  * Sits on the text's baseline (the name lines up with the words around
    it, the face is centred on it) and never makes the line taller: sizes
    are in `em`, so it follows the text it is in.
  * Neutral colour, never underlined, even inside markup that styles
    every `<a>` as a link (a rendered description).
  * Spans only: inside a `<p>` a `<div>` would close the paragraph.
  * The face is the person's picture by the same rule as `user_avatar/1`
    (uploaded, with its crop; the OAuth provider's; Gravatar for viewers with the users permission), else
    initials: one person looks the same in a chip, a list and a card (Max,
    2026-11-26). Public surfaces show a name only and never reach here
    (`mention_text/1` withholds the chip there).
  * With `uuid`, the chip carries `data-mention-user`: a click opens the
    person's card (`phoenix_kit.js`); modifier clicks follow `href`.

  ## Examples

      <.person_chip person={@user} />
      <.person_chip person={@user} name="Anna" href={@profile_path} />
      <.person_chip uuid={uuid} name="Gone Person" />
  """
  attr :scope, :any, default: nil, doc: "viewer scope for email-derived pictures"

  attr :person, :any,
    default: nil,
    doc: "a user (or a map with the user's fields); nil for a name only"

  attr :name, :string, default: nil, doc: "the name shown; defaults to the person's display name"
  attr :uuid, :string, default: nil, doc: "the user's uuid: the click opens their card"
  attr :href, :string, default: nil, doc: "a link (followed on a modifier click, or without JS)"
  attr :class, :any, default: nil
  attr :rest, :global

  def person_chip(assigns) do
    name = assigns.name || person_name(assigns.person) || ""
    uuid = assigns.uuid || (is_map(assigns.person) && Map.get(assigns.person, :uuid)) || nil

    assigns =
      assign(assigns,
        shown: name,
        uuid: uuid,
        face: avatar_brief(assigns.person, name, assigns.scope),
        chip_class: [
          "pk-person-chip inline-flex items-baseline gap-[0.3em] max-w-full rounded-full",
          "bg-base-200 pr-[0.5em] align-baseline font-medium whitespace-nowrap",
          "no-underline! text-base-content!",
          assigns.href && "hover:bg-base-300",
          uuid && "cursor-pointer",
          assigns.class
        ]
      )

    ~H"""
    <a
      :if={@href}
      href={@href}
      class={@chip_class}
      data-mention-user={@uuid}
      data-card-error={@uuid && gettext("Couldn't load this person.")}
      data-card-profile={@uuid && gettext("Open profile")}
      {@rest}
    ><.chip_face face={@face} /><span class="truncate">{@shown}</span></a><span
      :if={!@href}
      class={@chip_class}
      data-mention-user={@uuid}
      data-card-error={@uuid && gettext("Couldn't load this person.")}
      role={@uuid && "button"}
      tabindex={@uuid && "0"}
      {@rest}
    ><.chip_face face={@face} /><span class="truncate">{@shown}</span></span>
    """
  end

  attr :face, :map, required: true

  defp chip_face(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class={[
        "relative inline-flex self-center size-[1.35em] shrink-0 items-center justify-center",
        "overflow-hidden rounded-full bg-gradient-to-br font-bold text-white",
        @face.gradient
      ]}
    ><span class="text-[0.6em] leading-none">{@face.initials}</span><img
      :if={@face.url}
      src={@face.url}
      alt=""
      style={@face[:style]}
      class={unless @face[:style], do: "absolute inset-0 h-full w-full object-cover"}
      data-pk-img-error="remove"
    /></span>
    """
  end

  @doc """
  Several people as a small overlapping stack of faces, "+N" for the rest:
  who is assigned, who is editing, who reviewed. THE look for a group of
  people; a single person in text is `person_chip/1`.

  * Spans only (fits in a `<p>`), no JS of its own, no inline handlers.
  * A face is the person's picture by the rule of every face (`user_avatar/1`:
    uploaded with its crop, the OAuth provider's, Gravatar), else their
    initials on the user's gradient. A person without an account
    (`user: nil`) shows the initials of `name` on a neutral circle.
  * `people` takes users (`%User{}` or a map of a user's fields) and
    `%{user: user | nil, name: name | nil, uuid: uuid | nil}` entries,
    mixed. `name` wins over the user's display name; `uuid` defaults to the
    user's.
  * People with the same `uuid` count once (the first entry wins); entries
    without a uuid are kept as given.
  * The first `max` people are shown. "+N" counts the rest
    (`length(people) - max`). `extra`, when given, replaces that count: it
    is the whole "+N", the number of people not drawn as a face. Use it when
    the list is already trimmed (pass at most `max` people, or the ones past
    `max` are neither drawn nor counted); `extra={0}` never shows a "+N".
  * `tooltip` puts the names in a native `title` ("Anna, Ben and 2
    others"); the same text is the group's accessible name either way.
    Faces without a name count among the others; when nobody shown has a
    name it reads "3 people".
  * `drawer` adds `data-people="uuid,…"` (every person given, not only the
    faces shown), so a click, Enter or Space opens the side drawer with each
    person's card (`phoenix_kit.js`). Off by default.
  * Gravatar (an email hash) only for a `scope` with the users permission,
    like `person_chip/1`; `gravatar` true/false overrides that.

  Modules that must also run on an older core feature-detect it:
  `function_exported?(PhoenixKitWeb.Components.Core.UserInfo, :user_avatar_group, 1)`
  (after `Code.ensure_loaded?/1`).

  ## Examples

      <.user_avatar_group people={@editors} scope={@phoenix_kit_current_scope} />
      <.user_avatar_group people={@assignees} max={3} size="sm" drawer />
      <.user_avatar_group people={Enum.take(@editors, 4)} extra={@editor_count - 4} />
  """
  attr :people, :list, required: true, doc: "users and/or `%{user:, name:, uuid:}` maps"
  attr :max, :integer, default: 4, doc: "faces shown at most"

  attr :extra, :integer,
    default: nil,
    doc: "the whole \"+N\" when the caller trimmed the list; nil counts the people past `max`"

  attr :size, :string, default: "xs", values: ~w(xs sm md)
  attr :scope, :any, default: nil, doc: "viewer scope for email-derived pictures"
  attr :gravatar, :boolean, default: nil, doc: "overrides the scope's Gravatar gate"
  attr :tooltip, :boolean, default: true, doc: "the names in a native `title`"
  attr :drawer, :boolean, default: false, doc: "a click opens every person's card"
  attr :class, :any, default: nil
  attr :rest, :global

  def user_avatar_group(assigns) do
    people =
      assigns.people
      |> List.wrap()
      |> Enum.map(&group_person/1)
      |> Enum.reject(&is_nil/1)
      |> uniq_people()

    limit = max(assigns.max, 0)
    shown = Enum.take(people, limit)
    extra = max(assigns.extra || length(people) - limit, 0)

    gravatar? =
      if is_nil(assigns.gravatar),
        do: Scope.has_module_access?(assigns.scope, "users"),
        else: assigns.gravatar

    label = group_label(shown, extra)
    uuids = people |> Enum.map(& &1.uuid) |> Enum.filter(&present?/1)
    drawer? = assigns.drawer and uuids != []

    assigns =
      assign(assigns,
        faces: Enum.map(shown, &group_face(&1, assigns.size, gravatar?)),
        extra_count: extra,
        label: label,
        people_attr: drawer? && Enum.join(uuids, ","),
        drawer?: drawer?,
        size_classes: size_classes(assigns.size),
        overlap: group_overlap(assigns.size)
      )

    ~H"""
    <span
      :if={@faces != [] or @extra_count > 0}
      class={[
        "pk-avatar-group inline-flex items-center shrink-0 align-middle",
        @overlap,
        @drawer? && "cursor-pointer",
        @class
      ]}
      title={@tooltip && @label}
      aria-label={@label}
      role={if @drawer?, do: "button", else: "img"}
      tabindex={@drawer? && "0"}
      data-people={@people_attr}
      {@rest}
    ><span
      :for={face <- @faces}
      aria-hidden="true"
      class={[
        "relative inline-flex shrink-0 items-center justify-center overflow-hidden rounded-full",
        "ring-2 ring-base-100 font-bold leading-none",
        face.user? && ["bg-gradient-to-br text-white", face.gradient],
        !face.user? && "bg-base-300 text-base-content/70",
        @size_classes
      ]}
    ><span>{face.initials}</span><img
      :if={face.url}
      src={face.url}
      alt=""
      style={face.style}
      class={unless face.style, do: "absolute inset-0 h-full w-full object-cover"}
      data-pk-img-error="remove"
    /></span><span
      :if={@extra_count > 0}
      aria-hidden="true"
      class={[
        "inline-flex shrink-0 items-center justify-center rounded-full",
        "bg-base-200 text-base-content/70 ring-2 ring-base-100 font-medium leading-none",
        @size_classes
      ]}
    >+{@extra_count}</span></span>
    """
  end

  # One entry of `people`, whatever its shape: %{user:, name:, uuid:}.
  defp group_person(%User{} = user),
    do: %{user: user, name: User.display_name(user), uuid: user.uuid}

  defp group_person(%{user: user} = entry) when is_map(user) or is_nil(user) do
    name = Map.get(entry, :name)
    name = if present?(name), do: name, else: user_name(user)
    uuid = Map.get(entry, :uuid) || (is_map(user) && Map.get(user, :uuid)) || nil
    %{user: user, name: name, uuid: uuid}
  end

  defp group_person(%{} = user),
    do: %{user: user, name: user_name(user), uuid: Map.get(user, :uuid)}

  defp group_person(_), do: nil

  defp group_face(%{user: nil, name: name}, _size, _gravatar?) do
    %{user?: false, url: nil, style: nil, gradient: nil, initials: blank_to(initials(name), "?")}
  end

  defp group_face(%{user: user, name: name}, size, gravatar?) do
    %{url: url, crop: crop} = picture(user, size, gravatar?)

    %{
      user?: true,
      url: url,
      style: crop && AvatarCrop.img_style(crop),
      gradient: gradient_for_email(get_email(user)),
      initials: initials_for(name, user)
    }
  end

  # One face per uuid (the first entry wins); entries without a uuid stay.
  defp uniq_people(people) do
    {kept, _seen} =
      Enum.reduce(people, {[], MapSet.new()}, fn person, {kept, seen} ->
        cond do
          not present?(person.uuid) -> {[person | kept], seen}
          MapSet.member?(seen, person.uuid) -> {kept, seen}
          true -> {[person | kept], MapSet.put(seen, person.uuid)}
        end
      end)

    Enum.reverse(kept)
  end

  # The group's accessible name (and title): the shown faces' names, the
  # unnamed faces and the hidden "+N" counted together as "others". Never
  # empty: with no name at all it is "3 people".
  defp group_label(shown, extra) do
    names = shown |> Enum.map(& &1.name) |> Enum.filter(&present?/1)
    others = length(shown) - length(names) + extra

    cond do
      names == [] ->
        ngettext("%{count} person", "%{count} people", others)

      others == 0 ->
        Enum.join(names, ", ")

      true ->
        ngettext("%{names} and %{count} other", "%{names} and %{count} others", others,
          names: Enum.join(names, ", ")
        )
    end
  end

  defp group_overlap("sm"), do: "-space-x-2"
  defp group_overlap("md"), do: "-space-x-2.5"
  defp group_overlap(_), do: "-space-x-1.5"

  defp person_name(%User{} = user), do: User.display_name(user)
  defp person_name(%{} = person), do: user_name(person)
  defp person_name(_), do: ""

  @doc """
  The pieces of a person's small avatar, for places that draw it
  themselves (`person_chip/1`, the `@` suggestion list in the browser):
  `%{url: url | nil, style: css | nil, initials: "AK", gradient: "from-… to-…"}`.

  `url` is the person's picture by the same rule as `user_avatar/1`: an
  uploaded file, the OAuth provider's picture, Gravatar (which answers a
  transparent image when there is none, so the initials behind it show).
  Gravatar embeds an email hash and requires a viewer scope with the users permission.
  `style` places an uploaded picture by its stored crop (an absolutely
  positioned `<img>` in a `relative overflow-hidden` frame); nil means
  `object-cover`. Set it through the style API in a script, not as an
  attribute, so a policy without inline style attributes still applies it.
  """
  @spec avatar_brief(map() | nil, String.t() | nil, Scope.t() | nil) :: %{
          url: String.t() | nil,
          style: String.t() | nil,
          initials: String.t(),
          gradient: String.t()
        }
  def avatar_brief(user, name \\ nil, scope \\ nil) do
    %{url: url, crop: crop} = picture(user, "xs", Scope.has_module_access?(scope, "users"))

    %{
      url: url,
      style: crop && AvatarCrop.img_style(crop),
      initials: initials_for(name, user),
      gradient: gradient_for_email(get_email(user))
    }
  rescue
    _ ->
      %{
        url: nil,
        style: nil,
        initials: initials_for(name, user),
        gradient: gradient_for_email(nil)
      }
  end

  @doc """
  Displays user's primary role name.

  The primary role is determined as the first role in the user's roles list.
  If the user has no roles, displays "No role".

  ## Attributes
  - `user` - User struct with preloaded roles
  - `class` - CSS classes

  ## Examples

      <.primary_role user={user} />
      <.primary_role user={user} class="font-semibold" />
  """
  attr :user, :map, required: true
  attr :class, :string, default: ""

  def primary_role(assigns) do
    ~H"""
    <span class={@class}>
      {get_primary_role_name(@user)}
    </span>
    """
  end

  @doc """
  Displays users count for a specific role.

  Retrieves the count from role statistics map and displays it.
  If no count is found for the role, displays 0.

  ## Attributes
  - `role` - Role struct with id
  - `stats` - Map with role statistics (role_uuid => count)

  ## Examples

      <.users_count role={role} stats={@role_stats} />
      <.users_count role={role} stats={@role_stats} />
  """
  attr :role, :map, required: true
  attr :stats, :map, required: true

  def users_count(assigns) do
    ~H"""
    <span class="font-medium">
      {Map.get(@stats, @role.name, 0)}
    </span>
    """
  end

  # Private helpers

  defp get_primary_role_name(user) do
    case user.roles do
      [] -> gettext("No role")
      [%Role{} = role | _] -> Roles.display_name(role)
      _ -> gettext("No role")
    end
  end
end
