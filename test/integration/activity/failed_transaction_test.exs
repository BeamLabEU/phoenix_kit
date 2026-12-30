defmodule PhoenixKit.Integration.Activity.FailedTransactionTest do
  @moduledoc """
  `Activity.log/1` and `log_many/2` after a nested transaction has rolled back
  inside the caller's one. That transaction takes no more queries: DBConnection
  answers any with "transaction rolling back" and closes the connection, which
  under the sandbox throws away everything the test wrote.
  """
  use PhoenixKit.DataCase, async: true

  import ExUnit.CaptureLog

  alias PhoenixKit.Activity
  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Test.Repo

  defp roll_back_a_nested_transaction do
    {:error, :inner} = Repo.transaction(fn -> Repo.rollback(:inner) end)
  end

  defp stored(action), do: Repo.aggregate(where(Entry, action: ^action), :count)

  for {name, call, named} <- [
        {"log/1", quote(do: Activity.log(%{action: "failed_txn.entry"})), "failed_txn.entry"},
        {"log_many/2", quote(do: Activity.log_many([%{action: "failed_txn.entry"}])), "1 entries"}
      ] do
    test "#{name} sends nothing and leaves the connection alone" do
      {:ok, _} = Activity.log(%{action: "failed_txn.before"})

      log =
        capture_log(fn ->
          assert {:error, :rollback} =
                   Repo.transaction(fn ->
                     roll_back_a_nested_transaction()
                     assert {:error, :rollback} = unquote(call)
                   end)
        end)

      assert log =~ "Activity not logged (#{unquote(named)})"
      # A closed connection would have taken this row with it.
      assert stored("failed_txn.before") == 1
      assert stored("failed_txn.entry") == 0
    end

    test "#{name} still stores in a transaction that is alive" do
      assert {:ok, {:ok, _}} = Repo.transaction(fn -> unquote(call) end)
      assert stored("failed_txn.entry") == 1
    end
  end
end
