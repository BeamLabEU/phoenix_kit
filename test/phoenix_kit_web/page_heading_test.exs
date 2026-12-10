defmodule PhoenixKitWeb.PageHeadingTest do
  @moduledoc """
  `PhoenixKitWeb.PageHeading.assign_edit/3`: the tab says "Edit <name>", the
  header the name; a blank name is "Untitled" in both. Its two msgids are
  translated in every shipped locale (`en` is the source and stays empty).
  """
  use ExUnit.Case, async: true

  alias Phoenix.LiveView.Socket
  alias PhoenixKitWeb.PageHeading

  @locales ~w(de es et fr it pl ru uk zh)
  @root Path.expand("../..", __DIR__)

  defp socket, do: %Socket{assigns: %{__changed__: %{}}}

  test "names the record in the tab and the header" do
    assigns = PageHeading.assign_edit(socket(), "Copper").assigns

    assert assigns.page_title == "Edit Copper"
    assert assigns.page_heading == "Copper"
    assert assigns.page_heading_path == nil
  end

  test "carries the path to the record's page" do
    assigns = PageHeading.assign_edit(socket(), "Copper", path: "/admin/projects/1").assigns

    assert assigns.page_heading_path == "/admin/projects/1"
  end

  test "a blank or missing name is Untitled, never \"Edit \" with nothing after it" do
    for name <- [nil, "", "   "] do
      assigns = PageHeading.assign_edit(socket(), name).assigns

      assert assigns.page_title == "Edit Untitled"
      assert assigns.page_heading == "Untitled"
    end
  end

  test "trims the name" do
    assert PageHeading.display_name("  Copper ") == "Copper"
  end

  defp catalogue(path) do
    {:ok, po} = Expo.PO.parse_file(Path.join(@root, path))

    for %Expo.Message.Singular{} = message <- po.messages, into: %{} do
      {IO.iodata_to_binary(message.msgid), IO.iodata_to_binary(message.msgstr)}
    end
  end

  @msgids ["Edit %{name}", "Untitled"]

  test "default.pot has both msgids and en leaves them empty" do
    template = catalogue("priv/gettext/default.pot")
    en = catalogue("priv/gettext/en/LC_MESSAGES/default.po")

    for msgid <- @msgids do
      assert Map.has_key?(template, msgid)
      assert Map.fetch!(en, msgid) == ""
    end
  end

  for locale <- @locales do
    test "#{locale} translates both, keeping %{name}" do
      catalogue = catalogue("priv/gettext/#{unquote(locale)}/LC_MESSAGES/default.po")

      for msgid <- @msgids do
        msgstr = Map.get(catalogue, msgid)
        assert is_binary(msgstr) and msgstr != "", "#{unquote(locale)} lacks #{inspect(msgid)}"
        assert String.contains?(msgstr, "%{name}") == String.contains?(msgid, "%{name}")
      end
    end
  end
end
