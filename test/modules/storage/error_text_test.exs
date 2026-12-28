defmodule PhoenixKitWeb.Live.Modules.Storage.ErrorTextTest do
  use ExUnit.Case, async: true

  alias PhoenixKitWeb.Live.Modules.Storage.ErrorText

  @unreachable_words "the storage could not be reached"

  @locales ~w(de es et fr it pl ru uk zh)

  describe "create_path/1" do
    for {reason, phrase} <- [
          eacces: "permission denied",
          eperm: "permission denied",
          erofs: "the disk is read-only",
          enospc: "no space left on the disk",
          enotdir: "part of the path is a file, not a folder",
          eexist: "part of the path is a file, not a folder",
          enametoolong: "the path is too long"
        ] do
      test "#{reason}" do
        assert ErrorText.create_path(unquote(reason)) == unquote(phrase)
      end
    end

    test "any other reason points at the server log" do
      for reason <- [:edquot, :invalid_path, {:odd, "term"}] do
        assert ErrorText.create_path(reason) == "see the server log for details"
      end
    end
  end

  # What the providers hand back: `inspect` of the failure inside a sentence.
  defp s3(status, code) do
    body = "<Error><Code>#{code}</Code><AWSAccessKeyId>SENTINEL-KEY-ID</AWSAccessKeyId></Error>"
    "Failed to download from S3: " <> inspect({:http_error, status, %{body: body, headers: []}})
  end

  # ExAws hands back the client's exception once its retries are spent.
  defp transport(reason),
    do: "Failed to download from S3: " <> inspect(%Req.TransportError{reason: reason})

  describe "read_copy/1" do
    @refused "the storage refused access, check the keys and their permissions"
    @unreachable "the storage could not be reached"
    @general "the storage reported an error"

    test "a local disk" do
      for {posix, phrase} <- [
            eacces: "permission denied",
            eperm: "permission denied",
            enospc: "no space left on the disk",
            erofs: "the disk is read-only",
            enoent: "the file was not found",
            eisdir: @general
          ] do
        assert ErrorText.read_copy("Failed to copy file: #{inspect(posix)}") == phrase
      end
    end

    test "a refusal by a cloud storage" do
      for {status, code} <- [
            {403, "AccessDenied"},
            {403, "SignatureDoesNotMatch"},
            {403, "InvalidAccessKeyId"},
            {400, "ExpiredToken"},
            {401, "Unauthorized"}
          ] do
        assert ErrorText.read_copy(s3(status, code)) == @refused, "#{status} #{code}"
      end
    end

    # The bare words `BucketLog.safe_message/1` passes through.
    test "a failure that arrives as words alone" do
      for {reason, phrase} <- [
            {"HTTP 401", @refused},
            {"HTTP 403", @refused},
            {"HTTP 404", "the file was not found"},
            {"Access denied", @refused},
            {"denied", @refused},
            {"Timed out", @unreachable},
            {"Failed to copy file: :etimedout", @unreachable},
            {"Disk full", "no space left on the disk"}
          ] do
        assert ErrorText.read_copy(reason) == phrase, reason
      end
    end

    test "a 403 that is not about the keys" do
      for code <- ~w(InvalidObjectState RequestTimeTooSkewed) do
        assert ErrorText.read_copy(s3(403, code)) == @general, code
      end
    end

    # Only a 403 needs its code to mean something: a 401 and a 404 say
    # enough by themselves.
    test "an unlisted code under a 401 or a 404" do
      assert ErrorText.read_copy(s3(404, "NotFound")) == "the file was not found"
      assert ErrorText.read_copy(s3(401, "TokenRefreshRequired")) == @refused
    end

    test "a missing bucket or object" do
      assert ErrorText.read_copy(s3(404, "NoSuchBucket")) == "the bucket does not exist"
      assert ErrorText.read_copy(s3(404, "NoSuchKey")) == "the file was not found"
    end

    test "a storage that cannot be reached" do
      for reason <- [:nxdomain, :timeout, :econnrefused, :closed, :ehostunreach, :enetunreach] do
        assert ErrorText.read_copy(transport(reason)) == @unreachable, "#{reason}"
      end

      assert ErrorText.read_copy("timeout") == @unreachable
    end

    test "anything else" do
      for reason <- [
            s3(500, "InternalError"),
            s3(503, "SlowDown"),
            "** (RuntimeError) boom",
            {:odd, "term"}
          ] do
        assert ErrorText.read_copy(reason) == @general
      end
    end
  end

  test "a reset or a host that is down reads as not reached" do
    for reason <- [:econnreset, :ehostdown] do
      assert ErrorText.read_copy(transport(reason)) == @unreachable_words
    end
  end

  describe "unchecked/1, why a copy could not be checked" do
    test "a refusal says what else it can mean" do
      for status <- [401, 403] do
        assert ErrorText.unchecked(s3(status, "AccessDenied")) ==
                 "the storage refused access; unless the keys may list the bucket, a refusal cannot be told from a missing file"
      end
    end

    test "a local folder or a bucket that is not there" do
      assert ErrorText.unchecked(:empty_folder) ==
               "the folder is empty, check that the disk is connected; if it is a new, empty disk, " <>
                 ~s(put any file in the folder, then run "Fix all issues" on each file)

      assert ErrorText.unchecked(:no_folder) ==
               "the folder is not there, check that the disk is connected"

      assert ErrorText.unchecked(:not_a_folder) ==
               "the folder's path is a file, not a folder"

      assert ErrorText.unchecked(:no_bucket) == "the bucket does not exist"
      assert ErrorText.diagnosis(:empty_folder) == "empty_folder"
    end

    test "anything else reads as a failed read does" do
      assert ErrorText.unchecked(transport(:nxdomain)) == @unreachable_words
      assert ErrorText.unchecked(:eacces) == "permission denied"
    end
  end

  describe "diagnosis/1, what goes to the log" do
    test "keeps the class of the failure and nothing of the provider's reply" do
      assert ErrorText.diagnosis(s3(403, "SignatureDoesNotMatch")) ==
               "HTTP 403 SignatureDoesNotMatch"

      assert ErrorText.diagnosis(s3(500, "InternalError")) == "HTTP 500 InternalError"
      assert ErrorText.diagnosis(transport(:nxdomain)) == ":nxdomain"
      assert ErrorText.diagnosis("Failed to copy file: :eisdir") == ":eisdir"
      refute ErrorText.diagnosis("SENTINEL-KEY-ID went wrong") =~ "SENTINEL"
    end

    test "keeps a code or a file system error it has no phrase for" do
      assert ErrorText.diagnosis(s3(403, "RequestTimeTooSkewed")) ==
               "HTTP 403 RequestTimeTooSkewed"

      assert ErrorText.diagnosis("reply <Code>Some.Code1</Code> SENTINEL") == "Some.Code1"
      assert ErrorText.diagnosis("Failed to copy file: :emfile") == ":emfile"

      # Not a code: too long, or holding what a code cannot.
      for body <- [String.duplicate("A", 65), "SENTINEL KEY"] do
        assert ErrorText.diagnosis("<Code>#{body}</Code>") == "Storage operation failed"
      end
    end
  end

  # The advice names a button, by the words the screen shows on it.
  test "an empty folder names the repair button in every shipped language" do
    for locale <- ["en" | @locales] do
      Gettext.with_locale(PhoenixKitWeb.Gettext, locale, fn ->
        button = Gettext.gettext(PhoenixKitWeb.Gettext, "Fix all issues")
        assert ErrorText.unchecked(:empty_folder) =~ button, locale
      end)
    end
  end

  # As most of the older Estonian phrases do.
  test "the Estonian reasons address the reader as one and say bucket" do
    Gettext.with_locale(PhoenixKitWeb.Gettext, "et", fn ->
      for reason <- [:empty_folder, :no_folder, :not_a_folder, s3(403, "AccessDenied")] do
        refute ErrorText.unchecked(reason) =~ ~r/kontrollige|pange|käivitage|ämbri/u
      end
    end)
  end

  test "every phrase is translated in every shipped language" do
    phrases = fn ->
      [
        ErrorText.create_path(:eacces),
        ErrorText.create_path(:erofs),
        ErrorText.create_path(:enospc),
        ErrorText.create_path(:enotdir),
        ErrorText.create_path(:enametoolong),
        ErrorText.create_path(:other),
        ErrorText.read_copy(s3(403, "AccessDenied")),
        ErrorText.read_copy(s3(404, "NoSuchBucket")),
        ErrorText.read_copy(s3(404, "NoSuchKey")),
        ErrorText.read_copy("timeout"),
        ErrorText.read_copy("other"),
        ErrorText.unchecked(s3(403, "AccessDenied")),
        ErrorText.unchecked(:empty_folder),
        ErrorText.unchecked(:no_folder),
        ErrorText.unchecked(:not_a_folder)
      ]
    end

    english = Gettext.with_locale(PhoenixKitWeb.Gettext, "en", phrases)

    for locale <- @locales do
      translated = Gettext.with_locale(PhoenixKitWeb.Gettext, locale, phrases)

      for {source, text} <- Enum.zip(english, translated) do
        refute text in ["", source], "#{locale}: #{source}"
      end
    end
  end
end
