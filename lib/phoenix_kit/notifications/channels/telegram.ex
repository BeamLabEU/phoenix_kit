defmodule PhoenixKit.Notifications.Channels.Telegram do
  @moduledoc """
  Telegram notification channel — delivers a user's notifications to Telegram,
  through their own bot or through the site's.

  There's nothing to configure on the notifications page: the channel
  **auto-discovers** where to send.

  ## Personal bot

  The recipient's own Telegram integration connections, and the chat(s)
  captured on them (during Test on the integration form). A personal bot wins
  over the site's: someone who set one up wants it used. Each connection carries
  a `mode`:

    * `"single"` — auto-capture locks one private chat (the owner's), so a
      stranger who messages the bot right after them is not picked up.
    * `"multi"` — every chat that has started the bot → a broadcast.

  The mode governs auto-capture only: the owner can also link a chat by id
  (a group, a channel), so `chat_ids` is not capped by it. The channel sends
  to every id on the list and does not care which kind each one is.

  ## Site bot

  When the recipient has no personal bot linked, the site's bot delivers —
  if the admin chose one (`Telegram.SiteBot`) and the recipient linked their
  chat to it (`Telegram.Linking`). The chat id is read from `config`
  (`"site_chat_id"`), and the bot comes from the site setting, never from the
  user's config: a link made to a bot that is no longer the site's bot is not
  honoured, so changing the bot cannot send one person's messages through a
  stranger's.

  A failure of the site bot itself (revoked token, deleted connection, a 401 or
  404) is transient: it hits every linked user alike, so it must not switch
  anyone's channel off. Only errors about the chat (blocked, kicked,
  deactivated, chat not found) are permanent there.

  `configured?/2` is true once the recipient has somewhere to send. Bot tokens
  are resolved owner-scoped at send time — this module never handles them.

  The `config` arg (the `notification_channel:telegram` blob) carries routing/
  cadence and, for the site bot, the linked chat.
  """

  @behaviour PhoenixKit.Notifications.Channel

  use Gettext, backend: PhoenixKitWeb.Gettext

  require Logger

  alias PhoenixKit.Integrations
  alias PhoenixKit.Integrations.Telegram, as: Client
  alias PhoenixKit.Integrations.Telegram.SiteBot
  alias PhoenixKit.Notifications.Messages
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  @impl true
  def key, do: "telegram"

  @impl true
  def label, do: gettext("Telegram")

  @impl true
  def icon, do: "hero-paper-airplane"

  @impl true
  def configured?(user_uuid, config) do
    targets(user_uuid, config) != []
  rescue
    # Cannot tell. "Yes" keeps the delivery, which reads again and is retried
    # if the database still cannot be read. Any other raise propagates to the
    # routing edge, which answers no targets for the ask, logged.
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> true
  end

  # Linked from the settings table while the site has a bot to link to: the
  # Telegram card on the person's profile settings.
  @impl true
  def connect_path do
    if SiteBot.connection_uuid(),
      do: Routes.path("/profile/settings/notifications") <> "#telegram-notifications-card"
  rescue
    _ -> nil
  end

  @impl true
  def deliver(envelope, config) do
    deliver_to(targets(envelope.recipient_uuid, config), envelope)
  end

  @impl true
  def validate_config(config) when is_map(config), do: {:ok, config}

  # --- Discovery ------------------------------------------------------------

  # `{connection_uuid, chat_id, owner}` for every place to send. The user's own
  # bot first; the site bot only when they have none.
  defp targets(user_uuid, config) when is_binary(user_uuid) do
    case personal_targets(user_uuid) do
      [] -> site_targets(config)
      personal -> personal
    end
  end

  defp targets(_user_uuid, _config), do: []

  # Every chat captured on the user's Telegram connections. Single-mode
  # connections contribute one; multi many.
  defp personal_targets(user_uuid) do
    "telegram"
    |> Integrations.list_connections(owner: {:user, user_uuid})
    |> Enum.flat_map(fn %{uuid: uuid, data: data} ->
      Enum.map(chat_ids_of(data), &{uuid, &1, {:user, user_uuid}})
    end)
  rescue
    # A database that cannot be read is not "no chat": that would lose the
    # message and switch the channel off as never set up.
    e in [DBConnection.ConnectionError, Postgrex.Error] -> reraise e, __STACKTRACE__
    _ -> []
  end

  # The chat the user linked to the site bot — and only while that is still the
  # site's bot.
  defp site_targets(config) when is_map(config) do
    with chat_id when is_binary(chat_id) and chat_id != "" <- config["site_chat_id"],
         linked when is_binary(linked) <- config["site_connection_uuid"],
         :ok <- ensure_bot_choice_readable!(),
         ^linked <- SiteBot.connection_uuid() do
      [{linked, chat_id, :system}]
    else
      _ -> []
    end
  rescue
    # A database that cannot be read is not "no chat": that would lose the
    # message and switch the channel off as never set up.
    e in [DBConnection.ConnectionError, Postgrex.Error] -> reraise e, __STACKTRACE__
    _ -> []
  end

  defp site_targets(_config), do: []

  # The cached read answers "nothing chosen" for a database that cannot be
  # read. This one says so, and fills the cache `connection_uuid/0` reads.
  defp ensure_bot_choice_readable! do
    case Settings.fetch_setting_cached(SiteBot.setting_key()) do
      {:ok, _} -> :ok
      :error -> raise DBConnection.ConnectionError, "the site bot's setting could not be read"
    end
  end

  defp chat_ids_of(data) do
    case data["chat_ids"] do
      list when is_list(list) -> list |> Enum.map(&to_string/1) |> Enum.reject(&(&1 == ""))
      _ -> []
    end
  end

  # --- Delivery -------------------------------------------------------------

  defp deliver_to([], _envelope), do: {:error, {:permanent, :not_configured}}

  # A single target (single mode / one bot, one chat): propagate the error so a
  # blocked chat soft-disables the channel.
  defp deliver_to([{uuid, chat_id, owner}], envelope) do
    case send(uuid, chat_id, owner, envelope) do
      {:ok, _} -> :ok
      {:error, reason} -> classify(reason, owner)
    end
  end

  # Several targets (multi mode / broadcast): best-effort — one blocked
  # subscriber shouldn't disable the whole channel. Telegram has no idempotency
  # key, so sending again gives a second copy to every chat that has the
  # message: a delivery is retried only while no chat got it.
  defp deliver_to(targets, envelope) do
    results =
      Enum.map(targets, fn {uuid, chat_id, owner} -> send(uuid, chat_id, owner, envelope) end)

    missed = Enum.reject(results, &match?({:ok, _}, &1))
    transient = Enum.find(missed, &transient?/1)

    cond do
      missed == [] ->
        :ok

      transient && length(missed) == length(results) ->
        {:error, reason} = transient
        classify(reason, :personal)

      transient ->
        Logger.warning(
          "[Notifications.Telegram] #{length(missed)} of #{length(results)} chat(s) not " <>
            "reached, not sent again to spare the others a second copy"
        )

        {:error, {:dropped, :partial}}

      true ->
        # Every failure was permanent (bot blocked/kicked, bad token, …). We
        # still report :ok so one dead subscriber can't disable a working
        # broadcast — but permanent failures must not look like a full success
        # in the logs, or a mis-set token is invisible forever.
        Logger.warning(
          "[Notifications.Telegram] #{length(missed)} of #{length(targets)} chat(s) " <>
            "failed permanently: " <> inspect(missed)
        )

        :ok
    end
  end

  # A send that raises is one chat not reached, whatever it raises (the token
  # is read for every chat, and a busy HTTP pool raises too): letting it out
  # would repeat the message to the chats that have it.
  defp send(uuid, chat_id, owner, envelope) do
    send_message(uuid, chat_id, owner, envelope)
  rescue
    e -> send_failed(inspect(e.__struct__))
  catch
    :exit, _reason -> send_failed("exit")
  end

  defp send_failed(kind) do
    Logger.warning("[Notifications.Telegram] send failed: #{kind}")
    {:error, :unreachable}
  end

  # Plain text with an "Open" button (Max and the boss, 2026-11-20). No
  # preview card: a link in a comment is never fetched and unfurled. A
  # button Telegram refuses (an address it calls invalid — a dev box's
  # `localhost`) is sent again without it, the link written in the text as
  # before, rather than switching the person's Telegram off.
  defp send_message(uuid, chat_id, owner, envelope) do
    case button(envelope) do
      nil ->
        Client.send_message(uuid, chat_id, body(envelope, true),
          owner: owner,
          link_preview: false
        )

      markup ->
        case Client.send_message(uuid, chat_id, body(envelope, false),
               owner: owner,
               link_preview: false,
               reply_markup: markup
             ) do
          {:error, desc} = error when is_binary(desc) ->
            if button_refused?(desc),
              do:
                Client.send_message(uuid, chat_id, body(envelope, true),
                  owner: owner,
                  link_preview: false
                ),
              else: error

          other ->
            other
        end
    end
  end

  defp button(envelope) do
    with url when is_binary(url) <- present(envelope[:url]),
         true <- String.starts_with?(url, ["https://", "http://"]) do
      label = present(envelope[:action_label]) || gettext("Open")
      %{inline_keyboard: [[%{text: String.slice(label, 0, 60), url: url}]]}
    else
      _ -> nil
    end
  end

  # Telegram's refusal of the button itself ("BUTTON_URL_INVALID", "wrong
  # HTTP URL specified" for a button) — not any error that mentions a URL
  # (a rate limit can; codex, 2026-11-20).
  defp button_refused?(desc) do
    down = String.downcase(desc)

    not String.contains?(down, "too many requests") and
      (String.contains?(down, "button_url") or String.contains?(down, "wrong http url") or
         (String.contains?(down, "button") and String.contains?(down, ["invalid", "wrong"])))
  end

  defp transient?({:error, reason}),
    do:
      match?({:error, {:transient, _}}, classify(reason, :personal)) or
        match?({:error, {:transient, _}, _}, classify(reason, :personal))

  defp transient?(_), do: false

  # Plain text (no parse_mode) so notification content can't break Telegram
  # markup: the title, the line, the quoted comment, then the setting line
  # that sent it. The link is the button, or — with no button — its own
  # line. Held to Telegram's 4,096 characters, counted as Telegram counts
  # them (UTF-16 code units, so an emoji is two), the quote cut first.
  @telegram_max 4_096

  defp body(envelope, link_in_text?) do
    overrides =
      Messages.for_message(
        envelope[:type_key],
        "telegram",
        envelope[:content_locale] || envelope[:locale]
      )

    render_body(envelope, overrides, link_in_text?)
  end

  @doc false
  def render_body(envelope, %{"text" => template}, link_in_text?),
    do: saved_body(template, envelope, link_in_text?)

  def render_body(envelope, _overrides, link_in_text?), do: default_body(envelope, link_in_text?)

  # Wording an operator saved (`PhoenixKit.Notifications.Messages`): their
  # template, every value put in as plain text in one pass, so a comment
  # holding `{{title}}` stays as written. Blank lines a missing value leaves
  # are closed up; the link is still the button (or its own line).
  defp saved_body(template, envelope, link_in_text?) do
    case fill_saved(template, envelope) do
      # Nothing left (a template of `{{quote}}` with no quote): the default
      # layout, never an empty message (codex, 2026-11-20).
      "" ->
        default_body(envelope, link_in_text?)

      filled ->
        links = [if(link_in_text?, do: present(envelope[:url])), present(envelope[:reason_url])]
        keep_links(filled, links |> Enum.reject(&is_nil/1) |> Enum.uniq())
    end
  end

  defp fill_saved(template, envelope) do
    values = %{
      "title" => envelope[:title] || "",
      "text" => envelope[:text] || "",
      "quote" => envelope[:quote] || "",
      "url" => envelope[:url] || "",
      "reason" => envelope[:reason] || "",
      "settings_url" => envelope[:reason_url] || ""
    }

    ~r/\{\{\s*([a-z_]+)\s*\}\}/
    |> Regex.replace(template, fn _whole, name -> Map.get(values, name, "") end)
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
  end

  # The link, when it is in the text, survives the cut: the text is cut to
  # leave room for it (codex, 2026-11-20).
  defp keep_links(filled, links) do
    patterns =
      Enum.map(links, fn url ->
        {url, ~r/(?:^|(?<=[\s(\[<"']))#{Regex.escape(url)}(?=$|[\s)\]>"'])/u}
      end)

    missing = for {url, pattern} <- patterns, not Regex.match?(pattern, filled), do: url
    whole = Enum.join([filled | missing], "\n\n")

    if utf16_length(whole) <= @telegram_max do
      whole
    else
      body =
        Enum.reduce(patterns, filled, fn {_, pattern}, acc -> Regex.replace(pattern, acc, "") end)

      fit([String.trim(body)], nil, links)
    end
  end

  defp default_body(%{text: text} = envelope, link_in_text?) do
    title = present(envelope[:title])
    title = if title && title != text, do: title

    head = Enum.reject([title, text], &is_nil/1)
    url = if link_in_text?, do: present(envelope[:url])
    tail = Enum.reject([url, reason_line(envelope)], &is_nil/1)

    tail_text = Enum.join(tail, "\n\n")

    if utf16_length(tail_text) > @telegram_max do
      keep_links(tail_text, Enum.reject([url, present(envelope[:reason_url])], &is_nil/1))
    else
      fit(head, present(envelope[:quote]), tail)
    end
  end

  # The tail (the link, the setting line) is always kept whole; the quote is
  # cut first, then the line itself — never past 4,096 (codex, 2026-11-20).
  defp fit(head, quote, tail) do
    join = fn parts -> parts |> Enum.reject(&is_nil/1) |> Enum.join("\n\n") end
    whole = join.(head ++ [quote] ++ tail)

    cond do
      utf16_length(whole) <= @telegram_max ->
        whole

      is_binary(quote) ->
        more = "… " <> gettext("(open it to read the rest)")
        room = @telegram_max - utf16_length(join.(head ++ ["", more] ++ tail)) - 2

        if room > 0,
          do: join.(head ++ [cut_utf16(quote, room) <> " " <> more] ++ tail),
          else: fit(head, nil, tail)

      true ->
        tail_text = join.(tail)
        reserve = if tail_text == "", do: 0, else: utf16_length(tail_text) + 2
        head_text = cut_utf16(join.(head), max(@telegram_max - reserve, 0))

        # Whatever is left over the limit (a tail longer than the message)
        # is cut too: never more than 4,096 (codex).
        [head_text, if(tail_text != "", do: tail_text)]
        |> Enum.reject(&(&1 in [nil, ""]))
        |> Enum.join("\n\n")
        |> cut_utf16(@telegram_max)
    end
  end

  @doc false
  def utf16_length(text),
    do: div(byte_size(:unicode.characters_to_binary(text, :utf8, :utf16)), 2)

  # The longest start of `text` within `max` UTF-16 units, never cutting a
  # character (or a grapheme) in two.
  @doc false
  def cut_utf16(text, max) do
    if utf16_length(text) <= max do
      text
    else
      text
      |> String.graphemes()
      |> Enum.reduce_while({"", 0}, fn g, {acc, n} ->
        len = utf16_length(g)
        if n + len > max, do: {:halt, {acc, n}}, else: {:cont, {acc <> g, n + len}}
      end)
      |> elem(0)
    end
  end

  # The setting line that sent it, and where to change it.
  defp reason_line(%{reason: reason} = envelope) when is_binary(reason) and reason != "" do
    case present(envelope[:reason_url]) do
      nil -> reason
      url -> reason <> "\n" <> url
    end
  end

  defp reason_line(_envelope), do: nil

  defp present(value) when is_binary(value) and value != "", do: value
  defp present(_), do: nil

  # Map the send client's error into the permanent/transient taxonomy.
  #
  # A permanent error soft-disables the recipient's channel. For the site bot
  # (`owner == :system`) that is only right when the failure is about THAT
  # chat — the user blocked the bot, the chat is gone, the account was
  # deactivated. A failure of the bot itself (revoked token, deleted or
  # unconfigured connection, anything Telegram says that is not about the
  # chat) hits every linked user alike: it is transient there, so nobody is
  # switched off for something an admin fixes in one place.
  defp classify(:unreachable, _owner), do: {:error, {:transient, :unreachable}}

  defp classify(reason, :system) when reason in [:not_configured, :deleted],
    do: {:error, {:transient, reason}}

  defp classify(reason, _owner) when reason in [:not_configured, :deleted],
    do: {:error, {:permanent, reason}}

  defp classify(desc, owner) when is_binary(desc) do
    down = String.downcase(desc)

    cond do
      String.contains?(down, "too many requests") ->
        {:error, {:transient, desc}, retry_after_ms(desc)}

      String.contains?(down, [
        "blocked",
        "deactivated",
        "chat not found",
        "bot can't initiate",
        "bot can’t initiate",
        "kicked",
        "forbidden",
        "have no rights",
        "not enough rights"
      ]) ->
        {:error, {:permanent, desc}}

      String.contains?(down, [
        "internal server error",
        "bad gateway",
        "gateway",
        # any 5xx (the client formats a bodyless server error as "Telegram error 5xx")
        "telegram error 5",
        "502",
        "503",
        "504"
      ]) ->
        {:error, {:transient, desc}}

      owner == :system ->
        {:error, {:transient, desc}}

      true ->
        {:error, {:permanent, desc}}
    end
  end

  defp classify(other, :system), do: {:error, {:transient, other}}
  defp classify(other, _owner), do: {:error, {:permanent, other}}

  defp retry_after_ms(desc) do
    case Regex.run(~r/retry after (\d+)/i, desc) do
      [_, seconds] -> String.to_integer(seconds) * 1000
      _ -> 1000
    end
  end
end
