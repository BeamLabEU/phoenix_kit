defmodule PhoenixKitWeb.Live.Modules.Storage.ErrorText do
  @moduledoc """
  Storage failures in words, for the admin screens: a short translated phrase
  for the causes that do arrive, and a general one for the rest. Never the
  Elixir term itself.
  """
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Modules.Storage.BucketLog

  @refused ~w(AccessDenied InvalidAccessKeyId SignatureDoesNotMatch ExpiredToken) ++
             ["HTTP 401", "HTTP 403", "Access denied", "denied"]

  @unreachable [
    "timeout",
    "Timed out",
    ":timeout",
    ":etimedout",
    ":econnrefused",
    ":nxdomain",
    ":closed",
    ":ehostunreach",
    ":enetunreach",
    ":ehostdown",
    ":econnreset"
  ]

  @code ~r/\b(?:AccessDenied|InvalidAccessKeyId|SignatureDoesNotMatch|ExpiredToken|NoSuchBucket|NoSuchKey)\b/

  # The codes with a phrase of their own.
  @coded ~w(AccessDenied InvalidAccessKeyId SignatureDoesNotMatch ExpiredToken NoSuchBucket NoSuchKey)

  # The code of an S3 reply, whatever it is: a 403 is not always about the keys.
  @reply_code ~r/<Code>([A-Za-z0-9.]{1,64})<\/Code>/

  # Network and file system failures the bucket log does not tell apart.
  @posix ~r/(?<![a-z0-9_]):(?:nxdomain|timeout|closed|e2big|eacces|eaddrinuse|eaddrnotavail|eagain|ebadf|ebusy|econnaborted|econnreset|edquot|eexist|efault|efbig|ehostdown|ehostunreach|eintr|einval|eio|eisdir|eloop|emfile|emlink|enametoolong|enetdown|enetunreach|enfile|enodev|enomem|enosys|enotblk|enotconn|enotdir|enotsup|enxio|eopnotsupp|eoverflow|epipe|erange|espipe|esrch|estale|etxtbsy|exdev)\b/

  @doc """
  Why the folder of a local bucket could not be made (a `File.mkdir_p/1`
  reason), as a phrase to follow a colon.
  """
  @spec create_path(term()) :: String.t()
  def create_path(reason) when reason in [:eacces, :eperm], do: gettext("permission denied")
  def create_path(:erofs), do: gettext("the disk is read-only")
  def create_path(:enospc), do: gettext("no space left on the disk")

  def create_path(reason) when reason in [:enotdir, :eexist],
    do: gettext("part of the path is a file, not a folder")

  def create_path(:enametoolong), do: gettext("the path is too long")
  def create_path(_reason), do: see_log()

  @doc "The phrase for a failure an admin can only look up in the server log."
  @spec see_log() :: String.t()
  def see_log, do: gettext("see the server log for details")

  @doc """
  Why a stored copy could not be read, from what the storage provider answered.
  """
  @spec read_copy(term()) :: String.t()
  def read_copy(reason), do: reason |> diagnosis() |> phrase()

  @doc """
  Why a bucket could not say whether it has an object (the reason of
  `Manager.object_status/2`).
  """
  @spec unchecked(term()) :: String.t()
  def unchecked(:empty_folder),
    do:
      gettext(
        "the folder is empty, check that the disk is connected; if it is a new, empty disk, put any file in the folder, then run \"Fix all issues\" on each file"
      )

  def unchecked(:no_folder),
    do: gettext("the folder is not there, check that the disk is connected")

  def unchecked(:not_a_folder), do: gettext("the folder's path is a file, not a folder")

  def unchecked(:no_bucket), do: phrase("NoSuchBucket")
  def unchecked(reason) when is_atom(reason), do: phrase(inspect(reason))

  def unchecked(reason) do
    case diagnosis(reason) do
      "HTTP 40" <> <<digit, _::binary>> when digit in ~c"13" ->
        gettext(
          "the storage refused access; unless the keys may list the bucket, a refusal cannot be told from a missing file"
        )

      class ->
        phrase(class)
    end
  end

  @doc """
  The class of a provider's failure, safe to log: the provider's reply can carry
  the key id and the signed request, so none of its text is kept
  (`BucketLog.safe_message/1`), only an HTTP status, the reply's error code or a
  network or file system error.
  """
  @spec diagnosis(term()) :: String.t()
  def diagnosis(reason) when reason in [:empty_folder, :no_folder, :not_a_folder, :no_bucket],
    do: Atom.to_string(reason)

  def diagnosis(reason) when is_atom(reason), do: diagnosis(inspect(reason))

  def diagnosis(reason) do
    case BucketLog.safe_message(reason) do
      # The code says more than the status: an expired token answers 400.
      "HTTP " <> _ = status ->
        with_code(status, error_code(reason))

      "Storage operation failed" = general ->
        error_code(reason) || found(@posix, reason) || general

      known ->
        known
    end
  end

  defp error_code(reason) when is_binary(reason) do
    case Regex.run(@reply_code, reason) do
      [_, code] -> code
      nil -> found(@code, reason)
    end
  end

  defp error_code(_reason), do: nil

  defp with_code(status, nil), do: status
  defp with_code(status, code), do: status <> " " <> code

  defp found(pattern, reason) when is_binary(reason) do
    case Regex.run(pattern, reason) do
      [match | _] -> match
      nil -> nil
    end
  end

  defp found(_pattern, _reason), do: nil

  # An expired token answers 400, a missing bucket 404: the code says more
  # than the status. An unlisted code leaves a 401 or a 404 to its status; a
  # 403 is left general, as not every one is about the keys.
  defp phrase("HTTP " <> <<status::binary-size(3), " ", code::binary>>) do
    cond do
      code in @coded -> phrase(code)
      status == "403" -> phrase(code)
      true -> phrase("HTTP " <> status)
    end
  end

  defp phrase("NoSuchBucket"), do: gettext("the bucket does not exist")

  defp phrase(class) when class in ["HTTP 404", "NoSuchKey", ":enoent"],
    do: gettext("the file was not found")

  defp phrase(class) when class in @refused,
    do: gettext("the storage refused access, check the keys and their permissions")

  defp phrase(class) when class in @unreachable,
    do: gettext("the storage could not be reached")

  defp phrase(class) when class in [":eacces", ":eperm"], do: gettext("permission denied")

  defp phrase(class) when class in [":enospc", "Disk full"],
    do: gettext("no space left on the disk")

  defp phrase(":erofs"), do: gettext("the disk is read-only")
  defp phrase(_class), do: gettext("the storage reported an error")
end
