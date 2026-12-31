defmodule PhoenixKit.Modules.Storage.AnnotationThumbnailJob do
  @moduledoc """
  Background (re)generation of a file's baked annotated thumbnail.

  Debounced: jobs are unique per `file_uuid` *while they have not started*
  (scheduled / available / retryable) and enqueued with a short delay, so a
  burst of annotation edits collapses into a single render. The job reads the
  *current* annotations at run time.

  A running job is deliberately not one of them: it may have read the shapes
  before this edit, so the edit queues another. The two can publish in either
  order, which is why a refresh reads the shapes again after publishing
  (`AnnotationThumbnail.refresh/1`).

  Crucially, `:completed` is **not** a unique state: once a regen finishes, the
  next edit enqueues a fresh one. (Oban's default unique states include
  `:completed`, which would throttle regens to one per `period` per file and
  silently drop edits made inside that window — the symptom being "my new shape
  didn't show up until I drew another one.")
  """
  # The not-yet-started states. Leaving `:executing` and above all `:completed`
  # out is the point: neither a running nor a finished regen may dedup the next
  # edit's enqueue. Written out, without `:suspended`: an Oban schema older than
  # version 14 has no such state and the insert would fail
  # (`PhoenixKit.ObanSchema`).
  @unique_states [:available, :scheduled, :retryable]

  use Oban.Worker,
    queue: :file_processing,
    max_attempts: 3,
    unique: [period: 120, keys: [:file_uuid], states: @unique_states]

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.AnnotationThumbnail
  alias PhoenixKit.Modules.Storage.Libraries

  # Seconds to wait before rendering, letting a flurry of edits settle.
  @debounce_seconds 8

  @doc """
  Enqueue a debounced annotated-thumbnail refresh for `file_uuid`.

  Best-effort: never raises (so it can't break the annotation-save path even if
  Oban isn't running). Returns `:ok` regardless.
  """
  def enqueue(file_uuid) when is_binary(file_uuid) do
    if AnnotationThumbnail.enabled_for_file_uuid?(file_uuid) and
         not Libraries.managed?(Storage.get_file(file_uuid)) do
      %{file_uuid: file_uuid}
      |> new(schedule_in: @debounce_seconds)
      |> Oban.insert()
    end

    :ok
  rescue
    _ -> :ok
  catch
    # A dead pool exits rather than raises (the soft-failure rule needs both).
    :exit, _ -> :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"file_uuid" => file_uuid}}) do
    case AnnotationThumbnail.refresh(file_uuid) do
      {:ok, _} ->
        # Both outcomes (fresh bake, variant removed) change what grids
        # should show — let open UIs swap the thumbnail without a reload.
        Storage.broadcast_file_thumbnail_updated(file_uuid)
        :ok

      # A managed library's file is never baked on.
      {:error, :managed} ->
        {:cancel, :managed}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
