defmodule PhoenixKitWeb.ResumableUpload do
  @moduledoc """
  Resumable, chunked uploads for LiveView, in one file: a `Plug` that receives
  the pieces, the store that keeps the partial file, and the `external:`
  function that hands a LiveView upload to them.

  The upload manager (`PhoenixKitWeb.Components.Core.UploadManager`) uses it
  to pause a file and carry on from where it stopped, and to carry on after a
  dropped connection or a reloaded page. Without it, LiveView's own uploader
  sends a file in one go and a stopped file starts again from the beginning.
  It is optional: an upload that does not name `external:` is unchanged.

  ## Using it

      # mount
      socket
      |> allow_upload(:photos,
        accept: :any,
        max_entries: 100,
        auto_upload: true,
        external: PhoenixKitWeb.ResumableUpload.external(),
        progress: &handle_progress/3
      )
      |> PhoenixKitWeb.Components.Core.UploadManager.attach()

      # template
      <.upload_manager id="photos" upload={@uploads.photos} resumable />

      # progress callback: the meta has the assembled file's `path`
      PhoenixKitWeb.ResumableUpload.consume(socket, entry, fn %{path: path} ->
        File.cp!(path, dest)
        {:ok, dest}
      end)

  The router must reach the plug. PhoenixKit does this itself; anywhere else:

      forward "/uploads", PhoenixKitWeb.ResumableUpload

  and `external/1` takes `base: "/uploads"` to match. The endpoint's
  `Plug.Parsers` must let an `application/octet-stream` body through
  (`pass: ["*/*"]`, which `mix phx.new` sets up).

  ## How a file travels

  `external/1` runs when LiveView registers an entry. It names the upload
  after the signed-in user and the file's name, size and modified time, so
  *the same file picked again is the same upload*, and signs a token for it.
  The browser asks the plug how much it already has (`GET`), sends the rest in
  chunks (`PATCH` with the byte offset they start at), and finishes when the
  server holds every byte. A chunk is written only if it starts exactly where
  the file ends, so a repeated or late chunk cannot corrupt it; the answer to
  a wrong offset is `409` with the right one. The file's bytes are kept in
  `dir/0`; a partial file nobody touches for a day is swept away.

  Once `consume/3` has handed a file over, a small marker is left for a week
  (`taken?/2`) and the partial file goes. A browser that kept its own copy,
  and whose page closed before it heard the file had arrived, asks the marker
  before it sends the copy again. A new upload of the same file removes it.

  ## Security

  Every request carries the token (`x-upload-token`), which names the upload,
  its size and its owner and expires after a day. The plug does nothing else
  for a request without a good one, never writes past the declared size, and
  reads at most `#{div(16_777_216, 1_048_576)} MiB` per request.
  """

  @behaviour Plug

  import Plug.Conn

  require Logger

  alias PhoenixKit.Utils.Routes

  @salt "phoenix_kit resumable upload"
  @token_max_age 86_400
  @chunk_size 2 * 1_048_576
  @max_chunk 16 * 1_048_576
  @keep_seconds 86_400
  @done_keep_seconds 7 * 86_400
  @sweep_every_seconds 600
  @uploader "PkChunked"

  # --------------------------------------------------------------------------
  # LiveView side
  # --------------------------------------------------------------------------

  @doc """
  The function for `allow_upload(..., external: ...)`.

  Options:

    * `:owner` — `(socket -> term | nil)`, who the upload belongs to. Defaults
      to the signed-in PhoenixKit user's uuid. No owner, no upload.
    * `:base` — the URL the plug is mounted at. Defaults to PhoenixKit's own
      route.
    * `:chunk_size` — bytes per request (default #{@chunk_size}).
  """
  @spec external(keyword()) :: (map(), Phoenix.LiveView.Socket.t() ->
                                  {:ok | :error, map(), term()})
  def external(opts \\ []) do
    fn entry, socket ->
      case owner(socket, opts) do
        nil ->
          {:error, %{reason: "unauthorized"}, socket}

        owner ->
          sweep_now_and_then()
          id = upload_id(owner, entry)
          # Picked or sent again: whatever was taken before is not this one.
          File.rm(done_path(id))

          token =
            Phoenix.Token.sign(socket.endpoint, @salt, %{
              id: id,
              size: entry.client_size,
              owner: to_string(owner)
            })

          meta = %{
            uploader: @uploader,
            id: id,
            url: base(opts) <> "/" <> id,
            token: token,
            chunk_size: Keyword.get(opts, :chunk_size, @chunk_size),
            offset: received(id, entry.client_size),
            path: part_path(id)
          }

          {:ok, meta, socket}
      end
    end
  end

  @doc """
  `Phoenix.LiveView.consume_uploaded_entry/3` for an entry that came through
  `external/1`: the assembled file is deleted once `fun` returns `{:ok, _}`
  (it has been copied or stored by then), kept on `{:postpone, _}`.

  The path `fun` is given is the entry's own name for that file: a cancel of
  the upload does not take the file from under it. After `{:postpone, _}` the
  path stays readable until `release/1` of that meta, a later `consume/3` of
  the entry that returns `{:ok, _}`, or the sweep a day later. It is removed
  when `fun` returns `{:ok, _}` or raises, exits or throws.

  `{:postpone, {:error, _}}` says the save failed: a path given out by that
  call is removed too, so do not keep it or pass it on. The partial file stays
  for another try, and so does a path an earlier call gave out.

  For such an entry it is the browser that says the file is done, so `fun`
  runs only when the server holds every declared byte. Otherwise the entry
  is dropped, `fun` is not called, the partial file is kept (picked again,
  the file carries on from it) and the answer is
  `{:error, :incomplete_upload}`. That happens when the same file (the same
  name, size and date, so the same upload) was in flight twice and the other
  entry was consumed first, or when a client claims a finish it did not send.
  """
  def consume(socket, entry, fun) when is_function(fun, 1) do
    Phoenix.LiveView.consume_uploaded_entry(socket, entry, fn meta ->
      # The lock is held to count the bytes, not while `fun` runs: storing may
      # take minutes, and a cancel must not wait for it.
      case holding(meta, fn -> claim(meta, entry, fun) end) do
        {:claimed, name, made} -> run_claimed(meta, name, made, fun)
        {:done, result} -> result
      end
    end)
  end

  # `fun` over the entry's own name for its file. The name outlives a
  # `{:postpone, _}`, as the caller may read it later, and not a failure:
  # an exception, or a `{:postpone, {:error, _}}`.
  defp run_claimed(meta, name, made, fun) do
    claimed = %{meta | path: name}

    try do
      fun.(claimed)
    catch
      kind, reason ->
        # A name an earlier call gave out is still its caller's.
        if made == :new, do: File.rm(name)
        :erlang.raise(kind, reason, __STACKTRACE__)
    else
      {:ok, _} = result ->
        mark_taken(meta)
        release(claimed)
        result

      {:postpone, {:error, _}} = result ->
        if made == :new, do: File.rm(name)
        result

      result ->
        result
    end
  end

  defp claim(%{uploader: @uploader, path: path} = meta, entry, fun) when is_binary(path) do
    name = "#{path}.#{entry.uuid || entry.ref}.taking"

    cond do
      # Given out before and kept: the same name again, also after a cancel.
      assembled?(%{meta | path: name}, entry) ->
        File.touch(name)
        whole_or_gone(meta, name, :kept, entry)

      assembled?(meta, entry) ->
        claim_assembled(meta, name, entry, fun)

      true ->
        {:done, {:ok, {:error, :incomplete_upload}}}
    end
  end

  # LiveView's own upload: its file is not this module's to guard.
  defp claim(meta, _entry, fun), do: {:done, hand_over(meta, fun)}

  defp claim_assembled(%{path: path} = meta, name, entry, fun) do
    case second_name(path, name) do
      :ok ->
        whole_or_gone(meta, name, :new, entry)

      # The file went between the look at it and the link.
      {:error, :enoent} ->
        {:done, {:ok, {:error, :incomplete_upload}}}

      {:error, reason} ->
        Logger.warning(
          "ResumableUpload: no hard link (#{inspect(reason)}), an upload is stored under its lock"
        )

        {:done, hand_over(meta, fun)}
    end
  end

  # Looked at again under the name `fun` will read. The lock keeps this module
  # off the file, not whatever else clears the directory, and touching a name
  # that is gone begins an empty file there.
  defp whole_or_gone(meta, name, made, entry) do
    if assembled?(%{meta | path: name}, entry) do
      {:claimed, name, made}
    else
      File.rm(name)
      {:done, {:ok, {:error, :incomplete_upload}}}
    end
  end

  # A hard link: the same bytes under a name that a cancel of the upload does
  # not remove. Touched first, so the sweep counts its age from now.
  defp second_name(path, name) do
    with :ok <- File.touch(path), do: File.ln(path, name)
  end

  # Which file a name stands for.
  defp identity(path) do
    with {:ok, %{inode: inode, major_device: major, minor_device: minor}} <- File.stat(path),
         do: {:ok, {inode, major, minor}}
  end

  defp hand_over(meta, fun) do
    result = fun.(meta)

    if match?({:ok, _}, result) do
      mark_taken(meta)
      release(meta)
    end

    result
  end

  # LiveView takes an external upload's progress from the browser, so the
  # bytes are counted here. Any other upload's file is LiveView's own.
  defp assembled?(%{uploader: @uploader, path: path}, %{client_size: size})
       when is_binary(path) do
    match?({:ok, %{size: ^size}}, File.stat(path))
  end

  defp assembled?(_meta, _entry), do: true

  @doc """
  Deletes the assembled file named by a consumed entry's meta.

  For a path `consume/3` gave out, that is the given name and the upload's own
  partial file, so nothing of the upload is left. A partial file a new upload
  has put there since is not touched.
  """
  def release(%{uploader: @uploader, path: path} = meta) when is_binary(path) do
    if inside_dir?(path), do: holding(meta, fn -> remove(path) end)
    :ok
  end

  def release(_meta), do: :ok

  # A name `consume/3` gave out stands for the upload's own file too, unless a
  # cancel and a new upload have put another one there since.
  defp remove(path) do
    with [upload, _given] <- String.split(Path.basename(path), ".part.", parts: 2),
         own = Path.join(Path.dirname(path), upload <> ".part"),
         {:ok, file} <- identity(path),
         {:ok, ^file} <- identity(own) do
      File.rm(own)
    end

    File.rm(path)
  end

  # An upload that is not resumable has a file of LiveView's own.
  defp holding(%{uploader: @uploader, path: path}, fun) when is_binary(path),
    do: locked(path, fun)

  defp holding(_meta, fun), do: fun.()

  # Whoever writes, removes or hands over a partial file holds this. A chunk is
  # checked against the file's length and then added to its end: a file removed
  # in between would be begun again in the middle, and could still reach the
  # declared size, with the wrong bytes.
  #
  # The lock is this node's only: the file is on this node's disk, and a
  # cluster-wide lock would cost a round trip to every node for each chunk.
  defp locked(path, fun) do
    [upload | _] = String.split(Path.basename(path), ".part", parts: 2)
    :global.trans({{__MODULE__, upload}, self()}, fun, [node()])
  end

  @doc """
  Whether the server has already taken this person's file, the one named by
  `client_name`, `client_size` and `client_last_modified` (an upload entry's
  fields, or the same three in a map of strings): its bytes were handed over
  by `consume/3` and it has not been picked or sent again since.

  A browser that kept its own copy of a file in case the transfer was cut
  short asks this before sending the copy again — the page it was told on may
  have gone before the news arrived.

  The marker belongs to the file, not to the browser's copy, so a copy picked
  AFTER the file was taken must not be judged by it: `age_ms` is how long ago
  the browser's copy was picked, and only a marker written since then counts.
  Without it (a copy that does not say) any marker counts.

  The marker is a file in this node's temporary directory (`dir/0`), as the
  partial files are. On another node, or after that directory is wiped, a
  taken file is not known to be: the browser's copy is sent again.
  """
  def taken?(owner, fields, age_ms \\ nil) when is_map(fields) do
    case File.stat(done_path(upload_id(to_string(owner), fields)), time: :posix) do
      {:ok, %{mtime: written}} -> written_since?(written, age_ms)
      _ -> false
    end
  end

  # Whole seconds: a marker written in the second the copy was picked counts.
  defp written_since?(_written, age_ms) when not is_integer(age_ms) or age_ms < 0, do: true

  defp written_since?(written, age_ms),
    do: (written + 1) * 1000 > System.os_time(:millisecond) - age_ms

  @doc """
  Whether `fun` (an upload config's `external`) is the one `external/1` builds:
  a closure defined in this module.
  """
  def external?(fun) when is_function(fun),
    do: Function.info(fun, :module) == {:module, __MODULE__}

  def external?(_fun), do: false

  @doc """
  Whether an entry `consume/3` answered `{:error, :incomplete_upload}` for lost
  nothing: the same file was handed over twice and the other entry took it
  (`taken?/3`, for the signed-in user). There is nothing to tell them then.
  """
  def taken_by_another_entry?(socket, entry) do
    case socket.assigns[:phoenix_kit_current_user] do
      %{uuid: owner} -> taken?(owner, entry)
      _ -> false
    end
  end

  # A marker, not a copy: kept for as long as the browser may keep its own.
  defp mark_taken(%{uploader: @uploader, id: id}) when is_binary(id) do
    with :ok <- File.mkdir_p(dir()),
         :ok <- File.write(done_path(id), "") do
      :ok
    else
      {:error, reason} ->
        Logger.warning("ResumableUpload: could not mark an upload as taken (#{inspect(reason)})")
    end
  end

  defp mark_taken(_meta), do: :ok

  defp done_path(id), do: Path.join(dir(), id <> ".done")

  defp owner(socket, opts) do
    case Keyword.get(opts, :owner) do
      fun when is_function(fun, 1) ->
        fun.(socket)

      _ ->
        case socket.assigns[:phoenix_kit_current_user] do
          %{uuid: uuid} -> uuid
          _ -> nil
        end
    end
  end

  defp base(opts) do
    case Keyword.get(opts, :base) do
      nil -> Routes.path("/api/resumable-uploads")
      base -> String.trim_trailing(base, "/")
    end
  end

  # The same file from the same person is the same upload.
  defp upload_id(owner, entry) do
    :crypto.hash(
      :sha256,
      Enum.join(
        [owner, entry.client_name, entry.client_size, entry.client_last_modified],
        "\0"
      )
    )
    |> Base.encode16(case: :lower)
    |> binary_part(0, 40)
  end

  # --------------------------------------------------------------------------
  # Store
  # --------------------------------------------------------------------------

  @doc "The directory partial files are kept in."
  def dir do
    Application.get_env(:phoenix_kit, :resumable_upload_dir) ||
      Path.join(System.tmp_dir!(), "phoenix_kit_resumable")
  end

  @doc "The path of an upload's file, whole or not."
  def part_path(id), do: Path.join(dir(), id <> ".part")

  defp inside_dir?(path), do: String.starts_with?(Path.expand(path), Path.expand(dir()) <> "/")

  # Bytes held, never more than the declared size.
  defp received(id, size) do
    case File.stat(part_path(id)) do
      {:ok, %{size: held}} -> min(held, size)
      _ -> 0
    end
  end

  @doc """
  Deletes partial files nobody has touched for `max_age` seconds, and the
  markers of taken files a week after they were written.
  """
  def sweep(max_age \\ @keep_seconds) do
    now = System.os_time(:second)

    case File.ls(dir()) do
      {:ok, names} ->
        for name <- names, limit = mtime_limit(name, now, max_age) do
          remove_older(Path.join(dir(), name), limit)
        end

        :ok

      _ ->
        :ok
    end
  end

  defp remove_older(path, limit) do
    # Asked again under the lock: a chunk may have just landed.
    if older?(path, limit),
      do: locked(path, fn -> older?(path, limit) && File.rm(path) end)
  end

  defp older?(path, limit),
    do: match?({:ok, %{mtime: mtime}} when mtime < limit, File.stat(path, time: :posix))

  defp mtime_limit(name, now, max_age) do
    cond do
      String.ends_with?(name, [".part", ".taking"]) -> now - max_age
      String.ends_with?(name, ".done") -> now - @done_keep_seconds
      true -> nil
    end
  end

  # At most every few minutes, in the process that is already doing the work.
  defp sweep_now_and_then do
    now = System.monotonic_time(:second)
    last = :persistent_term.get({__MODULE__, :swept}, nil)

    if is_nil(last) or now - last > @sweep_every_seconds do
      :persistent_term.put({__MODULE__, :swept}, now)
      # Off the caller's process: it is a LiveView, and this stats every file.
      Task.start(fn -> sweep() end)
    end
  end

  # --------------------------------------------------------------------------
  # Plug
  # --------------------------------------------------------------------------

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{path_info: [id]} = conn, _opts) do
    case authorize(conn, id) do
      {:ok, claims} -> handle(conn, conn.method, claims)
      :error -> reply(conn, 401, %{error: "unauthorized"})
    end
  end

  def call(conn, _opts), do: reply(conn, 404, %{error: "not_found"})

  defp authorize(conn, id) do
    case get_req_header(conn, "x-upload-token") do
      [token] ->
        case Phoenix.Token.verify(conn, @salt, token, max_age: @token_max_age) do
          {:ok, %{id: ^id} = claims} -> {:ok, claims}
          _ -> :error
        end

      _ ->
        :error
    end
  end

  # How much the server has.
  defp handle(conn, method, %{id: id, size: size}) when method in ["GET", "HEAD"] do
    offset = received(id, size)

    conn
    |> put_resp_header("upload-offset", Integer.to_string(offset))
    |> put_resp_header("cache-control", "no-store")
    |> reply(200, %{offset: offset, size: size, complete: offset == size})
  end

  # One chunk, starting at `upload-offset`.
  defp handle(conn, "PATCH", %{id: id, size: size}) do
    with {:ok, start} <- start_offset(conn),
         {:ok, body, conn} <- read_chunk(conn) do
      write_chunk(conn, id, size, start, body)
    else
      :bad_offset -> reply(conn, 400, %{error: "bad_offset"})
      :too_large -> reply(conn, 413, %{error: "chunk_too_large"})
      {:error, _} -> reply(conn, 400, %{error: "unreadable_body"})
    end
  end

  # The upload is given up: its partial file goes.
  defp handle(conn, "DELETE", %{id: id}) do
    path = part_path(id)
    locked(path, fn -> File.rm(path) end)
    send_resp(conn, 204, "")
  end

  defp handle(conn, _method, _claims), do: reply(conn, 405, %{error: "method_not_allowed"})

  defp write_chunk(conn, id, size, start, body) do
    path = part_path(id)

    locked(path, fn ->
      File.mkdir_p!(dir())
      held = received(id, size)
      len = byte_size(body)

      cond do
        start + len > size ->
          reply(conn, 413, %{error: "past_declared_size"})

        # Nothing to write twice: an offset that does not match is told where
        # the file really ends.
        start != held ->
          offset_mismatch(conn, held)

        not chunk_intact?(conn, body) ->
          reply(conn, 422, %{error: "checksum_mismatch"})

        true ->
          case append(path, start, body) do
            :ok ->
              done = start + len

              conn
              |> put_resp_header("upload-offset", Integer.to_string(done))
              |> reply(200, %{offset: done, size: size, complete: done == size})

            {:moved, now_held} ->
              offset_mismatch(conn, min(now_held, size))
          end
      end
    end)
  end

  defp offset_mismatch(conn, held) do
    conn
    |> put_resp_header("upload-offset", Integer.to_string(held))
    |> reply(409, %{error: "offset_mismatch", offset: held})
  end

  # Adds `body` to a file that is `offset` long, or says how long it is. The
  # length is read through the handle the bytes go to: should the file be
  # removed by something that takes no lock (a cleaner of the temporary
  # directory), it is at most made empty again, never begun in the middle.
  @doc false
  def append(path, offset, body) do
    File.open!(path, [:read, :write, :binary, :raw], fn io ->
      case :file.position(io, :eof) do
        {:ok, ^offset} -> :ok = :file.write(io, body)
        {:ok, held} -> {:moved, held}
      end
    end)
  end

  defp start_offset(conn) do
    with [value] <- get_req_header(conn, "upload-offset"),
         {offset, ""} when offset >= 0 <- Integer.parse(value) do
      {:ok, offset}
    else
      _ -> :bad_offset
    end
  end

  # `x-chunk-sha256`, when sent, is checked; a browser without Web Crypto
  # (an insecure origin) sends none, and the size checks still hold.
  defp chunk_intact?(conn, body) do
    case get_req_header(conn, "x-chunk-sha256") do
      [expected] ->
        :crypto.hash(:sha256, body) |> Base.encode16(case: :lower) == String.downcase(expected)

      _ ->
        true
    end
  end

  defp read_chunk(conn) do
    case read_body(conn, length: @max_chunk, read_length: 1_048_576, read_timeout: 30_000) do
      {:ok, body, conn} -> {:ok, body, conn}
      {:more, _, _} -> :too_large
      {:error, reason} -> {:error, reason}
    end
  end

  defp reply(conn, status, body) do
    if conn.method == "HEAD" do
      send_resp(conn, status, "")
    else
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(status, JSON.encode!(body))
    end
  end
end
