defmodule PhoenixKitWeb.Components.Core.ModalCloseAskTest do
  @moduledoc """
  Render tests for `<.modal>`'s `close_guard={:ask}` — the confirmation
  dialog rendered next to the dialog it guards, for the `PkDialog` hook to
  open — for the `unsaved` attribute, and for `on_close` given as
  `Phoenix.LiveView.JS` commands, which that confirmation is built on.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import Phoenix.Component, only: [sigil_H: 2]
  import PhoenixKitWeb.Components.Core.Modal, only: [modal: 1, confirm_modal: 1, close_ask: 1]
  import PhoenixKitWeb.Components.Core.ResizableModal, only: [resizable_modal: 1]

  alias Phoenix.LiveView.JS

  defp dialogs(html), do: html |> LazyHTML.from_fragment() |> LazyHTML.query("dialog")

  defp attr(html, selector, name) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute(name)
    |> List.first()
  end

  test "nothing changes for a dialog that does not ask: the nudge guard, no question" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.modal show={true} on_close="close" id="plain">
        body
      </.modal>
      """)

    assert attr(html, "#plain", "data-close-guard") == "confirm"
    assert attr(html, "#plain", "data-close-event") == "close"
    assert attr(html, "#plain", "data-close-js") == nil
    assert attr(html, "#plain", "data-unsaved") == nil
    assert Enum.count(dialogs(html)) == 1
    refute html =~ "close-ask"
  end

  test "close_guard={:ask} renders the question next to the dialog, closed and never patched" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.modal show={true} on_close="close" id="plan" close_guard={:ask}>
        body
      </.modal>
      """)

    assert attr(html, "#plan", "data-close-guard") == "ask"
    assert attr(html, "#plan", "data-close-event") == "close"

    # Next to the guarded dialog, not inside it (its placement classes would
    # restyle the box), under a wrapper LiveView leaves alone.
    assert attr(html, "#plan + #plan-close-ask-root", "phx-update") == "ignore"
    assert attr(html, "#plan #plan-close-ask", "id") == nil
    question = "#plan-close-ask-root > dialog#plan-close-ask"
    assert attr(html, question, "phx-hook") == "PkDialog"
    assert attr(html, question, "data-show") == "false"

    # It answers in the browser: commands, no event for the server.
    assert attr(html, question, "data-close-event") == nil
    assert attr(html, question, "data-close-js") =~ "pk:close-ask-stay"

    [stay, leave] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#plan-close-ask .modal-action button")
      |> LazyHTML.attribute("phx-click")

    # Dispatched on the guarded dialog, which the question is not inside of.
    assert stay =~ "pk:close-ask-stay" and stay =~ "[id=" and stay =~ "plan"
    assert leave =~ "pk:close-ask-leave" and leave =~ "[id=" and leave =~ "plan"

    # Two long labels wrap on a narrow screen instead of leaving the box.
    assert attr(html, "#plan-close-ask .modal-action", "class") =~ "flex-wrap"

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#plan-close-ask .modal-action button")
           |> LazyHTML.attribute("id") == ["plan-close-ask-cancel", "plan-close-ask-confirm"]

    text =
      html |> LazyHTML.from_fragment() |> LazyHTML.query("#plan-close-ask") |> LazyHTML.text()

    assert text =~ "Unsaved changes"
    assert text =~ "The data entered in this window will be lost."
    assert text =~ "Stay"
    assert text =~ "Close without saving"
  end

  test "the question is in the viewer's language" do
    assigns = %{}

    html =
      Gettext.with_locale(PhoenixKitWeb.Gettext, "et", fn ->
        rendered_to_string(~H"""
        <.modal show={true} on_close="close" id="plan" close_guard={:ask}>
          body
        </.modal>
        """)
      end)

    text =
      html |> LazyHTML.from_fragment() |> LazyHTML.query("#plan-close-ask") |> LazyHTML.text()

    assert text =~ "Salvestamata muudatused"
    assert text =~ "Sulge salvestamata"
    refute text =~ "Close without saving"
  end

  test "a kept-in-DOM dialog carries its question while closed" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.modal show={false} keep_in_dom on_close="close" id="kept" close_guard={:ask}>
        body
      </.modal>
      """)

    assert attr(html, "#kept", "data-show") == "false"
    assert attr(html, "#kept + #kept-close-ask-root #kept-close-ask", "data-show") == "false"
  end

  test "unsaved is the server's word, rendered only when true" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.modal show={true} on_close="a" id="dirty" unsaved={true}>body</.modal>
      <.modal show={true} on_close="b" id="clean" unsaved={false}>body</.modal>
      """)

    assert attr(html, "#dirty", "data-unsaved") == "true"
    assert attr(html, "#clean", "data-unsaved") == nil
  end

  test "the resizable modal takes both and renders the same question" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.resizable_modal show={true} on_close="close" id="letter" close_guard={:ask} unsaved={true}>
        body
      </.resizable_modal>
      """)

    assert attr(html, "#letter", "data-close-guard") == "ask"
    assert attr(html, "#letter", "data-unsaved") == "true"

    assert attr(html, "#letter + #letter-close-ask-root > #letter-close-ask", "data-show") ==
             "false"
  end

  test "a hand-written dialog takes the question inside" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <dialog id="own" class="modal" phx-hook="PkDialog" data-show="client" data-close-guard="ask">
        <div class="modal-box">body</div>
        <.close_ask id="own" />
      </dialog>
      """)

    assert attr(html, "#own > #own-close-ask-root > #own-close-ask", "data-close-js") =~ "own"
  end

  test "on_close as commands is rendered for the hook to run, and needs an id" do
    assigns = %{close: JS.dispatch("my:closed")}

    html =
      rendered_to_string(~H"""
      <.modal show={true} on_close={@close} id="local">body</.modal>
      """)

    assert attr(html, "#local", "data-close-event") == nil
    assert attr(html, "#local", "data-close-js") =~ "my:closed"

    assert_raise ArgumentError, ~r/explicit `id`/, fn ->
      rendered_to_string(~H"""
      <.modal show={true} on_close={@close}>body</.modal>
      """)
    end
  end

  test "a confirm modal with event names is rendered as before" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.confirm_modal show={true} on_confirm="go" on_cancel="stop" />
      """)

    assert attr(html, "#pk-modal-stop", "data-close-event") == "stop"
    assert attr(html, "#pk-modal-stop", "data-close-js") == nil

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.query(".modal-action button")
           |> LazyHTML.attribute("phx-click") == ["stop", "go"]

    closed =
      rendered_to_string(~H"""
      <.confirm_modal show={false} on_confirm="go" on_cancel="stop" />
      """)

    assert Enum.empty?(dialogs(closed))
  end
end
