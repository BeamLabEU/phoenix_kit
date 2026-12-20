defmodule PhoenixKit.Modules.Storage.ConcurrentDuplicateStoreTest do
  @moduledoc """
  Two stores of the same bytes by one uploader into one library, at the same
  moment: both find no copy and both insert, and the second insert hits the
  unique `user_file_checksum` index. The loser answers the winner's row as a
  duplicate instead of raising.

  The race itself cannot be staged inside the sandbox's single connection, so
  the losing insert is the constraint error Ecto raises for it. The loser
  waits for the winner's original before answering, stores the file itself
  when the winner failed and removed its row, and raises as before when the
  winner has not finished by the deadline.
  """
  use PhoenixKit.DataCase, async: false

  import PhoenixKit.Test.Fixtures

  alias PhoenixKit.Modules.Storage

  defp make_file(user_file_checksum) do
    {:ok, file} =
      Storage.create_file(%{
        original_file_name: "photo.jpg",
        file_name: "photo.jpg",
        mime_type: "image/jpeg",
        file_type: "image",
        ext: "jpg",
        file_checksum: "cs_#{System.unique_integer([:positive])}",
        user_file_checksum: user_file_checksum,
        size: 1234,
        status: "processing",
        user_uuid: user_fixture().uuid
      })

    file
  end

  defp conflict(constraint) do
    %Ecto.ConstraintError{type: :unique, constraint: constraint, message: "conflict"}
  end

  defp add_original!(file) do
    {:ok, _} =
      Storage.create_file_instance(%{
        variant_name: "original",
        file_name: "x/#{file.uuid}_original.jpg",
        mime_type: "image/jpeg",
        ext: "jpg",
        checksum: file.file_checksum,
        size: 1234,
        processing_status: "completed",
        file_uuid: file.uuid
      })
  end

  defp race(key, opts \\ [wait_ms: 0, poll_ms: 1]) do
    Storage.on_dedup_conflict(
      key,
      fn -> raise conflict("phoenix_kit_files_user_file_checksum_index") end,
      opts
    )
  end

  test "the loser answers the winner's row once its original is recorded" do
    key = "ufc_#{System.unique_integer([:positive])}"
    winner = make_file(key)
    add_original!(winner)

    assert {:ok, file, :duplicate} = race(key, [])
    assert file.uuid == winner.uuid
  end

  test "a winner unfinished at the deadline is left alone: the loser raises" do
    key = "ufc_#{System.unique_integer([:positive])}"
    make_file(key)

    assert_raise Ecto.ConstraintError, fn -> race(key) end
  end

  test "when the winner failed and its row is gone, the loser stores the file itself" do
    key = "ufc_#{System.unique_integer([:positive])}"
    parent = self()

    result =
      Storage.on_dedup_conflict(key, fn ->
        if Process.get(:tried) do
          send(parent, :stored_again)
          {:ok, :stored}
        else
          Process.put(:tried, true)
          raise conflict("phoenix_kit_files_user_file_checksum_index")
        end
      end)

    assert result == {:ok, :stored}
    assert_received :stored_again
  end

  test "another unique index is not mistaken for the dedup key" do
    key = "ufc_#{System.unique_integer([:positive])}"
    make_file(key)

    assert_raise Ecto.ConstraintError, fn ->
      Storage.on_dedup_conflict(key, fn ->
        raise conflict("phoenix_kit_files_short_code_index")
      end)
    end
  end

  test "a second conflict after the winner went is raised, not looped" do
    assert_raise Ecto.ConstraintError, fn ->
      race("ufc_missing_#{System.unique_integer([:positive])}")
    end
  end

  test "a store that succeeds is passed through untouched" do
    assert Storage.on_dedup_conflict("unused", fn -> {:ok, :file} end) == {:ok, :file}
  end
end
