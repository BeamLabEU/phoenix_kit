defmodule PhoenixKit.Modules.Sitemap.IndexNowWorker do
  @moduledoc """
  Submits a published sitemap generation's changed URLs to IndexNow
  (`PhoenixKit.Modules.Sitemap.IndexNow`). Queued after each publish while submissions
  are on, and once with `"mode" => "all"` when they are switched on.

  Args: `"generation"` (uuid), `"mode"` (`"changed"` or `"all"`) and `"key"` (the key it
  was queued under; a job whose key was replaced since is cancelled).

  A 200 or 202 is a success. A 403 (key not valid: another server may not have seen
  the switch yet), a 408, a 429, a 5xx or a transport error is retried, 1, 2, 4 and 8
  minutes apart (`backoff/1`).
  Any other 4xx (400 bad request, 422 URLs not of the host) is recorded and the job
  cancelled: sending it again cannot change the answer. Each
  result is recorded for the admin page. Nothing is sent while the site is noindex
  or the website password gate is on.

  A retry recomputes and sends every chunk again, the ones already accepted
  included: nothing records which chunks succeeded. IndexNow takes duplicates, so
  the cost is a few repeated requests, and `url_count` is the last attempt's.
  """

  use Oban.Worker,
    queue: :sitemap,
    max_attempts: 5,
    unique: [
      keys: [:generation, :mode, :key],
      period: :infinity,
      states: [:available, :scheduled, :executing, :retryable]
    ]

  require Logger

  alias PhoenixKit.Modules.Sitemap.IndexNow

  @receive_timeout 15_000
  @connect_timeout 5_000

  # Oban's default backoff spends the five attempts in about 90 seconds, inside
  # the five minutes a node's settings cache may still answer the old key file
  # with. 1, 2, 4, 8 minutes: the last attempt comes a quarter of an hour on.
  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: 60 * Integer.pow(2, max(attempt, 1) - 1)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"generation" => generation} = args}) do
    mode = if args["mode"] == "all", do: :all, else: :changed

    with key when is_binary(key) <- IndexNow.current_key(),
         true <- args["key"] in [nil, key] || :key_replaced do
      generation |> IndexNow.submissions(mode, key) |> submit_all(key)
    else
      :key_replaced -> {:cancel, :key_replaced}
      _ -> {:cancel, :disabled}
    end
  end

  defp submit_all([], _key), do: :ok

  defp submit_all(submissions, key) do
    hosts = submissions |> Enum.map(& &1.host) |> Enum.uniq()

    case Enum.reject(hosts, &IndexNow.key_file_routed?(key, &1)) do
      [] ->
        submissions |> Enum.map(&{&1, post(&1, key)}) |> conclude()

      unrouted ->
        IndexNow.record(%{
          "status" => "failed",
          "url_count" => 0,
          "hosts" => unrouted,
          "truncated" => false,
          "message" => "key_file_not_routed"
        })

        {:cancel, :key_file_not_routed}
    end
  end

  defp post(submission, key) do
    body = %{
      "host" => submission.host,
      "key" => key,
      "keyLocation" => submission.key_location,
      "urlList" => submission.urls
    }

    opts =
      [
        json: body,
        receive_timeout: @receive_timeout,
        connect_options: [timeout: @connect_timeout],
        retry: false
      ] ++ req_options()

    case Req.post(IndexNow.endpoint(), opts) do
      {:ok, %Req.Response{status: status}} when status in [200, 202] -> {:ok, status}
      # 403 (key not valid) too: another server may still answer the key file from a
      # settings cache that has not seen the switch yet (up to its five-minute TTL),
      # and `backoff/1` outlasts that.
      {:ok, %Req.Response{status: status}} when status in [403, 408, 429] -> {:retry, status}
      {:ok, %Req.Response{status: status}} when status in 400..499 -> {:final, status}
      {:ok, %Req.Response{status: status}} -> {:retry, status}
      {:error, error} -> {:retry, error_text(error)}
    end
  rescue
    error -> {:retry, Exception.message(error)}
  end

  defp error_text(error), do: Exception.message(error)

  defp conclude(results) do
    sent = for {submission, {:ok, _}} <- results, do: submission

    failed =
      for {submission, {kind, _} = result} <- results, kind != :ok, do: {submission, result}

    IndexNow.record(%{
      "status" => if(failed == [], do: "sent", else: "failed"),
      "url_count" => sent |> Enum.map(&length(&1.urls)) |> Enum.sum(),
      "hosts" => results |> Enum.map(fn {submission, _} -> submission.host end) |> Enum.uniq(),
      "truncated" => Enum.any?(results, fn {submission, _} -> submission.truncated end),
      "message" =>
        results
        |> Enum.map(fn {_, result} -> describe(result) end)
        |> Enum.uniq()
        |> Enum.join(", ")
    })

    cond do
      failed == [] ->
        :ok

      Enum.any?(failed, fn {_, {kind, _}} -> kind == :retry end) ->
        Logger.warning("Sitemap: IndexNow submission failed, will retry: #{inspect(failed)}")
        {:error, :indexnow_retry}

      true ->
        Logger.warning("Sitemap: IndexNow refused the submission: #{inspect(failed)}")
        {:cancel, :indexnow_refused}
    end
  end

  defp describe({_, status}) when is_integer(status), do: "HTTP #{status}"
  defp describe({_, text}), do: to_string(text)

  # `config :phoenix_kit, :sitemap_indexnow_req_options, plug: {Req.Test, ...}` in tests.
  defp req_options do
    :phoenix_kit
    |> Application.get_env(:sitemap_indexnow_req_options, [])
    |> Keyword.take([:plug])
  end
end
