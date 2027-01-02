defmodule PhoenixKitWeb.Components.SignInProviderParts do
  @moduledoc false
  # What a `PhoenixKit.SignInProvider` brings to a page: its logo, its steps, the texts of its
  # key fields. A module's code runs here, so each call is guarded: a fault shows a fallback,
  # never a broken page.

  use Phoenix.Component

  alias Phoenix.HTML.Safe
  alias Phoenix.LiveView.Rendered
  alias PhoenixKit.SignInProvider
  alias PhoenixKitWeb.Components.Core.Icon

  # For a link of a provider nobody serves here. "apple" is a name stored links may hold.
  @known_names %{
    "google" => "Google",
    "github" => "GitHub",
    "facebook" => "Facebook",
    "apple" => "Apple"
  }

  attr :provider, SignInProvider, required: true
  attr :class, :string, default: "w-5 h-5"

  def provider_icon(assigns) do
    assigns = assign(assigns, :html, static(assigns.provider, :icon, %{class: assigns.class}))

    ~H"""
    <%= if @html do %>
      {@html}
    <% else %>
      <Icon.icon name="hero-link" class={@class} />
    <% end %>
    """
  end

  attr :provider, SignInProvider, required: true
  attr :callback_url, :string, required: true

  def provider_setup(assigns) do
    parts = %{callback_url: assigns.callback_url}
    assigns = assign(assigns, :html, static(assigns.provider, :setup, parts))

    ~H"{@html}"
  end

  @doc false
  # The providers behind the ids of `PhoenixKit.Users.OAuthAvailability`, in their order. The
  # modules are not asked when there is no id: some callers are on every page.
  def providers([]), do: []

  def providers(ids) do
    served = Map.new(SignInProvider.list(), &{&1.id, &1})
    Enum.flat_map(ids, &List.wrap(served[&1]))
  end

  @doc false
  # The name of the provider a stored link names.
  def name(served, id) when is_binary(id) do
    case Enum.find(served, &(Atom.to_string(&1.id) == id)) do
      %{name: name} -> name
      nil -> Map.get(@known_names, id) || String.capitalize(id)
    end
  end

  @doc false
  def label(provider, credential), do: text(provider, credential, :label)

  @doc false
  def hint(provider, credential), do: text(provider, credential, :hint)

  # The component's own HTML, or `nil`. A `~H` body runs only when it is turned into iodata,
  # so that happens here, inside the guard.
  defp static(provider, part, assigns) do
    component = Map.fetch!(provider, part)

    case component.(Map.put(assigns, :__changed__, nil)) do
      %Rendered{} = rendered -> finished(provider, part, Safe.to_iodata(rendered))
      {:safe, iodata} -> finished(provider, part, iodata)
      _other -> failed(provider, part, "did not return a rendered template")
    end
  rescue
    error -> failed(provider, part, "raised #{inspect(error.__struct__)}")
  catch
    kind, _reason -> failed(provider, part, "failed (#{kind})")
  end

  # Called inside the guard of `static/3`: what cannot be made one string raises here and not
  # while the page is written, and bytes that are not text would break the page's connection.
  defp finished(provider, part, iodata) do
    html = IO.iodata_to_binary(iodata)

    if String.valid?(html),
      do: {:safe, html},
      else: failed(provider, part, "returned bytes that are not text")
  end

  # A label or a hint that cannot be had gives way to the field's name.
  defp text(provider, %{name: name} = credential, part) do
    value = Map.fetch!(credential, part).()

    if is_binary(value) and String.valid?(value) do
      value
    else
      failed(provider, part, "did not return a string")
      Atom.to_string(name)
    end
  rescue
    error ->
      failed(provider, part, "raised #{inspect(error.__struct__)}")
      Atom.to_string(name)
  catch
    kind, _reason ->
      failed(provider, part, "failed (#{kind})")
      Atom.to_string(name)
  end

  defp failed(provider, part, what) do
    SignInProvider.log_part_fault(provider, part, what)
    nil
  end
end
