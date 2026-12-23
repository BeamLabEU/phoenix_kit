defmodule PhoenixKit.Notifications.DigestWorkerTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias PhoenixKit.Notifications.Channels.Email
  alias PhoenixKit.Notifications.DigestWorker
  alias PhoenixKit.Test.DeliverRaisingChannel
  alias PhoenixKit.Test.RaisingChannel
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.Auth.User

  defp user(locale) do
    %User{
      uuid: "00000000-0000-7000-8000-000000000001",
      custom_fields: if(locale, do: %{"preferred_locale" => locale}, else: %{})
    }
  end

  describe "digest_envelope/4" do
    test "renders the digest sentence in the recipient's locale" do
      # An Oban worker process starts on the default locale, so the catalogue
      # translations these strings carry only reach the recipient if the text
      # is built inside their locale — the envelope resolves it either way.
      envelope = DigestWorker.digest_envelope(user("ru"), "comments", 3, "daily")

      assert envelope.locale == "ru"
      assert envelope.text =~ "У вас"
      refute envelope.text =~ "You have"
    end

    test "a full dialect narrows to the base locale gettext knows" do
      envelope = DigestWorker.digest_envelope(user("ru-RU"), "comments", 1, "hourly")

      assert envelope.locale == "ru"
      assert envelope.content_locale == "ru-RU"
      refute envelope.text =~ "You have"
    end

    test "no preference falls back to the default locale, not a crash" do
      envelope = DigestWorker.digest_envelope(user(nil), "comments", 2, "weekly")

      assert envelope.locale == nil
      assert envelope.content_locale == "en"
      assert envelope.text =~ "You have"
    end

    test "the type's label is in the recipient's locale too" do
      envelope = DigestWorker.digest_envelope(user("et"), "security", 2, "daily")

      assert envelope.text =~ "turvalisus"
      refute envelope.text =~ "security"
    end

    test "the locale switch does not leak into the calling process" do
      before = Gettext.get_locale(PhoenixKitWeb.Gettext)
      DigestWorker.digest_envelope(user("ru"), "comments", 1, "daily")

      assert Gettext.get_locale(PhoenixKitWeb.Gettext) == before
    end
  end

  describe "job_window/2 and the digest key" do
    @first ~U[2026-12-02 10:00:00Z]

    defp job(opts), do: struct!(%Oban.Job{args: %{"cadence" => "hourly"}}, opts)

    defp key_of(job, user_uuid \\ "user-a") do
      DigestWorker.digest_source_uuid(
        user_uuid,
        "comments.replies",
        "hourly",
        DigestWorker.job_window(job, "hourly")
      )
    end

    test "the key does not move when Oban reschedules the job over a window boundary" do
      inserted = job(inserted_at: @first, scheduled_at: @first)
      # A retry, a snooze or a manual retry rewrites `scheduled_at`; `inserted_at` stays.
      retried = job(inserted_at: @first, scheduled_at: DateTime.add(@first, 4000, :second))
      retried_far = job(inserted_at: @first, scheduled_at: DateTime.add(@first, 90_000, :second))

      assert key_of(retried) == key_of(inserted)
      assert key_of(retried_far) == key_of(inserted)
    end

    test "a job inserted in the next window has another key" do
      inserted = job(inserted_at: @first, scheduled_at: @first)
      next = job(inserted_at: DateTime.add(@first, 3600, :second), scheduled_at: @first)

      refute key_of(next) == key_of(inserted)
    end

    test "inserted at any moment of a window, the key is the same" do
      early = job(inserted_at: ~U[2026-12-02 10:00:00Z])
      late = job(inserted_at: ~U[2026-12-02 10:59:59Z])

      assert key_of(early) == key_of(late)
    end

    test "a job that was never inserted falls back to scheduled_at" do
      assert DigestWorker.job_window(job(scheduled_at: ~U[2026-12-02 10:20:00Z]), "hourly") ==
               @first
    end
  end

  describe "deliverable_channel?/3" do
    test "a module channel that fails in configured?/2 is not deliverable, and does not raise" do
      log =
        capture_log(fn ->
          refute DigestWorker.deliverable_channel?(RaisingChannel, %{}, "u")
        end)

      assert log =~ "RaisingChannel.configured?/2 failed"
    end

    test "a healthy module channel is deliverable; a disabled config is not" do
      assert DigestWorker.deliverable_channel?(SpecChannel, %{}, "u")
      refute DigestWorker.deliverable_channel?(SpecChannel, %{"enabled" => false}, "u")
    end

    test "a core channel is asked directly, as before" do
      assert DigestWorker.deliverable_channel?(Email, %{}, "u")
    end
  end

  describe "deliver_guarded/3" do
    setup do
      Application.put_env(:phoenix_kit, :spec_channel_listener, self())
      on_exit(fn -> Application.delete_env(:phoenix_kit, :spec_channel_listener) end)

      %{envelope: DigestWorker.digest_envelope(user("en"), "comments", 2, "hourly")}
    end

    test "a channel that raises in deliver/2 is logged by class only and answers {:failed, _}",
         %{envelope: e} do
      log =
        capture_log(fn ->
          assert {:failed, "RuntimeError"} =
                   DigestWorker.deliver_guarded(DeliverRaisingChannel, e, %{})
        end)

      assert log =~ "DeliverRaisingChannel failed to deliver a digest"
      # The exception's message can carry data (a token, an address): it stays out.
      refute log =~ "deliver failed"
    end

    test "the healthy channel after a failing one is still delivered", %{envelope: e} do
      capture_log(fn -> DigestWorker.deliver_guarded(DeliverRaisingChannel, e, %{}) end)

      assert :ok = DigestWorker.deliver_guarded(SpecChannel, e, %{})
      assert_received {:spec_delivered, %{recipient_uuid: "00000000-0000-7000-8000-000000000001"}}
    end
  end
end
