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
    ":enetunreach"
  ]

  @code ~r/\b(?:AccessDenied|InvalidAccessKeyId|SignatureDoesNotMatch|ExpiredToken|NoSuchBucket|NoSuchKey)\b/

  # Network failures the bucket log does not tell apart.
  @network ~r/(?<![a-z0-9_]):(?:nxdomain|timeout|closed|ehostunreach|enetunreach)\b/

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
  The class of a provider's failure, safe to log: the provider's reply can carry
  the key id and the signed request, so none of its text is kept
  (`BucketLog.safe_message/1`), only an HTTP status, a known error code or a
  network error.
  """
  @spec diagnosis(term()) :: String.t()
  def diagnosis(reason) do
    case BucketLog.safe_message(reason) do
      # The code says more than the status: an expired token answers 400.
      "HTTP " <> _ = status -> with_code(status, found(@code, reason))
      "Storage operation failed" = general -> found(@network, reason) || general
      known -> known
    end
  end

  defp with_code(status, nil), do: status
  defp with_code(status, code), do: status <> " " <> code

  defp found(pattern, reason) when is_binary(reason) do
    case Regex.run(pattern, reason) do
      [match | _] -> match
      nil -> nil
    end
  end

  defp found(_pattern, _reason), do: nil

  defp phrase("HTTP " <> <<_status::binary-size(3), " ", code::binary>>), do: phrase(code)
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
