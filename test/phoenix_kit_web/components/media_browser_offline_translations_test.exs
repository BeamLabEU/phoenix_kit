defmodule PhoenixKitWeb.Components.MediaBrowserOfflineTranslationsTest do
  @moduledoc """
  Media offline (the account menu's "Go offline", the dialog, the download's
  messages, the media settings, the page working offline) is written in every
  shipped language, with every placeholder kept.
  """
  use ExUnit.Case, async: true

  @locales ~w(de es et fr it pl ru uk zh)

  @msgids [
    "Offline",
    "Downloading “%{name}” for offline use: %{done} of %{total}",
    "“%{name}” is available offline on this device.",
    "“%{name}” is not ready offline yet: %{count} files could not be downloaded. Try again to finish.",
    "“%{name}” is not ready offline yet. Try again to finish.",
    "The page has changed. Reload it and try the download again.",
    "“%{name}” has too many pages to keep offline: %{count}; the limit is %{max}.",
    "“%{name}” is not ready offline: this site’s scripts come from another address that does not let them be checked (CORS headers). Ask the site’s administrator.",
    "Not enough space on this device: it needs %{need}, and %{free} is free.",
    "Too many photos to keep offline: %{count}; the limit is %{max}.",
    "Too large to keep offline: %{size}; the limit is %{max}.",
    "The download could not start. Check the connection and try again.",
    "This browser cannot keep files offline.",
    "Stop",
    "“%{name}” was removed from this device.",
    "On this device since %{when}. Downloading again updates it.",
    "Make available offline",
    "Downloads the photos of “%{name}” and their drawings to this device, to open them with no connection.",
    "Only this folder",
    "Remove from this device",
    "No photos",
    "This folder cannot be made available offline.",
    "Folders available offline",
    "Anyone who can open a folder in Media can download its photos and their drawings to their device, to look at and mark them with no connection. Needs the offline mode of the site to be on.",
    "Most photos in an offline folder",
    "A folder with more photos than this (its subfolders included, when they are asked for) cannot be made available offline (1 to %{max}).",
    "Largest offline folder (MB)",
    "What one offline folder may download to a device, at most (1 to %{max} MB). The device also checks its own free space first.",
    "Preparing “%{name}” for offline use: %{done} of %{total}",
    "No connection. Changes are kept on this device.",
    "Changes not sent yet: %{count}",
    "Back online. Sending the changes made offline: %{count}",
    "The changes made offline were sent.",
    "Some changes could not be sent yet. They stay on this device.",
    "This needs a connection.",
    "This picture was not downloaded for offline use.",
    "Go offline",
    "Not available on this page yet",
    "Keep this page for use with no connection"
  ]

  @plurals [
    {"With its %{count} subfolder", "With its %{count} subfolders"},
    {"%{count} photo, %{size}", "%{count} photos, %{size}"}
  ]

  defp placeholders(text),
    do: ~r/%\{(\w+)\}/ |> Regex.scan(text) |> Enum.map(fn [_, k] -> k end) |> Enum.sort()

  # `{:ok, _}` only for a translation found in the catalog, never the
  # msgid fallen back to; placeholders filled with their own names, so one a
  # translation lost is caught too.
  defp bindings(msgid), do: msgid |> placeholders() |> Map.new(&{String.to_atom(&1), "<#{&1}>"})

  test "every message is translated, its placeholders kept" do
    for locale <- @locales, msgid <- @msgids do
      b = bindings(msgid)

      assert {:ok, text} = PhoenixKitWeb.Gettext.lgettext(locale, "default", nil, msgid, b),
             "#{locale}: #{msgid}"

      refute text =~ "%{", "#{locale}: #{msgid}"
      for {k, v} <- b, do: assert(text =~ v, "#{locale} lost #{k}: #{msgid}")
    end
  end

  test "the plurals, in every form of every language" do
    for locale <- @locales, {one, many} <- @plurals, n <- [1, 2, 5, 21] do
      assert {:ok, text} =
               PhoenixKitWeb.Gettext.lngettext(locale, "default", nil, one, many, n, %{
                 size: "<size>"
               }),
             "#{locale} #{n}: #{one}"

      assert text =~ "#{n}", "#{locale} #{n}: #{one}"
      refute text =~ "%{", "#{locale} #{n}: #{one}"
    end
  end
end
