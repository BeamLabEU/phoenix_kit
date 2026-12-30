defmodule PhoenixKit.Test.TypedModule do
  @moduledoc """
  A host's module with notification types of its own, for the tests of what a
  type can decide: `channel_defaults`, `shown_to`, `render` and `email`. The
  types are read from the application environment (`put/1`), and what `email/2`
  answers from `:typed_module_email`.
  """

  def module_key, do: "typed"
  def module_name, do: "Typed"
  def enabled?, do: true

  def notification_types,
    do: Application.get_env(:phoenix_kit, :typed_module_types) || types()

  @doc "A split type that is on by email for everyone, and one line without a default."
  def types do
    [
      %{
        key: "orders",
        label: "Orders",
        actions: [],
        default: true,
        channel_defaults: %{"email" => true},
        render: {__MODULE__, :render},
        email: {__MODULE__, :email},
        sub_types: [
          %{key: "confirmed", label: "Confirmed", actions: ["order.confirmed"]},
          %{
            key: "late",
            label: "Late",
            actions: ["order.late"],
            channel_defaults: %{"email" => false}
          }
        ]
      },
      %{key: "stock", label: "Stock", actions: ["stock.low"]}
    ]
  end

  def put(types), do: Application.put_env(:phoenix_kit, :typed_module_types, types)

  def register do
    PhoenixKit.ModuleRegistry.register(__MODULE__)
  end

  def unregister do
    PhoenixKit.ModuleRegistry.unregister(__MODULE__)
    Application.delete_env(:phoenix_kit, :typed_module_types)
    Application.delete_env(:phoenix_kit, :typed_module_email)
    Application.delete_env(:phoenix_kit, :hidden_notification_types)
  end

  # A line per reader, from the language it is asked in.
  def render(notification, locale) do
    number = notification.activity.metadata["number"]

    case String.split(locale, "-") do
      ["et" | _] -> %{text: "Tellimus #{number} on kinnitatud", title: "Tellimus #{number}"}
      _ -> %{text: "Order #{number} is confirmed", title: "Order #{number}"}
    end
  end

  def render_raises(_notification, _locale), do: raise("held-secret")

  def render_odd(_notification, _locale),
    do: %{text: "", title: 12, link: "https://evil.example/x", icon: "hero-truck"}

  def email(notification, user) do
    case Application.get_env(:phoenix_kit, :typed_module_email, :template) do
      :template ->
        {:template, "order_confirmed", %{"number" => notification.activity.metadata["number"]},
         defaults: %{
           subject: "Order {{number}}",
           text: "To #{user.email}: {{number}}\n{{reason}} {{settings_label}}: {{settings_url}}"
         }}

      :raise ->
        raise "held-secret"

      answer ->
        answer
    end
  end

  def buyers_only(%{buyer?: true}, "orders" <> _), do: true
  def buyers_only(_scope, _key), do: false
  def not_late(_scope, key), do: key != "orders.late"
  def shown_raises(_scope, _key), do: raise("held-secret")
  def shown_truthy(_scope, _key), do: :yes
end
