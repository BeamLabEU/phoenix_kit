defmodule PhoenixKit.Notifications.TypeOptionsTest do
  @moduledoc """
  What a type can decide for itself, as `Types` and `ChannelConfig` read it:
  channel defaults, who sees it, what the host hides. No database.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Notifications.Types
  alias PhoenixKit.Test.TypedModule

  setup do
    TypedModule.register()
    on_exit(&TypedModule.unregister/0)
  end

  defp hide(keys), do: Application.put_env(:phoenix_kit, :hidden_notification_types, keys)
  defp keys(types), do: Types.pref_keys(types)

  defp orders(fields) do
    TypedModule.types() |> hd() |> Map.merge(fields) |> List.wrap() |> TypedModule.put()
  end

  describe "the host's defaults" do
    setup do
      on_exit(fn -> Application.delete_env(:phoenix_kit, :notification_type_defaults) end)
    end

    defp host(defaults),
      do: Application.put_env(:phoenix_kit, :notification_type_defaults, defaults)

    test "decide for core's types and a module's; what is not named stays as declared" do
      host(%{
        "security" => %{"inapp" => false, "email" => true},
        "mentions" => %{"email" => true},
        "stock" => %{"telegram" => true}
      })

      refute Types.default_for("security")
      assert Types.channel_default("security", "email") == true
      assert Types.channel_default("security", "telegram") == nil

      assert Types.default_for("mentions")
      assert Types.channel_default("mentions", "email") == true

      assert Types.default_for("stock")
      assert Types.channel_default("stock", "telegram") == true

      assert Types.default_for("account")
      assert Types.channel_default("account", "email") == nil
    end

    test "the screens' types carry them" do
      host(%{"security" => %{"inapp" => false, "email" => true}})
      security = Enum.find(Types.shown(), &(&1.key == "security"))
      assert %{default: false, channel_defaults: %{"email" => true}} = security
    end

    test "a type's reach its sub-types, except where one says otherwise" do
      host(%{"orders" => %{"email" => true, "telegram" => true}})
      assert Types.channel_default("orders.confirmed", "telegram") == true
      assert Types.channel_default("orders.late", "email") == false
      assert Types.channel_default("orders", "telegram") == nil

      host(%{"orders.late" => %{"email" => true, "inapp" => false}})
      assert Types.channel_default("orders.late", "email") == true
      refute Types.default_for("orders.late")
      assert Types.default_for("orders.confirmed")
    end

    test "a stored choice wins" do
      host(%{"security" => %{"email" => true}})
      assert ChannelConfig.type_enabled?(%{}, "security", "email")

      refute ChannelConfig.type_enabled?(
               %{"types" => %{"security" => false}},
               "security",
               "email"
             )
    end

    test "an atom key is the same switch as its string, and the string wins" do
      host(%{security: %{inapp: false, email: true}, mentions: %{email: true}})

      refute Types.default_for("security")
      assert Types.channel_default("security", "email") == true
      assert Types.channel_default("mentions", "email") == true

      host(%{"security" => %{"email" => false}, security: %{email: true}})
      assert Types.channel_default("security", "email") == false

      # The same for a channel key written both ways inside one type.
      host(%{"security" => %{"email" => false, email: true}})
      assert Types.channel_default("security", "email") == false
    end

    test "a value that is no switch is ignored, with a warning" do
      host(%{"security" => %{"inapp" => "off", "email" => true}, "account" => false})

      log =
        capture_log(fn ->
          assert Types.default_for("security")
          assert Types.channel_default("security", "email") == true
          assert Types.default_for("account")
        end)

      assert log =~ ~s(notification_type_defaults for "security")
      assert log =~ ~s(notification_type_defaults for "account")
    end
  end

  describe "channel_defaults" do
    test "a sub-type takes its type's, channel by channel, and can say otherwise" do
      assert Types.channel_default("orders.confirmed", "email") == true
      assert Types.channel_default("orders.late", "email") == false
      assert Types.channel_default("orders.confirmed", "telegram") == nil
      assert Types.channel_default("stock", "email") == nil
      assert Types.channel_default("nobody's", "email") == nil
    end

    test "a type that is only its sub-types' heading has none: no switch could undo it" do
      assert Types.channel_default("orders", "email") == nil

      orders(%{actions: ["order.placed"]})
      assert Types.channel_default("orders", "email") == true
    end

    test "with nothing stored the default decides; a stored choice always wins" do
      assert ChannelConfig.type_enabled?(%{}, "orders.confirmed", "email")

      assert ChannelConfig.type_enabled?(
               %{"types" => %{"stock" => true}},
               "orders.confirmed",
               "email"
             )

      refute ChannelConfig.type_enabled?(%{}, "orders.confirmed", "telegram")
      refute ChannelConfig.type_enabled?(%{}, "stock", "email")

      off = %{"types" => %{"orders.confirmed" => false}}
      refute ChannelConfig.type_enabled?(off, "orders.confirmed", "email")

      on = %{"types" => %{"orders.late" => true}}
      assert ChannelConfig.type_enabled?(on, "orders.late", "email")
    end

    test "the type itself answers like its key" do
      [type] = Enum.filter(Types.list(), &(&1.key == "orders"))

      for line <- [type | type.sub_types], channel <- ~w(email telegram) do
        assert ChannelConfig.type_enabled?(%{}, line, channel) ==
                 ChannelConfig.type_enabled?(%{}, line.key, channel)
      end
    end

    test "what is not a map of channel => boolean is dropped, with a warning" do
      log =
        capture_log(fn ->
          orders(%{channel_defaults: %{"email" => "yes", :telegram => true, "push" => true}})
          assert Types.channel_default("orders.confirmed", "email") == nil
          assert Types.channel_default("orders.confirmed", "push") == true
        end)

      assert log =~ "channel_defaults"
    end

    test "core's own types are still off everywhere until someone switches them on" do
      TypedModule.unregister()

      for key <- Types.all_pref_keys(), channel <- ~w(email telegram push) do
        refute ChannelConfig.type_enabled?(%{}, key, channel)
      end
    end
  end

  describe "shown_to" do
    test "asks with the scope and the full key; a sub-type follows its type" do
      orders(%{shown_to: {TypedModule, :buyers_only}})

      assert "orders.confirmed" in keys(Types.shown(%{buyer?: true}))
      refute Enum.any?(keys(Types.shown(%{buyer?: false})), &String.starts_with?(&1, "orders"))
      # Registered all the same: the stored choices and the routing stay.
      assert "orders.confirmed" in Types.all_pref_keys()
    end

    test "can hide one sub-type" do
      orders(%{shown_to: {TypedModule, :not_late}})
      shown = keys(Types.shown(%{}))
      assert "orders.confirmed" in shown
      refute "orders.late" in shown
    end

    test "a sub-type that names it as nil is not asked about" do
      [confirmed, late] = hd(TypedModule.types()).sub_types

      orders(%{
        shown_to: {TypedModule, :not_late},
        sub_types: [confirmed, Map.put(late, :shown_to, nil)]
      })

      assert "orders.late" in keys(Types.shown(%{}))
    end

    test "anything but true hides: a raise, another value, a malformed callback" do
      for shown_to <- [
            {TypedModule, :shown_raises},
            {TypedModule, :shown_truthy},
            {TypedModule, :missing},
            &is_map/1
          ] do
        log =
          capture_log(fn ->
            orders(%{shown_to: shown_to})
            refute "orders" in keys(Types.shown(%{}))
          end)

        refute log =~ "held-secret"
      end
    end
  end

  describe "hidden_notification_types" do
    test "a type goes with its sub-types, from the screens only" do
      hide(["posts", "comments.reactions"])

      for shown <- [Types.shown(), Types.shown(nil), Types.without_hidden(Types.list())] do
        shown = keys(shown)
        refute Enum.any?(shown, &String.starts_with?(&1, "posts"))
        refute "comments.reactions" in shown
        assert "comments.replies" in shown
      end

      assert "posts.likes" in Types.all_pref_keys()
      assert Types.key_for_action("post.liked") == "posts.likes"
      assert "posts.likes" in keys(Types.active())
      assert Types.hidden?("posts.likes")
      refute Types.hidden?("comments.replies")
    end

    test "a heading left with nothing under it goes too" do
      hide(["comments.replies", "comments.reactions"])
      refute "comments" in keys(Types.shown())
    end

    test "nothing is hidden unless the host says so" do
      assert Types.shown() == Types.active()
    end
  end

  describe "a malformed type declaration" do
    test "actions that are not a list are dropped with a warning; the registry still builds" do
      TypedModule.put([
        %{key: "bad", label: "Bad", actions: "order.confirmed"},
        %{
          key: "bad_sub",
          label: "Bad sub",
          sub_types: [%{key: "x", label: "X", actions: 42}]
        }
      ])

      log =
        capture_log(fn ->
          types = Types.list()
          send(self(), {:types, types, Types.key_for_action("user.password_changed")})
        end)

      assert log =~ "is not a list of strings"
      assert_received {:types, types, key}

      # One module's typo costs its own actions, not the whole registry.
      assert Enum.find(types, &(&1.key == "bad")).actions == []

      assert [%{key: "bad_sub.x", actions: []}] =
               Enum.find(types, &(&1.key == "bad_sub")).sub_types

      assert key == "account"
    end
  end

  describe "the host's order (`:notification_type_order`)" do
    setup do
      on_exit(fn -> Application.delete_env(:phoenix_kit, :notification_type_order) end)
    end

    defp order(keys), do: Application.put_env(:phoenix_kit, :notification_type_order, keys)
    defp names(types), do: Enum.map(types, & &1.key)

    test "named types come first, and the rest keep their order after them" do
      before = names(Types.shown())
      order(["stock", "comments", "nothing-like-this", "orders.late"])

      assert names(Types.shown()) == ["stock", "comments"] ++ (before -- ["stock", "comments"])
      assert ["stock", "comments" | _] = names(Types.shown(nil))
    end

    test "`:rest` puts what follows it last" do
      before = names(Types.shown())
      order(["orders", :rest, "account", "orders", "security"])

      assert names(Types.shown()) ==
               ["orders"] ++
                 (before -- ["orders", "account", "security"]) ++ ["account", "security"]
    end

    test "an atom entry is read as its string key, not silently ignored" do
      before = names(Types.shown())
      order([:orders, "account"])

      assert names(Types.shown()) == ["orders", "account"] ++ (before -- ["orders", "account"])
    end

    test "sub-types keep the order they are declared in" do
      order(["orders", "orders.late"])
      assert [%{key: "orders", sub_types: subs} | _] = Types.shown()
      assert names(subs) == ["orders.confirmed", "orders.late"]
    end

    test "which type owns an action does not change" do
      TypedModule.put([
        %{key: "aa", label: "Aa", actions: ["both.claim"]},
        %{key: "zz", label: "Zz", actions: ["both.claim"]}
      ])

      list = names(Types.list())
      owner = Types.key_for_action("both.claim")
      order(["zz", :rest, "aa"])

      assert List.first(names(Types.shown())) == "zz"
      assert Types.key_for_action("both.claim") == owner
      assert names(Types.list()) == list
    end
  end
end
