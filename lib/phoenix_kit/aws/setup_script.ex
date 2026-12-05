defmodule PhoenixKit.AWS.SetupScript do
  @moduledoc """
  The shell script that sets up the IAM user of an Amazon SES connection, to be
  pasted into AWS CloudShell by the account owner (or an admin).

  `cloudshell/2` makes the script: it creates the IAM user (or reuses the one it
  made earlier), attaches the policy from `PhoenixKit.AWS.IamPolicy` inline and
  prints a new access key as two lines to copy into the connection form. The
  script holds no secret; the key is printed in the user's own CloudShell and
  nothing on this side ever sees it. `running_policy_command/1` is the one-line
  command that later replaces the setup policy with the running one.

  Both are pure. Every value that goes into the text is checked first: the user
  name against `user_name_pattern/0` (no character that means anything to the
  shell goes through) and the region with `PhoenixKit.AWS.Region.valid?/1`. The
  policy is quoted by the shell itself (a quoted here-document), so nothing in it
  is interpreted either; and as JSON it has no line that is only a here-document's
  delimiter (a newline in a name is written `\\n`).

  The script is run by `bash -s` with its text on stdin, so `set -e` and
  `exit 1` end that child shell and not the CloudShell session, and the message
  stays on screen. Its stdin is the script itself, so it defines `aws` as a
  function that gives every call `/dev/null` as its input (a call that read stdin
  would swallow the rest of the script) and sets `AWS_PAGER` empty (no pager). It
  has no TAB characters (a pasted TAB triggers completion).
  """

  alias PhoenixKit.AWS.IamPolicy
  alias PhoenixKit.AWS.Region

  @user_name_pattern ~r/^[A-Za-z0-9][A-Za-z0-9+=,.@_-]{0,63}\z/
  @access_key_id_pattern ~r/^[A-Z0-9]{16,128}\z/
  @max_user_name 64
  @default_connection "main"
  @default_host "site"

  @doc "The setup policy name of a system connection and the sending policy name of a personal one."
  @spec policy_name(:system | :personal) :: String.t()
  def policy_name(:system), do: "phoenixkit-ses-setup"
  def policy_name(:personal), do: "phoenixkit-ses-sending"

  @doc """
  The IAM user names the server accepts: the IAM rule (`[A-Za-z0-9+=,.@_-]`, up to 64
  characters) and a letter or digit first, so the AWS CLI never reads a name as an
  option. As a regex.
  """
  @spec user_name_pattern() :: Regex.t()
  def user_name_pattern, do: @user_name_pattern

  @doc "Whether `name` may be the name of the IAM user."
  @spec valid_user_name?(term()) :: boolean()
  def valid_user_name?(name) when is_binary(name), do: Regex.match?(@user_name_pattern, name)
  def valid_user_name?(_name), do: false

  @doc "Whether `id` is shaped like an AWS access key ID (what `running_policy_command/1` may put in a command)."
  @spec valid_access_key_id?(term()) :: boolean()
  def valid_access_key_id?(id) when is_binary(id), do: Regex.match?(@access_key_id_pattern, id)
  def valid_access_key_id?(_id), do: false

  @doc """
  The name proposed for the IAM user: `phoenixkit-ses-<site host>-<connection name>`,
  lower case, every character outside `[a-z0-9+=,.@_-]` turned into `-` (the dots
  of the host too, for a readable name), at most 64 characters. One user per
  connection, so two connections of a site do not overwrite each other's policy.

  Two names must not become one:

    * A part with nothing of `[a-z0-9]` left (a name in Cyrillic or Chinese would be
      all dashes) is replaced by six characters of the hash of the text.
    * A connection name with a non-ASCII character keeps its Latin letters and gets
      `-` and that hash after them (`Shop 商店` and `Shop 日本` differ). A name in
      ASCII only stays as readable as it is.
    * When the whole is longer than 64, the host is cut and the connection part is
      kept. A connection part too long even alone is cut and ends with the hash of
      the name, and then the host is left out.

  A blank part is `site` (host) or `main` (connection).

      iex> PhoenixKit.AWS.SetupScript.default_user_name("example.com", "Main")
      "phoenixkit-ses-example-com-main"
      iex> PhoenixKit.AWS.SetupScript.default_user_name("", " ")
      "phoenixkit-ses-site-main"
  """
  @spec default_user_name(term(), term()) :: String.t()
  def default_user_name(site_host, connection_name) do
    host = part(site_host, @default_host, &String.replace(&1, ".", "-"), false)
    connection = part(connection_name, @default_connection, & &1, true)
    source = text(connection_name, @default_connection)

    compose(host, connection, source)
  end

  @prefix "phoenixkit-ses-"

  # The connection part is never cut when a host can be: the host takes what is left.
  defp compose(host, connection, source) do
    host_room = @max_user_name - byte_size(@prefix) - 1 - byte_size(connection)

    if host_room >= 1 do
      host = host |> String.slice(0, host_room) |> String.trim_trailing("-")
      "#{@prefix}#{host}-#{connection}"
    else
      @prefix <> fit_connection(connection, source)
    end
  end

  @connection_room @max_user_name - byte_size(@prefix)

  defp fit_connection(connection, source) do
    if byte_size(connection) <= @connection_room do
      connection
    else
      hash = short_hash(source)
      String.slice(connection, 0, @connection_room - byte_size(hash) - 1) <> "-" <> hash
    end
  end

  defp part(value, default, prepare, hash_foreign?) do
    case text(value, default) do
      ^default -> default
      text -> cleaned_part(text, prepare, hash_foreign?)
    end
  end

  defp cleaned_part(text, prepare, hash_foreign?) do
    cleaned = if String.valid?(text), do: clean(prepare.(text)), else: ""

    cond do
      not (cleaned =~ ~r/[a-z0-9]/) -> short_hash(text)
      hash_foreign? and not ascii?(text) -> cleaned <> "-" <> short_hash(text)
      true -> cleaned
    end
  end

  defp ascii?(text), do: String.valid?(text) and text =~ ~r/\A[\x00-\x7F]*\z/

  defp clean(text), do: text |> String.downcase() |> String.replace(~r/[^a-z0-9+=,.@_-]/u, "-")

  defp short_hash(text),
    do: :sha256 |> :crypto.hash(text) |> Base.encode16(case: :lower) |> binary_part(0, 6)

  @doc """
  The user name to use: `typed` when it is allowed (surrounding blanks removed),
  `default` otherwise.
  """
  @spec user_name(term(), String.t()) :: String.t()
  def user_name(typed, default) do
    trimmed = if is_binary(typed), do: String.trim(typed), else: ""
    if valid_user_name?(trimmed), do: trimmed, else: default
  end

  @doc """
  The script for `scope`, as text.

  ## Options

    * `:user_name` - the IAM user (required, `valid_user_name?/1`).
    * `:region` - the AWS region. Required and valid for `:system`, whose setup
      policy names regional resources; not used for `:personal`.
    * `:names` - the resource names a finished setup saved (see
      `PhoenixKit.AWS.IamPolicy.names_from_tracking/1`), instead of the derived ones.

  Raises `ArgumentError` for a user name or region that does not pass its check:
  the callers choose the name with `user_name/2` and show no script without a
  region.
  """
  @spec cloudshell(:system | :personal, keyword()) :: String.t()
  def cloudshell(scope, opts) when scope in [:system, :personal] do
    user_name = fetch_user_name!(opts)
    policy = IamPolicy.json(policy(scope, opts))

    head(user_name, policy_name(scope)) <> policy <> "\n" <> tail()
  end

  @doc """
  The command that replaces the setup policy of the user with the running policy
  (`PhoenixKit.AWS.IamPolicy.running/1`), on one line, to run once Setup
  Infrastructure has succeeded. It writes the same policy name `cloudshell(:system, _)`
  does, so the setup policy is replaced, not added to (an inline policy added by
  hand under another name is not touched). It ends by listing what the user has
  left: its inline policies, and then the attached managed policies and the
  groups, because the key is as narrow as all of them together (a hand-made user
  with `AmazonSESFullAccess` attached is not narrowed by this command, and the
  inline list alone would not show it). Options: `:region` and `:names` as for `cloudshell/2`, and the user, by either:

    * `:access_key_id` - the connection's saved key (`valid_access_key_id?/1`). The
      command asks AWS which user owns it (`get-access-key-last-used`), so it
      reaches the right user whatever name the script was run with. An ID that is
      not shaped like one is not used.
    * `:user_name` - the name the script was (or will be) run with.
  """
  @spec running_policy_command(keyword()) :: String.t()
  def running_policy_command(opts) do
    region = fetch_region!(opts)

    document =
      [region: region, names: Keyword.get(opts, :names)]
      |> IamPolicy.running()
      |> IamPolicy.json()
      |> String.split("\n")
      |> Enum.map_join(&String.trim/1)

    {lookup, user} = swap_user(opts)

    lookup <>
      ~s(aws iam put-user-policy --user-name #{user} --policy-name "#{policy_name(:system)}" ) <>
      "--policy-document #{single_quote(document)} && " <>
      ~s(echo "Inline policies:" && ) <>
      "aws iam list-user-policies --user-name #{user} --query PolicyNames --output text && " <>
      ~s(echo "Attached policies and groups, which still apply:" && ) <>
      "aws iam list-attached-user-policies --user-name #{user} " <>
      "--query 'AttachedPolicies[].PolicyName' --output text && " <>
      "aws iam list-groups-for-user --user-name #{user} --query 'Groups[].GroupName' --output text"
  end

  # The lookup answers `None` for a key that belongs to no user; that is not a name.
  defp swap_user(opts) do
    key_id = Keyword.get(opts, :access_key_id)

    if valid_access_key_id?(key_id) do
      lookup =
        "USER_NAME=$(aws iam get-access-key-last-used --access-key-id #{key_id} " <>
          "--query UserName --output text) && " <>
          ~s({ [ -n "$USER_NAME" ] && [ "$USER_NAME" != None ] || ) <>
          ~s({ echo "No IAM user found for this access key"; false; }; } && )

      {lookup, ~s("$USER_NAME")}
    else
      {"", ~s("#{fetch_user_name!(opts)}")}
    end
  end

  # --- text -------------------------------------------------------------------

  defp head(user_name, policy_name) do
    """
    bash -s <<'PHOENIXKIT'
    set -euo pipefail
    export AWS_PAGER=""
    aws() { command aws "$@" </dev/null; }
    USER_NAME="#{user_name}"
    POLICY_NAME="#{policy_name}"
    """ <> head_body()
  end

  defp head_body do
    ~S"""
    if aws iam get-user --user-name "$USER_NAME" >/dev/null 2>&1; then
      TAG=$(aws iam list-user-tags --user-name "$USER_NAME" \
        --query "Tags[?Key=='created-by'].Value | [0]" --output text)
      if [ "$TAG" != "phoenix_kit" ]; then
        echo "An IAM user $USER_NAME exists and was not made by PhoenixKit. Pick another name."; exit 1
      fi
    else
      aws iam create-user --user-name "$USER_NAME" --tags Key=created-by,Value=phoenix_kit >/dev/null
      aws iam wait user-exists --user-name "$USER_NAME"
    fi
    KEYS=$(aws iam list-access-keys --user-name "$USER_NAME" --query 'length(AccessKeyMetadata)' --output text)
    case "$KEYS" in ''|*[!0-9]*) echo "Could not read the access keys of $USER_NAME"; exit 1;; esac
    if [ "$KEYS" -ge 2 ]; then
      echo "$USER_NAME already has 2 access keys. Delete one: https://console.aws.amazon.com/iam/home#/users/details/$USER_NAME?section=security_credentials"; exit 1
    fi
    aws iam put-user-policy --user-name "$USER_NAME" --policy-name "$POLICY_NAME" \
      --policy-document "$(cat <<'POLICY'
    """
  end

  defp tail do
    ~S"""
    POLICY
    )"
    aws iam create-access-key --user-name "$USER_NAME" \
      --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text \
      | awk '{print "Access Key ID:     " $1 "\nSecret Access Key: " $2}'
    PHOENIXKIT
    """
  end

  # --- values -------------------------------------------------------------------

  defp policy(:system, opts) do
    IamPolicy.setup(region: fetch_region!(opts), names: Keyword.get(opts, :names))
  end

  defp policy(:personal, _opts), do: IamPolicy.sending()

  defp fetch_user_name!(opts) do
    name = Keyword.get(opts, :user_name)
    if valid_user_name?(name), do: name, else: raise(ArgumentError, "invalid IAM user name")
  end

  defp fetch_region!(opts) do
    region = Keyword.get(opts, :region)
    if Region.valid?(region), do: region, else: raise(ArgumentError, "invalid AWS region")
  end

  defp single_quote(text), do: "'" <> String.replace(text, "'", ~S('\'')) <> "'"

  defp text(value, default) when is_binary(value) do
    case String.trim(value) do
      "" -> default
      trimmed -> trimmed
    end
  end

  defp text(_value, default), do: default
end
