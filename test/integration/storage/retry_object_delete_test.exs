defmodule PhoenixKit.Modules.Storage.RetryObjectDeleteTest do
  @moduledoc """
  A deletion whose bucket did not answer leaves the copy behind and queues a
  `RetryObjectDeleteJob` for that key and bucket. The retry deletes it under the
  same checks as the first try, keeps a key that is in use again, and gives up
  with an error log naming the key. An ordinary upload's row goes in under the
  directory lock that a deletion takes.
  """
  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.Bucket
  alias PhoenixKit.Modules.Storage.Workers.RetryObjectDeleteJob
  alias PhoenixKit.Users.Auth

  @cache :phoenix_kit_buckets_cache

  setup do
    :persistent_term.erase(@cache)
    Repo.update_all(Bucket, set: [enabled: false])
    n = System.unique_integer([:positive])
    root = Path.join(System.tmp_dir!(), "pk-retry-#{n}")

    {:ok, bucket} =
      Storage.create_bucket(%{
        name: "retry-#{n}",
        provider: "local",
        endpoint: root,
        enabled: true,
        priority: 0
      })

    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    {:ok, _first} =
      Auth.register_user(%{
        "email" => "retry-first-#{n}@example.com",
        "password" => "ValidPassword123!"
      })

    {:ok, user} =
      Auth.register_user(%{
        "email" => "retry-#{n}@example.com",
        "password" => "ValidPassword123!"
      })

    on_exit(fn ->
      :persistent_term.erase(@cache)
      File.rm_rf(root)
    end)

    %{bucket: bucket, root: root, user: user, n: n}
  end

  defp sha(content), do: :sha256 |> :crypto.hash(content) |> Base.encode16(case: :lower)

  defp upload!(user, content) do
    source = Path.join(System.tmp_dir!(), "pk-retry-src-#{System.unique_integer([:positive])}")
    File.write!(source, content)
    on_exit(fn -> File.rm(source) end)

    {result, _log} =
      with_log(fn ->
        Storage.store_file_in_buckets(source, "document", user.uuid, sha(content), "txt", "a.txt")
      end)

    {:ok, file} = result
    file
  end

  defp original_key(file), do: Storage.get_file_instance_by_name(file.uuid, "original").file_name

  # A non-empty directory where the object was: the local provider cannot
  # remove it, as a bucket that does not answer cannot.
  defp jam!(root, key) do
    path = Path.join(root, key)
    File.rm!(path)
    File.mkdir_p!(path)
    File.write!(Path.join(path, "blocker"), "x")
    path
  end

  # The copy the failed deletion left: a plain object again.
  defp unjam!(path) do
    File.rm_rf!(path)
    File.write!(path, "left behind")
  end

  defp retry_jobs do
    Repo.all(
      from(j in Oban.Job,
        where: j.worker == "PhoenixKit.Modules.Storage.Workers.RetryObjectDeleteJob"
      )
    )
  end

  defp job_struct(job, attempt \\ 1),
    do: %Oban.Job{args: job.args, attempt: attempt, max_attempts: job.max_attempts}

  defp delete!(file) do
    {result, _log} =
      with_log(fn -> Storage.delete_file_completely(file, report_left_behind: true) end)

    result
  end

  test "a bucket that did not answer keeps its copy, named in the answer, and a retry deletes it",
       ctx do
    file = upload!(ctx.user, "retry me #{ctx.n}")
    key = original_key(file)
    path = jam!(ctx.root, key)

    assert {:ok, _deleted, [name]} = delete!(file)
    assert name == ctx.bucket.name

    # The failed bucket is in the args, not looked up again at run time.
    assert [job] = retry_jobs()
    assert job.args == %{"key" => key, "bucket_uuids" => [ctx.bucket.uuid]}

    unjam!(path)
    # Even with the bucket out of the site's pool by now.
    Repo.update_all(from(b in Bucket, where: b.uuid == ^ctx.bucket.uuid), set: [enabled: false])

    assert :ok = RetryObjectDeleteJob.perform(job_struct(job))
    refute File.exists?(path)
  end

  test "a retry keeps the key when the same bytes were uploaded again meanwhile", ctx do
    content = "uploaded twice #{ctx.n}"
    file = upload!(ctx.user, content)
    key = original_key(file)
    path = jam!(ctx.root, key)

    assert {:ok, _deleted, [_]} = delete!(file)
    [job] = retry_jobs()
    File.rm_rf!(path)

    again = upload!(ctx.user, content)
    assert original_key(again) == key

    assert :ok = RetryObjectDeleteJob.perform(job_struct(job))
    assert File.read!(path) == content
  end

  test "a deleted bucket or an object already gone counts as done", ctx do
    file = upload!(ctx.user, "gone #{ctx.n}")
    path = jam!(ctx.root, original_key(file))
    assert {:ok, _deleted, [_]} = delete!(file)
    [job] = retry_jobs()

    File.rm_rf!(path)
    assert :ok = RetryObjectDeleteJob.perform(job_struct(job))

    gone = %{job | args: %{job.args | "bucket_uuids" => [UUIDv7.generate()]}}
    assert :ok = RetryObjectDeleteJob.perform(job_struct(gone))
  end

  test "the last attempt that fails logs the key at error level", ctx do
    file = upload!(ctx.user, "stuck #{ctx.n}")
    key = original_key(file)
    jam!(ctx.root, key)
    assert {:ok, _deleted, [_]} = delete!(file)
    [job] = retry_jobs()

    early =
      capture_log(fn ->
        assert {:error, _} = RetryObjectDeleteJob.perform(job_struct(job, 2))
      end)

    refute early =~ "[error]"

    log =
      capture_log(fn ->
        assert {:error, _} = RetryObjectDeleteJob.perform(job_struct(job, job.max_attempts))
      end)

    assert log =~ "[error]"
    assert log =~ key
    # A retry never queues another job.
    assert length(retry_jobs()) == 1
  end

  test "a deletion that went everywhere queues nothing and reports no bucket", ctx do
    file = upload!(ctx.user, "clean #{ctx.n}")
    assert {:ok, _deleted, []} = delete!(file)
    assert retry_jobs() == []
  end

  # The upload's row goes in under the directory lock a deletion takes, so a
  # deletion that read before the row was there cannot remove the object the
  # upload writes after it. The lock is held to the end of the transaction the
  # test runs in, so it is still in pg_locks afterwards.
  test "an ordinary upload takes the directory lock for its row", ctx do
    file = upload!(ctx.user, "locked #{ctx.n}")

    assert %{rows: [[true]]} =
             Repo.query!(
               """
               SELECT EXISTS (
                 SELECT 1 FROM pg_locks
                 WHERE locktype = 'advisory' AND pid = pg_backend_pid()
                   AND objid = ((hashtext('phoenix_kit_storage_path:' || $1)::bigint & 4294967295)::text)::oid
               )
               """,
               [file.file_path]
             )
  end

  test "a finished retry does not stand in for a new one of the same object", ctx do
    key = "aa/bb/#{ctx.n}/object.txt"

    assert :ok = RetryObjectDeleteJob.enqueue(key, [ctx.bucket])
    assert :ok = RetryObjectDeleteJob.enqueue(key, [ctx.bucket])
    assert [%{state: "available"}] = retry_jobs()

    Repo.update_all(Oban.Job, set: [state: "completed", completed_at: DateTime.utc_now()])

    assert :ok = RetryObjectDeleteJob.enqueue(key, [ctx.bucket])
    assert ["available", "completed"] = retry_jobs() |> Enum.map(& &1.state) |> Enum.sort()
  end
end
