defmodule PhoenixKit.Integration.Sitemap.IndexNowUnreachableDbTest do
  @moduledoc """
  The IndexNow job when the database cannot answer its settings reads.

  `Settings.get_setting/1` answers "unset" for a failed read, which the job took for
  "IndexNow is off": it was cancelled, and that generation's changes were never
  submitted (the next generation only compares with this one). The read now raises,
  which fails the attempt, and Oban tries again.

  `async: true` and no `$callers` are both needed to deny a process the database
  (see `PhoenixKit.Settings.UnreachableDbTest`).
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Modules.Sitemap.IndexNow
  alias PhoenixKit.Modules.Sitemap.IndexNowWorker

  defp without_db(fun) do
    Task.async(fn ->
      Process.delete(:"$callers")

      try do
        {:returned, fun.()}
      rescue
        error -> {:raised, error}
      catch
        :exit, reason -> {:exited, reason}
      end
    end)
    |> Task.await(5000)
  end

  test "current_key/0 does not answer \"off\" for a read that failed" do
    refute match?({:returned, _}, without_db(&IndexNow.current_key/0))
  end

  test "the job fails the attempt instead of cancelling" do
    job = %Oban.Job{args: %{"generation" => Ecto.UUID.generate(), "mode" => "changed"}}

    refute match?({:returned, _}, without_db(fn -> IndexNowWorker.perform(job) end))
  end
end
