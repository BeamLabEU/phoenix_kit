defmodule PhoenixKit.AWS.SetupScriptTest do
  @moduledoc """
  The CloudShell script: its text (golden files), the checks on what goes into
  it, and the script itself run by a real `bash` against a stub `aws`.

  The stub is an executable written into a temporary directory that comes first
  on `PATH`; no real `aws` and no network are involved. It logs every call and
  answers from environment variables. It reads nothing from stdin, which is the
  script's own text (`bash -s`).
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.AWS.IamPolicy
  alias PhoenixKit.AWS.SetupScript

  @fixtures Path.expand("../../fixtures/aws", __DIR__)
  @user "phoenixkit-ses-example-com-main"
  @names %{
    queue: "demo-email-queue",
    dlq: "demo-email-dlq",
    topic: "demo-email-events",
    configuration_set: "demo-emailing"
  }
  @fake_key_id "AKIASTUBKEY000000001"
  @fake_secret "stub/Secret+Value0123456789abcdefghijklmnopq"

  defp system_script(overrides \\ []) do
    SetupScript.cloudshell(
      :system,
      Keyword.merge([user_name: @user, region: "eu-north-1", names: @names], overrides)
    )
  end

  defp personal_script, do: SetupScript.cloudshell(:personal, user_name: @user)

  describe "the text" do
    test "system: golden" do
      assert system_script() == File.read!(Path.join(@fixtures, "cloudshell_system.sh"))
    end

    test "personal: golden, the sending policy under its own name" do
      assert personal_script() == File.read!(Path.join(@fixtures, "cloudshell_personal.sh"))
      assert personal_script() =~ ~s(POLICY_NAME="phoenixkit-ses-sending")
      assert system_script() =~ ~s(POLICY_NAME="phoenixkit-ses-setup")
    end

    test "has no TAB character, which a terminal turns into completion" do
      for script <- [
            system_script(),
            personal_script(),
            SetupScript.running_policy_command(user_name: @user, region: "eu-north-1")
          ] do
        refute String.contains?(script, "\t")
      end
    end

    test "no command but the here-documents' own `cat` takes input from stdin" do
      for script <- [system_script(), personal_script()] do
        refute script =~ ~r/(^|[;&|(]\s*)read\b/m
        refute script =~ "/dev/tty"
        refute script =~ "/dev/stdin"
        assert Regex.scan(~r/\bcat\b/, script) |> length() == 1
        assert script =~ "cat <<'POLICY'"
      end
    end

    test "the policy has no line that could end a here-document early" do
      hostile = %{
        queue: "q\nPOLICY\nPHOENIXKIT\nrm -rf ~",
        dlq: "d'; echo pwned; '",
        topic: "$(touch /tmp/x)",
        configuration_set: "`id`"
      }

      lines = String.split(system_script(names: hostile), "\n")

      assert Enum.count(lines, &(&1 == "POLICY")) == 1
      assert Enum.count(lines, &(&1 == "PHOENIXKIT")) == 1
    end

    test "the policy is the document of IamPolicy, the same the copy buttons show" do
      assert system_script() =~
               IamPolicy.json(IamPolicy.setup(region: "eu-north-1", names: @names))

      assert personal_script() =~ IamPolicy.json(IamPolicy.sending())
    end
  end

  describe "what goes into the text is checked" do
    test "system needs a valid region; personal needs none" do
      for bad <- [nil, "", "eu north", "x.evil.com:8443#", "eu-north-1\n", "EU-NORTH-1", 5] do
        assert_raise ArgumentError, fn -> system_script(region: bad) end
      end

      assert personal_script() =~ "USER_NAME="
    end

    test "the user name must be one the server accepts" do
      for bad <- [
            nil,
            "",
            "a b",
            "a\"; rm -rf ~; \"",
            "$(id)",
            "`id`",
            "a\nb",
            "name\n",
            "x'y",
            "a\\b",
            String.duplicate("a", 65),
            # the AWS CLI would read these as options, not as a value
            "-x",
            "--debug",
            "+a",
            "@a",
            ".a"
          ] do
        refute SetupScript.valid_user_name?(bad), inspect(bad)
        assert_raise ArgumentError, fn -> system_script(user_name: bad) end
        assert_raise ArgumentError, fn -> SetupScript.cloudshell(:personal, user_name: bad) end
      end

      for good <- [
            "a",
            "phoenixkit-ses-example-com-main",
            "a+b=c,d.e@f_g-h",
            "7-up",
            String.duplicate("A", 64)
          ] do
        assert SetupScript.valid_user_name?(good), good
      end
    end

    test "user_name/2 falls back to the default for anything else" do
      default = "phoenixkit-ses-example-com-main"

      assert SetupScript.user_name("  my-user  ", default) == "my-user"
      assert SetupScript.user_name("a b", default) == default
      assert SetupScript.user_name("$(id)", default) == default
      assert SetupScript.user_name("--debug", default) == default
      assert SetupScript.user_name("", default) == default
      assert SetupScript.user_name(nil, default) == default
    end

    test "default_user_name/2: site host and connection name, cleaned and cut to 64" do
      assert SetupScript.default_user_name("example.com", "Main") ==
               "phoenixkit-ses-example-com-main"

      assert SetupScript.default_user_name("Shop.Example.COM", "Amazon SES / EU!") ==
               "phoenixkit-ses-shop-example-com-amazon-ses---eu-"

      assert SetupScript.default_user_name(nil, nil) == "phoenixkit-ses-site-main"

      long = SetupScript.default_user_name("example.com", String.duplicate("x", 100))
      assert String.length(long) == 64
      assert SetupScript.valid_user_name?(long)

      # Whatever the inputs, the name is one the server accepts.
      for host <- ["", "\u{FC}.example", "a b", "x\ny"], name <- ["", "\u{E9}", "a\"b", "\n"] do
        assert SetupScript.valid_user_name?(SetupScript.default_user_name(host, name))
      end
    end
  end

  describe "default_user_name/2 with names that are not Latin" do
    test "a part with nothing of [a-z0-9] left is a short hash, not a run of dashes" do
      names = [
        "\u{E9}",
        "\u{41C}\u{430}\u{433}\u{430}\u{437}\u{438}\u{43D}",
        "\u{5546}\u{5E97}",
        "\u{39C}\u{3B1}\u{3B3}\u{3B1}\u{3B6}\u{3AF}",
        "\u{1F642}\u{1F642}"
      ]

      parts =
        for name <- names do
          user = SetupScript.default_user_name("example.com", name)
          assert SetupScript.valid_user_name?(user), name
          assert "phoenixkit-ses-example-com-" <> part = user
          assert part =~ ~r/\A[0-9a-f]{6}\z/, name
          part
        end

      assert length(Enum.uniq(parts)) == length(names)

      # Same text, same hash.
      assert SetupScript.default_user_name(
               "example.com",
               "\u{41C}\u{430}\u{433}\u{430}\u{437}\u{438}\u{43D}"
             ) ==
               SetupScript.default_user_name(
                 "example.com",
                 "\u{41C}\u{430}\u{433}\u{430}\u{437}\u{438}\u{43D}"
               )
    end

    test "a part with some Latin letters keeps them, one dash per foreign character" do
      assert "phoenixkit-ses-example-com-caf--z-rich-" <> hash =
               SetupScript.default_user_name("example.com", "Caf\u{E9} Z\u{FC}rich")

      assert hash =~ ~r/\A[0-9a-f]{6}\z/
    end

    test "names that differ only in the foreign characters stay different" do
      shop = SetupScript.default_user_name("example.com", "Shop \u{5546}\u{5E97}")
      other = SetupScript.default_user_name("example.com", "Shop \u{65E5}\u{672C}")

      assert "phoenixkit-ses-example-com-shop--" <> _ = shop
      assert shop != other
      assert SetupScript.valid_user_name?(shop)
      assert shop == SetupScript.default_user_name("example.com", "Shop \u{5546}\u{5E97}")
    end

    test "an ASCII name is not given a hash" do
      assert SetupScript.default_user_name("example.com", "Shop EU") ==
               "phoenixkit-ses-example-com-shop-eu"
    end

    test "the host is treated the same way, a blank one is `site`" do
      assert "phoenixkit-ses-" <> rest =
               SetupScript.default_user_name(
                 "\u{43C}\u{430}\u{433}\u{430}\u{437}\u{438}\u{43D}.\u{440}\u{444}",
                 "main"
               )

      assert rest =~ ~r/\A[0-9a-f]{6}-main\z/

      assert SetupScript.default_user_name("  ", "main") == "phoenixkit-ses-site-main"
    end

    test "text that is not valid UTF-8 does not crash the proposal" do
      user = SetupScript.default_user_name("example.com", <<255, 254, 253>>)
      assert SetupScript.valid_user_name?(user)
    end
  end

  describe "default_user_name/2 for a long host" do
    @long_host "a-very-long-site-name-for-the-shop.example-company.com"

    test "cuts the host and keeps the connection part: two connections, two users" do
      main = SetupScript.default_user_name(@long_host, "Main")
      marketing = SetupScript.default_user_name(@long_host, "Marketing")

      assert main != marketing
      assert String.ends_with?(main, "-main")
      assert String.ends_with?(marketing, "-marketing")
      assert byte_size(main) <= 64 and byte_size(marketing) <= 64
      assert String.starts_with?(main, "phoenixkit-ses-a-very-long-site-name")
      assert SetupScript.valid_user_name?(main) and SetupScript.valid_user_name?(marketing)
    end

    test "a host that fits is not cut" do
      assert SetupScript.default_user_name("example.com", "Main") ==
               "phoenixkit-ses-example-com-main"
    end

    test "a connection name too long even alone ends with its hash, and the host goes" do
      one = SetupScript.default_user_name("example.com", String.duplicate("x", 60) <> "1")
      two = SetupScript.default_user_name("example.com", String.duplicate("x", 60) <> "2")

      assert one != two
      assert byte_size(one) == 64
      assert SetupScript.valid_user_name?(one)
      assert one =~ ~r/-[0-9a-f]{6}\z/
      refute one =~ "example"
    end
  end

  describe "running_policy_command/1" do
    test "one line that puts the running policy under the setup policy's name" do
      command =
        SetupScript.running_policy_command(user_name: @user, region: "eu-north-1", names: @names)

      refute String.contains?(command, "\n")
      assert command =~ ~s(--user-name "#{@user}")
      assert command =~ ~s(--policy-name "phoenixkit-ses-setup")

      [_, document] =
        Regex.run(
          ~r/--policy-document '(.*)' && echo "Inline policies:" && aws iam list-user-policies/,
          command
        )

      assert JSON.decode!(document) == IamPolicy.running(region: "eu-north-1", names: @names)
      refute document =~ "SetupInfrastructure"

      # It ends by showing what the user has left: the inline policies, and what
      # else gives the key rights (a managed policy attached by hand, a group).
      assert command =~
               ~s( && aws iam list-user-policies --user-name "#{@user}" --query PolicyNames --output text && )

      assert command =~
               ~s(aws iam list-attached-user-policies --user-name "#{@user}" ) <>
                 ~s(--query 'AttachedPolicies[].PolicyName' --output text && )

      assert String.ends_with?(
               command,
               ~s(aws iam list-groups-for-user --user-name "#{@user}" --query 'Groups[].GroupName' --output text)
             )
    end

    test "with the saved access key ID the user is looked up, not guessed from a name" do
      command =
        SetupScript.running_policy_command(
          access_key_id: "AKIAEXAMPLE0123456789",
          region: "eu-north-1",
          names: @names
        )

      refute String.contains?(command, "\n")

      assert command =~
               "USER_NAME=$(aws iam get-access-key-last-used --access-key-id AKIAEXAMPLE0123456789 " <>
                 "--query UserName --output text) && "

      # `None` (a key that belongs to no user) and an empty answer stop before the put.
      assert command =~ ~s([ -n "$USER_NAME" ] && [ "$USER_NAME" != None ] || )

      assert command =~
               ~s(echo "No IAM user found for this access key"; false; }; } && aws iam put-user-policy )

      assert command =~
               ~s( && aws iam list-user-policies --user-name "$USER_NAME" --query PolicyNames --output text && )

      assert command =~ ~s(aws iam list-attached-user-policies --user-name "$USER_NAME" )
      assert command =~ ~s(aws iam list-groups-for-user --user-name "$USER_NAME" )

      assert command =~ ~s(--user-name "$USER_NAME" --policy-name "phoenixkit-ses-setup")

      [_, document] =
        Regex.run(
          ~r/--policy-document '(.*)' && echo "Inline policies:" && aws iam list-user-policies/,
          command
        )

      assert JSON.decode!(document) == IamPolicy.running(region: "eu-north-1", names: @names)
    end

    test "an access key ID that is not shaped like one is never put in a command" do
      for bad <- [
            "AKIA; rm -rf ~",
            "akiaexample0123456789",
            "SHORT",
            "AKIA$(id)AAAAAAAAAAAA",
            "",
            nil
          ] do
        refute SetupScript.valid_access_key_id?(bad), inspect(bad)

        command =
          SetupScript.running_policy_command(
            access_key_id: bad,
            user_name: @user,
            region: "eu-north-1"
          )

        refute command =~ "get-access-key-last-used"
        assert command =~ ~s(--user-name "#{@user}")

        assert_raise ArgumentError, fn ->
          SetupScript.running_policy_command(access_key_id: bad, region: "eu-north-1")
        end
      end
    end

    test "needs a valid region and user name" do
      assert_raise ArgumentError, fn -> SetupScript.running_policy_command(user_name: @user) end

      assert_raise ArgumentError, fn ->
        SetupScript.running_policy_command(user_name: "a b", region: "eu-north-1")
      end
    end

    test "a single quote in a resource name cannot end the quoting" do
      names = %{@names | queue: "it's"}

      command =
        SetupScript.running_policy_command(user_name: @user, region: "eu-north-1", names: names)

      assert command =~ ~S(it'\''s)
    end
  end

  describe "run by bash with a stub aws" do
    @describetag :tmp_dir
    @describetag :bash

    # Answers by environment: STUB_USER (yes: exists, denied: AccessDenied),
    # STUB_TAG, STUB_KEYS, STUB_FAIL_KEY. Logs each call (arguments joined by a
    # space), the AWS_PAGER it sees and how many bytes it could read from its stdin
    # (it drains it: a stub that is handed the rest of the script eats it), and
    # keeps the policy it was given.
    @stub ~S"""
    #!/usr/bin/env bash
    echo "$(cat | wc -c)" >> "$STUB_DIR/stdin.log"
    echo "${AWS_PAGER-unset}" >> "$STUB_DIR/pager.log"
    args="$*"
    echo "${args//$'\n'/ }" >> "$STUB_DIR/calls.log"
    case "$1 $2" in
      "iam get-user")
        [ "${STUB_USER:-no}" = "yes" ] && exit 0
        if [ "${STUB_USER:-no}" = "denied" ]; then echo "An error occurred (AccessDenied)" >&2; exit 254; fi
        echo "An error occurred (NoSuchEntity)" >&2; exit 254 ;;
      "iam wait") ;;
      "iam list-user-tags") echo "${STUB_TAG:-None}" ;;
      "iam list-user-policies") echo "phoenixkit-ses-setup" ;;
      "iam list-attached-user-policies") echo "${STUB_ATTACHED:-}" ;;
      "iam list-groups-for-user") echo "${STUB_GROUPS:-}" ;;
      "iam get-access-key-last-used") echo "${STUB_OWNER:-owner-user}" ;;
      "iam create-user")
        if [ "${STUB_USER:-no}" = "denied" ]; then echo "An error occurred (AccessDenied) when calling CreateUser" >&2; exit 254; fi ;;
      "iam put-user-policy")
        while [ $# -gt 0 ]; do
          if [ "$1" = "--policy-document" ]; then printf '%s' "$2" > "$STUB_DIR/policy.json"; fi
          shift
        done ;;
      "iam list-access-keys") echo "${STUB_KEYS:-0}" ;;
      "iam create-access-key")
        if [ -n "${STUB_FAIL_KEY:-}" ]; then echo "An error occurred (LimitExceeded)" >&2; exit 255; fi
        printf '%s\t%s\n' "$STUB_KEY_ID" "$STUB_SECRET" ;;
      *) echo "unexpected: $*" >&2; exit 99 ;;
    esac
    """

    setup %{tmp_dir: dir} do
      bin = Path.join(dir, "bin")
      File.mkdir_p!(bin)
      File.write!(Path.join(bin, "aws"), @stub)
      File.chmod!(Path.join(bin, "aws"), 0o755)
      %{dir: dir, bin: bin}
    end

    defp run(script, %{dir: dir, bin: bin}, env \\ []) do
      file = Path.join(dir, "script.sh")
      File.write!(file, script)

      {output, status} =
        System.cmd("bash", ["-c", ~s(exec bash "$1" </dev/null), "bash", file],
          env:
            [
              {"PATH", "#{bin}:/usr/bin:/bin"},
              {"STUB_DIR", dir},
              {"STUB_KEY_ID", @fake_key_id},
              {"STUB_SECRET", @fake_secret}
            ] ++ env,
          # the script gets /dev/null as its own stdin: a command that waited
          # for input would end, not hang
          stderr_to_stdout: true
        )

      {output, status, calls(dir)}
    end

    defp calls(dir) do
      case File.read(Path.join(dir, "calls.log")) do
        {:ok, log} -> log |> String.split("\n", trim: true)
        {:error, _} -> []
      end
    end

    defp verbs(calls),
      do: Enum.map(calls, &(&1 |> String.split(" ") |> Enum.take(2) |> Enum.join(" ")))

    test "a new user: created, tagged, given the policy and a key", ctx do
      {output, status, calls} = run(system_script(), ctx)

      assert status == 0

      assert output ==
               "Access Key ID:     #{@fake_key_id}\nSecret Access Key: #{@fake_secret}\n"

      assert verbs(calls) == [
               "iam get-user",
               "iam create-user",
               "iam wait",
               "iam list-access-keys",
               "iam put-user-policy",
               "iam create-access-key"
             ]

      assert Enum.at(calls, 1) ==
               "iam create-user --user-name #{@user} --tags Key=created-by,Value=phoenix_kit"

      # IAM answers a new user's next call as if it did not exist yet, now and then:
      # the script waits for it before it puts a policy on it.
      assert Enum.at(calls, 2) == "iam wait user-exists --user-name #{@user}"
    end

    test "a user that never shows up (the waiter fails) stops the script before the policy",
         ctx do
      broken =
        String.replace(File.read!(Path.join(ctx.bin, "aws")), ~s("iam wait"), ~s("iam xx"))

      File.write!(Path.join(ctx.bin, "aws"), broken)

      {output, status, calls} = run(system_script(), ctx)

      assert status != 0
      refute output =~ "Access Key ID:"
      assert List.last(verbs(calls)) == "iam wait"
    end

    test "the policy the stub receives is the setup policy, as JSON", ctx do
      {_output, 0, _calls} = run(system_script(), ctx)

      received = ctx.dir |> Path.join("policy.json") |> File.read!() |> JSON.decode!()
      assert received == IamPolicy.setup(region: "eu-north-1", names: @names)
    end

    test "personal: the sending policy, under the sending name", ctx do
      {output, status, calls} = run(personal_script(), ctx)

      assert status == 0
      assert output =~ "Access Key ID:     #{@fake_key_id}"

      assert Enum.any?(calls, &(&1 =~ "--policy-name phoenixkit-ses-sending"))

      received = ctx.dir |> Path.join("policy.json") |> File.read!() |> JSON.decode!()
      assert received == IamPolicy.sending()
    end

    test "our own user (tag phoenix_kit): reused, not created again", ctx do
      {output, status, calls} =
        run(system_script(), ctx, [{"STUB_USER", "yes"}, {"STUB_TAG", "phoenix_kit"}])

      assert status == 0
      assert output =~ "Access Key ID:     #{@fake_key_id}"

      assert verbs(calls) == [
               "iam get-user",
               "iam list-user-tags",
               "iam list-access-keys",
               "iam put-user-policy",
               "iam create-access-key"
             ]
    end

    test "someone else's user: stops with the message, nothing changed, exit 1", ctx do
      for tag <- ["None", "someone-else", ""] do
        File.rm(Path.join(ctx.dir, "calls.log"))

        {output, status, calls} =
          run(system_script(), ctx, [{"STUB_USER", "yes"}, {"STUB_TAG", tag}])

        assert status == 1

        assert output =~
                 "An IAM user #{@user} exists and was not made by PhoenixKit. Pick another name."

        refute output =~ @fake_secret
        assert verbs(calls) == ["iam get-user", "iam list-user-tags"]
      end
    end

    test "two keys already: stops before making a third, with the link, exit 1", ctx do
      {output, status, calls} =
        run(system_script(), ctx, [
          {"STUB_USER", "yes"},
          {"STUB_TAG", "phoenix_kit"},
          {"STUB_KEYS", "2"}
        ])

      assert status == 1

      assert output =~
               "#{@user} already has 2 access keys. Delete one: " <>
                 "https://console.aws.amazon.com/iam/home#/users/details/#{@user}?section=security_credentials"

      refute output =~ @fake_secret
      # A refused run changes nothing: the policy on the user is left as it was.
      refute "iam put-user-policy" in verbs(calls)
      refute "iam create-access-key" in verbs(calls)
      assert List.last(verbs(calls)) == "iam list-access-keys"
    end

    test "one key already: a second is made", ctx do
      {output, status, calls} =
        run(system_script(), ctx, [
          {"STUB_USER", "yes"},
          {"STUB_TAG", "phoenix_kit"},
          {"STUB_KEYS", "1"}
        ])

      assert status == 0
      assert output =~ @fake_key_id
      assert "iam create-access-key" in verbs(calls)
    end

    test "no aws call reads the script: every one is given an empty stdin, and none pages", ctx do
      {_output, 0, calls} = run(system_script(), ctx)

      # Every call drains its stdin: all of them saw nothing, and the
      # script went on to its last verb.
      assert verbs(calls) |> List.last() == "iam create-access-key"

      assert File.read!(Path.join(ctx.dir, "stdin.log")) |> String.split("\n", trim: true) ==
               List.duplicate("0", length(calls))

      # AWS_PAGER is set, and empty: each call logged an empty line.
      assert File.read!(Path.join(ctx.dir, "pager.log")) ==
               String.duplicate("\n", length(calls))
    end

    test "create-access-key failing inside the pipeline ends the script with no key line", ctx do
      {output, status, calls} = run(system_script(), ctx, [{"STUB_FAIL_KEY", "1"}])

      assert status != 0
      refute output =~ "Access Key ID:"
      refute output =~ @fake_secret
      assert List.last(verbs(calls)) == "iam create-access-key"
    end

    test "get-user refused with AccessDenied: stops at create-user's error, no key", ctx do
      {output, status, calls} = run(system_script(), ctx, [{"STUB_USER", "denied"}])

      assert status != 0
      assert output =~ "AccessDenied"
      refute output =~ "Access Key ID:"
      assert verbs(calls) == ["iam get-user", "iam create-user"]
    end

    test "an access key count that is not a number stops: no third key from a garbled answer",
         ctx do
      for garbled <- ["None", "two", "1.5", "-"] do
        File.rm(Path.join(ctx.dir, "calls.log"))

        {output, status, calls} =
          run(system_script(), ctx, [
            {"STUB_USER", "yes"},
            {"STUB_TAG", "phoenix_kit"},
            {"STUB_KEYS", garbled}
          ])

        assert status == 1, inspect(garbled)
        refute output =~ "Access Key ID:"
        refute "iam put-user-policy" in verbs(calls)
        refute "iam create-access-key" in verbs(calls)
      end
    end

    test "the swap command with a key ID runs: the owner is looked up, then its policy replaced",
         ctx do
      command =
        SetupScript.running_policy_command(
          access_key_id: "AKIAEXAMPLE0123456789",
          region: "eu-north-1",
          names: @names
        )

      {output, status, calls} = run(command, ctx, [{"STUB_OWNER", "the-owner"}])

      # It ends by listing what the user has left.
      assert status == 0
      assert output =~ "Inline policies:\nphoenixkit-ses-setup\n"

      assert verbs(calls) == [
               "iam get-access-key-last-used",
               "iam put-user-policy",
               "iam list-user-policies",
               "iam list-attached-user-policies",
               "iam list-groups-for-user"
             ]

      assert Enum.at(calls, 3) =~ "--user-name the-owner --query AttachedPolicies[].PolicyName"
      assert Enum.at(calls, 4) =~ "--user-name the-owner --query Groups[].GroupName"

      assert Enum.at(calls, 0) =~ "--access-key-id AKIAEXAMPLE0123456789"
      assert Enum.at(calls, 1) =~ "--user-name the-owner --policy-name phoenixkit-ses-setup"
      assert Enum.at(calls, 2) =~ "--user-name the-owner --query PolicyNames"

      received = ctx.dir |> Path.join("policy.json") |> File.read!() |> JSON.decode!()
      assert received == IamPolicy.running(region: "eu-north-1", names: @names)
    end

    test "the swap command stops with a message when the key belongs to no user (None)", ctx do
      command =
        SetupScript.running_policy_command(
          access_key_id: "AKIAEXAMPLE0123456789",
          region: "eu-north-1",
          names: @names
        )

      {output, status, calls} = run(command, ctx, [{"STUB_OWNER", "None"}])

      assert status != 0
      assert output =~ "No IAM user found for this access key"
      assert verbs(calls) == ["iam get-access-key-last-used"]
    end

    test "the swap command with a user name also ends by listing the policies", ctx do
      command =
        SetupScript.running_policy_command(user_name: "mine", region: "eu-north-1", names: @names)

      {output, status, calls} = run(command, ctx)

      assert status == 0
      assert output =~ "Inline policies:\nphoenixkit-ses-setup\n"

      assert verbs(calls) == [
               "iam put-user-policy",
               "iam list-user-policies",
               "iam list-attached-user-policies",
               "iam list-groups-for-user"
             ]
    end

    # A hand-made user: the inline policy is narrowed, the key is not.
    test "a managed policy or a group the user also has is shown after the swap", ctx do
      command =
        SetupScript.running_policy_command(user_name: "mine", region: "eu-north-1", names: @names)

      {output, 0, _calls} =
        run(command, ctx, [{"STUB_ATTACHED", "AmazonSESFullAccess"}, {"STUB_GROUPS", "admins"}])

      assert output ==
               "Inline policies:\nphoenixkit-ses-setup\n" <>
                 "Attached policies and groups, which still apply:\n" <>
                 "AmazonSESFullAccess\nadmins\n"
    end

    test "a count that cannot be read says so, not that the user has two keys", ctx do
      {output, status, calls} =
        run(system_script(), ctx, [
          {"STUB_USER", "yes"},
          {"STUB_TAG", "phoenix_kit"},
          {"STUB_KEYS", "None"}
        ])

      assert status == 1
      assert output =~ "Could not read the access keys of #{@user}"
      refute output =~ "already has 2"
      refute output =~ "integer expression"
      refute "iam put-user-policy" in verbs(calls)
    end

    test "the swap command stops when the owner cannot be looked up", ctx do
      command =
        SetupScript.running_policy_command(
          access_key_id: "AKIAEXAMPLE0123456789",
          region: "eu-north-1",
          names: @names
        )

      broken =
        String.replace(File.read!(Path.join(ctx.bin, "aws")), "get-access-key-last-used", "xx")

      File.write!(Path.join(ctx.bin, "aws"), broken)

      {_output, status, calls} = run(command, ctx)

      assert status != 0
      refute "iam put-user-policy" in verbs(calls)
    end

    test "a failing aws call ends the script before a key is made", ctx do
      # `set -e`: the put-user-policy call fails (the stub exits 99 for an
      # unknown verb, so break the stub's put-user-policy branch)
      broken =
        String.replace(
          File.read!(Path.join(ctx.bin, "aws")),
          ~s("iam put-user-policy"),
          ~s("iam xx")
        )

      File.write!(Path.join(ctx.bin, "aws"), broken)

      {output, status, calls} = run(system_script(), ctx)

      assert status != 0
      refute output =~ @fake_key_id
      refute "iam create-access-key" in verbs(calls)
    end
  end
end
