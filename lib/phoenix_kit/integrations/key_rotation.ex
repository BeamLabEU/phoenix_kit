defmodule PhoenixKit.Integrations.KeyRotation do
  @moduledoc """
  Re-encrypts every stored integration connection, every restricted
  `PhoenixKit.Settings` value (`oauth_*_client_secret`, `aws_*` — see
  `PhoenixKit.Settings.restricted_setting_keys/0`), every storage
  bucket's `secret_access_key` and the private key of every PhoenixKit
  Console link (`PhoenixKit.ConsoleAgent.Link`) under a new encryption
  secret. All four are encrypted by `PhoenixKit.Integrations.Encryption`
  under the SAME resolved key, so they must rotate together — a rotation
  that swept only the integrations rows would silently strand the
  restricted settings, the bucket keys and the console links under the
  old key.

  The columns modules declare with
  `c:PhoenixKit.Module.encrypted_columns/0` rotate in the same transaction.

  Needed any time the secret backing `PhoenixKit.Integrations.Encryption`
  changes:

    * **First adoption of a dedicated key** — every connection is currently
      encrypted under the legacy `secret_key_base`-derived key
      (`status/0` reports `:legacy_secret_key_base`); this migrates them to
      a dedicated `:integrations_encryption_key`.
    * **Rotating an existing dedicated key** — e.g. after a suspected
      compromise.

  Without this, changing the active key makes every previously-encrypted
  `enc:v1:` value undecryptable — see `PhoenixKit.Integrations.Encryption`'s
  moduledoc on key rotation. `mix phoenix_kit.integrations.rotate_key` wraps
  this module for interactive use.

  Refuses to run at all unless `Encryption.status/0` is `:dedicated` or
  `:legacy_secret_key_base` (an allowlist of the statuses that mean "a real
  key is active" — NOT a blocklist of the disabled ones, so a status this
  module doesn't recognize refuses by default instead of silently being
  treated as safe to rotate). With encryption off, "decrypt under the
  current key" is a no-op (nothing is actually encrypted), so a rotation
  would either silently leave already-plaintext values alone while
  encrypting only some fields, or report success while having changed
  nothing meaningful. Turn encryption on first.

  ## How it decides what "the current key" is

  `rotate/2` decrypts every row using whatever
  `PhoenixKit.Integrations.Encryption` currently resolves as active (the
  dedicated key if one is set, else the legacy fallback) — it does not take
  an "old secret" argument. This is deliberate: the running app is already
  using that key for every read, so it is unambiguous. Re-encryption happens
  under `new_secret`, passed explicitly, since that secret is NOT yet the
  active configured key at the moment rotation runs (setting it first would
  make the CURRENT rows unreadable before rotation even starts).

  ## Atomicity and concurrent writers — what the row lock does and does not buy

  A REAL (non-dry-run) rotation fetches every row with a row-level lock
  (`SELECT ... FOR UPDATE`) inside the SAME transaction that performs the
  write — not a plain read followed by a separate write transaction. `mix
  phoenix_kit.integrations.rotate_key --dry-run` does NOT take this lock
  (see below) — it is a pure read, safe to run against live traffic.

  This lock defends exactly ONE direction of the race against a concurrent
  writer (an OAuth token auto-refresh calling
  `PhoenixKit.Integrations.save_setup/4`, a "Test Connection" click, ...):
  if that writer is ALREADY mid-transaction against a row when rotation
  tries to lock it, rotation's `SELECT ... FOR UPDATE` blocks until the
  writer commits or rolls back — so rotation always re-encrypts the LATEST
  committed value, never a torn or stale one.

  **It does NOT defend the other direction.** If a writer already read a
  row (has old field values in memory) BEFORE rotation acquired the lock,
  that writer's own `UPDATE` — issued later, and possibly left queued
  behind rotation's lock in the meantime — still applies AFTER rotation
  commits, carrying content built from what it read and re-encrypted under
  whichever key was active when it computed that content: the OLD key,
  since the app's config never changes mid-rotation. That write silently
  overwrites rotation's freshly re-encrypted row with a value the NEW key
  cannot read. `rotate/2` already reported success by the time this
  happens — its transaction committed before the writer's queued `UPDATE`
  landed — and the affected field's later decrypt failure at restart is
  indistinguishable, from the log line alone, from unrelated corruption.

  Closing this properly needs either optimistic concurrency (a version
  column compared-and-swapped on every write — `PhoenixKit.Settings.Setting`
  does not carry one today, and adding one is a schema change touching
  every settings row in every install, not scoped to integrations) or
  making every OTHER write path in `PhoenixKit.Integrations` also
  read-lock inside a transaction (`save_setup/4`, `disconnect/3`,
  `record_validation/3`, `rename_connection/4`, `refresh_access_token/1` —
  a change to hot, already-shipped write paths well beyond what this
  rotation feature should carry). Neither is attempted here.

  **Practical consequence: nothing should write to `phoenix_kit_settings`
  rows where `module = "integrations"`, to any restricted setting key
  (`PhoenixKit.Settings.restricted_setting_keys/0` — the Authorization
  settings page), OR to a storage bucket's `secret_access_key` (the bucket
  edit form), from before you start a real rotation until the app has
  been restarted onto the new key** — not just for the few seconds
  `rotate/2` itself is running. A write landing anywhere in that whole
  span, including well after `rotate/2` has already returned `{:ok, _}`,
  can still land on the old key: silently reverting a row rotation just
  finished (this section), or getting silently stranded once the restart
  happens (see "The gap between rotating and restarting" below) — the same
  failure mode from either end of the same window. Pause anything that
  could write (most concretely: an OAuth token-refresh worker, or an admin
  saving the Authorization settings page) before starting, and do not
  resume it until the restart is done
  — resuming as soon as `rotate/2` returns, before restarting, walks
  straight into this window. Treat the ENTIRE span — start to restart — as
  one maintenance window, not just the rotation command itself. The row
  lock narrows the race, it does not close it.

  A genuine write failure (a DB error while saving a re-encrypted row, not a
  decrypt failure) is NOT converted into an `{:error, _}` return — it raises,
  rolling back the transaction via the normal exception path. `rotate/2`'s
  own two-shape error type only covers the failure modes it can meaningfully
  name; an infrastructure failure should crash loudly, not get flattened
  into a tuple a caller might pattern-match past.

  If any row fails to decrypt under the current key, the whole transaction
  rolls back and NOTHING is written — a rotation that silently skipped a
  broken row would be exactly the kind of failure this module exists to
  prevent (see `PhoenixKit.Integrations.Encryption.decrypt_fields/1`'s own
  handling of a decrypt failure: it logs and drops the field rather than
  returning the raw ciphertext as if it were the value).

  ## The gap between rotating and restarting

  Rotation only changes what's IN THE DATABASE; the running app's
  configured key does not change until the operator edits config and
  restarts. In the window between those two events, on top of the
  concurrent-write race above:

    * **S3 buckets that carry their own keys stop working** once the
      storage manager's bucket cache (5-minute TTL) reloads the rotated row:
      the old key can no longer decrypt the bucket's `secret_access_key`, so
      the S3 credentials come back without a secret until the app restarts
      onto the new key. Moving a bucket's keys into Integrations
      (`PhoenixKit.Modules.Storage.BucketCredentials`) is a writer like any
      other here: pause it until the restart.
    * **Reads** of a rotated connection do not raise or crash — a field
      that can't be decrypted under the still-active old key is logged
      (`Logger.error`) and silently dropped from whatever asked for it
      (see `PhoenixKit.Integrations.Encryption`'s decrypt-failure
      handling), same as any other decrypt failure. Not an exception a
      caller has to handle — the field is simply absent.
    * **A write that reads-and-merges the existing row and does NOT touch
      the stuck field is no longer destructive.** Most writes in
      `PhoenixKit.Integrations` work this way, including fully automatic
      ones (a validation-status update after every token-refresh attempt,
      with no operator involved) — and used to permanently erase a field
      it couldn't decrypt, because the map it saved back never had that
      field in it. That's fixed: such a write restores the field's
      untouched ciphertext from storage before saving, as long as the
      write itself doesn't supply a fresh value for that exact key. The
      field stays exactly as this rotation left it — encrypted under the
      NEW secret — and decrypts fine again the moment the app restarts.
    * **A write that DOES supply a fresh value for that exact field is
      still at risk.** Whatever gets encrypted at write time uses
      whichever key is ACTIVE, which is still the OLD one until the app
      restarts — so that one field lands back under the OLD key, in a row
      this rotation already moved to the NEW secret, and will fail to
      decrypt once the app restarts onto the new key, same as an
      un-rotated row would. This is the write half of the same race
      "Atomicity and concurrent writers" describes above, not a separate
      one.

  There is deliberately no dual-key read fallback to paper over this gap (it
  would silently mask exactly the class of failure this module exists to
  prevent). Restart promptly after rotating, and keep writers paused until
  you do — this gap is the SAME maintenance window "Atomicity and
  concurrent writers" above requires, not a separate, shorter one. It does
  not end when `rotate/2` returns; it ends when the app is running under
  the new key.
  """

  import Ecto.Query, only: [from: 2]

  require Logger

  alias PhoenixKit.Integrations.Encryption
  alias PhoenixKit.Modules.Storage.Bucket
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.Setting

  @settings_module "integrations"

  @typedoc "Why a row was left untouched — always paired with its uuid."
  @type failure_reason :: :decrypt_failed_under_current_key

  @doc """
  Re-encrypts every stored integration connection, restricted setting,
  storage bucket `secret_access_key`, console link key and every module
  column declared through `c:PhoenixKit.Module.encrypted_columns/0` (values
  starting with `enc:v1:` only) under `new_secret` — all in one transaction,
  so either every one of them rotates or none does.

  `opts`:

    * `:dry_run` (default `false`) — runs the decrypt-and-verify pass
      against every row and writes nothing. Unlike a real rotation, this
      does NOT take row locks — it's a plain read, safe to run against live
      traffic — and does not require `new_secret` to be a real value the
      caller intends to use. It reads the settings rows and the buckets with
      two separate SELECTs, so it is not one consistent snapshot of both.

  Returns:

    * `{:ok, %{rotated: n, dry_run: boolean()}}` — success. In dry-run mode
      `rotated` is how many rows WOULD rotate.
    * `{:error, {:decrypt_failed, uuid, reason}}` — row `uuid` could not be
      decrypted under the currently active key. Nothing was written, not
      even for rows that decrypted fine — investigate the named row (it may
      already be encrypted under a different key from a prior partial
      change, or genuinely corrupted) before retrying.
    * `{:error, {:encryption_disabled, status}}` — refused to run;
      `Encryption.status/0` is not one of the recognized "a real key is
      active" statuses, so there is no active key for "rotate" to mean
      anything relative to.
    * `{:error, {:module_columns, message}}` — a module's
      `encrypted_columns/0` is malformed or raised; nothing was read or written.
  """
  @spec rotate(String.t(), keyword()) ::
          {:ok, %{rotated: non_neg_integer(), dry_run: boolean()}}
          | {:error, {:decrypt_failed, String.t(), failure_reason()}}
          | {:error, {:module_columns, String.t()}}
          | {:error, {:encryption_disabled, Encryption.key_status()}}
  def rotate(new_secret, opts \\ []) when is_binary(new_secret) and new_secret != "" do
    # Allowlist, not a blocklist of the disabled statuses: a status this
    # module doesn't recognize (a future addition to `key_status/0` that
    # doesn't fit either "safe to rotate" bucket) refuses by default
    # instead of silently being treated as active.
    case Encryption.status() do
      status when status in [:dedicated, :legacy_secret_key_base] ->
        do_rotate(new_secret, Keyword.get(opts, :dry_run, false))

      status ->
        {:error, {:encryption_disabled, status}}
    end
  end

  # The row-fetch query `rotate/2` runs inside its transaction — `lock: "FOR
  # UPDATE"` is what makes a concurrent writer BLOCK instead of racing (see
  # the moduledoc). Public and undocumented so a test can pass this exact
  # query through `Ecto.Adapters.SQL.to_sql/3` and confirm the lock clause
  # is genuinely in the SQL PhoenixKit sends, not just claimed in a comment
  # — `run/1`-style functions aren't a unit-test seam, but a pure query
  # builder is (same reasoning as `Mix.Tasks.PhoenixKit.Repair.exit_code/1`).
  # Used ONLY by a real rotation — `rotate_rows_query/0` (no lock) is what
  # dry-run reads through, so "just looking" never blocks a live writer.
  @doc false
  @spec locked_rows_query() :: Ecto.Query.t()
  def locked_rows_query do
    from(s in rotate_rows_query(), lock: "FOR UPDATE")
  end

  # Two independent sources feed the SAME active encryption key and
  # therefore the SAME rotation: `module = "integrations"` rows (connection
  # credentials, `value_json`-shaped) and `PhoenixKit.Settings`' restricted
  # setting keys (`oauth_*_client_secret`, `aws_*` — plain `value` strings,
  # stored with `module` left nil by `update_setting/2`). Both are encrypted
  # by `PhoenixKit.Integrations.Encryption` under the same resolved key, so
  # a rotation that only swept the first would silently strand the second
  # under the old key the moment the app restarts onto the new one — the
  # restricted setting stays readable right up until then, then the exact
  # same "logged and dropped" fate every other un-rotated field gets.
  @doc false
  @spec rotate_rows_query() :: Ecto.Query.t()
  def rotate_rows_query do
    restricted_keys = Settings.restricted_setting_keys()

    from(s in Setting,
      where: s.module == ^@settings_module or s.key in ^restricted_keys
    )
  end

  # The third source feeding the same key: `phoenix_kit_buckets.secret_access_key`
  # (`Bucket.changeset/2` encrypts it through `Encryption.encrypt_value/1`, the
  # same cipher and key as the two sources above). Only rows that actually
  # carry a secret — a local bucket, or one on an integration connection
  # (`integration_uuid`), has none and is left alone. Same lock rule as
  # `locked_rows_query/0`: a real rotation locks these, a dry run does not.
  # The lock is `FOR NO KEY UPDATE`, not `FOR UPDATE`: other tables point at a
  # bucket by foreign key (files, profile links), and an insert of such a row
  # takes `FOR KEY SHARE` on the bucket, which `FOR UPDATE` would block — an
  # upload would stall for the whole rotation. `FOR NO KEY UPDATE` still
  # blocks a concurrent bucket update, and the key columns are never changed.
  @doc false
  @spec rotate_buckets_query() :: Ecto.Query.t()
  def rotate_buckets_query do
    from(b in Bucket, where: not is_nil(b.secret_access_key) and b.secret_access_key != "")
  end

  @doc false
  @spec locked_buckets_query() :: Ecto.Query.t()
  def locked_buckets_query do
    from(b in rotate_buckets_query(), lock: "FOR NO KEY UPDATE")
  end

  # The fourth source: the private keys of the site's PhoenixKit Console links (V240,
  # `PhoenixKit.ConsoleAgent`), encrypted with `Encryption.encrypt_value/1` like a bucket's
  # secret. Without it a rotation would leave every link unreadable on the next restart:
  # the site would stop checking in and show "the encryption key changed".
  @doc false
  @spec rotate_console_links_query() :: Ecto.Query.t()
  def rotate_console_links_query do
    from(l in PhoenixKit.ConsoleAgent.Link,
      where: not is_nil(l.private_key) and l.private_key != ""
    )
  end

  @doc false
  @spec locked_console_links_query() :: Ecto.Query.t()
  def locked_console_links_query do
    from(l in rotate_console_links_query(), lock: "FOR UPDATE")
  end

  @doc """
  The module columns a rotation covers: every registered module's
  `c:PhoenixKit.Module.encrypted_columns/0`, as `{module, table, pk_column,
  column}`, in module then declaration order. `{:error, {:module_columns,
  message}}` when a module's answer is malformed or the callback raises: the
  rotation refuses rather than leave that module's values under the old key.
  """
  @spec declared_columns() ::
          {:ok, [{module(), String.t(), String.t(), String.t()}]}
          | {:error, {:module_columns, String.t()}}
  def declared_columns do
    PhoenixKit.ModuleRegistry.all_modules()
    |> Enum.filter(&(Code.ensure_loaded?(&1) and function_exported?(&1, :encrypted_columns, 0)))
    |> Enum.reduce_while({:ok, []}, fn mod, {:ok, acc} ->
      case module_entries(mod) do
        {:ok, entries} -> {:cont, {:ok, acc ++ entries}}
        {:error, message} -> {:halt, {:error, {:module_columns, message}}}
      end
    end)
  end

  @identifier ~r/\A[a-z_][a-z0-9_]{0,62}\z/

  defp module_entries(mod) do
    case mod.encrypted_columns() do
      entries when is_list(entries) ->
        if Enum.all?(entries, &valid_entry?/1),
          do: {:ok, Enum.map(entries, fn {t, pk, c} -> {mod, t, pk, c} end)},
          else: {:error, "#{inspect(mod)}.encrypted_columns/0 returned a malformed entry"}

      other ->
        {:error, "#{inspect(mod)}.encrypted_columns/0 returned #{inspect(other)}"}
    end
  rescue
    error ->
      {:error, "#{inspect(mod)}.encrypted_columns/0 raised: #{Exception.message(error)}"}
  end

  defp valid_entry?({table, pk, column}) do
    Enum.all?([table, pk, column], &(is_binary(&1) and Regex.match?(@identifier, &1)))
  end

  defp valid_entry?(_entry), do: false

  # ---------------------------------------------------------------------------
  # Private
  # ---------------------------------------------------------------------------

  # The declared columns whose table, key column and column all exist, with
  # every name quoted and the table qualified by the configured prefix
  # (`public` when none is set, so a `search_path` never picks another schema's
  # table). A table or column not migrated yet is skipped with a note; a column
  # that is not text (`enc:v1:` values are strings) refuses the rotation.
  defp module_columns(repo) do
    with {:ok, declared} <- declared_columns() do
      Enum.reduce_while(declared, {:ok, []}, fn {mod, table, pk, column}, {:ok, acc} ->
        qualified = qualify(table)

        case column_check(repo, qualified, pk, column) do
          :ok ->
            entry = %{
              module: mod,
              table: qualified,
              pk_column: quote_ident(pk),
              column: quote_ident(column),
              label: "#{table}.#{column}"
            }

            {:cont, {:ok, [entry | acc]}}

          :missing ->
            Logger.info(
              "KeyRotation: #{inspect(mod)} declares #{table}.#{column} (key #{pk}), which does not exist yet; skipped"
            )

            {:cont, {:ok, acc}}

          {:not_text, type} ->
            {:halt,
             {:error,
              {:module_columns,
               "#{inspect(mod)}.encrypted_columns/0 declares #{table}.#{column}, which is #{type}, not a text column"}}}
        end
      end)
      |> case do
        {:ok, columns} -> {:ok, Enum.reverse(columns)}
        error -> error
      end
    end
  end

  @text_types ["text", "character varying", "character"]

  defp column_check(repo, qualified, pk, column) do
    names = Enum.uniq([pk, column])

    %{rows: rows} =
      repo.query!(
        "SELECT attname, format_type(atttypid, NULL) FROM pg_attribute " <>
          "WHERE attrelid = to_regclass($1) AND attname = ANY($2) AND attnum > 0 AND NOT attisdropped",
        [qualified, names]
      )

    types = Map.new(rows, fn [name, type] -> {name, type} end)

    cond do
      map_size(types) < length(names) -> :missing
      types[column] in @text_types -> :ok
      true -> {:not_text, types[column]}
    end
  end

  defp qualify(table) do
    prefix =
      case PhoenixKit.Config.get(:prefix, "public") do
        prefix when is_binary(prefix) and prefix != "" -> prefix
        _ -> "public"
      end

    if Regex.match?(@identifier, prefix),
      do: quote_ident(prefix) <> "." <> quote_ident(table),
      else: quote_ident(table)
  end

  # Names are checked against `@identifier` (no quote can occur), and quoted so
  # a reserved word (`user`, `order`) names the column rather than the keyword.
  defp quote_ident(name), do: ~s("#{name}")

  # Only values that start with `enc:v1:`: plaintext (or JSON) in the same column
  # is never read, so it can never be encrypted by mistake.
  defp module_rows(repo, columns, lock?) do
    Enum.flat_map(columns, fn col ->
      sql =
        "SELECT #{col.pk_column}, #{col.column} FROM #{col.table} " <>
          "WHERE #{col.column} LIKE 'enc:v1:%' ORDER BY #{col.pk_column}" <>
          if(lock?, do: " FOR UPDATE", else: "")

      %{rows: rows} = repo.query!(sql, [], log: false)

      Enum.map(rows, fn [pk, value] ->
        Map.merge(col, %{
          __module_column__: true,
          pk: pk,
          value: value,
          uuid: "#{col.label} #{format_pk(pk)}"
        })
      end)
    end)
  end

  defp format_pk(<<_::128>> = pk) do
    case Ecto.UUID.load(pk) do
      {:ok, uuid} -> uuid
      :error -> inspect(pk)
    end
  end

  defp format_pk(pk) when is_binary(pk), do: pk
  defp format_pk(pk), do: inspect(pk)

  # Dry-run is a plain, unlocked read: it writes nothing and needs no
  # transactional consistency guarantee beyond a per-table snapshot (it is two
  # SELECTs now, settings then buckets, not one snapshot of both), so it must
  # not take FOR UPDATE locks or hold anything open against live traffic —
  # the whole point of a dry run is that running it has no side effects an
  # operator needs to reason about.
  defp do_rotate(_new_secret, true = _dry_run) do
    repo = PhoenixKit.RepoHelper.repo()

    with {:ok, columns} <- module_columns(repo) do
      rows =
        repo.all(rotate_rows_query()) ++
          repo.all(rotate_buckets_query()) ++
          repo.all(rotate_console_links_query()) ++ module_rows(repo, columns, false)

      case decrypt_all(rows) do
        {:error, uuid, reason} ->
          {:error, {:decrypt_failed, uuid, reason}}

        {:ok, plans} ->
          {:ok, %{rotated: Enum.count(plans, &has_sensitive_field?/1), dry_run: true}}
      end
    end
  end

  defp do_rotate(new_secret, false = _dry_run) do
    repo = PhoenixKit.RepoHelper.repo()

    with {:ok, columns} <- module_columns(repo) do
      do_rotate_locked(new_secret, repo, columns)
    end
  end

  defp do_rotate_locked(new_secret, repo, columns) do
    repo.transaction(fn ->
      # Core's tables first, then each module column in declaration order, each
      # locked ORDER BY its primary key: one fixed order, so two rotations (or a
      # writer that locks the same rows in key order) cannot deadlock on them.
      rows =
        repo.all(locked_rows_query()) ++
          repo.all(locked_buckets_query()) ++
          repo.all(locked_console_links_query()) ++ module_rows(repo, columns, true)

      case decrypt_all(rows) do
        {:error, uuid, reason} ->
          repo.rollback({:decrypt_failed, uuid, reason})

        {:ok, plans} ->
          to_rotate = Enum.filter(plans, &has_sensitive_field?/1)
          Enum.each(to_rotate, &rotate_row(&1, new_secret, repo))
          length(to_rotate)
      end
    end)
    |> normalize_result()
  end

  # A row scanned during the verify pass is not necessarily a row that
  # NEEDS rotating — one with no sensitive fields at all decrypts trivially
  # (nothing to decrypt) and re-encrypting it is a no-op that would still
  # issue an `UPDATE` with byte-identical `value_json`. Counting it as
  # "rotated" overstates what happened, and writing it wastes a row lock
  # for nothing. Scoped to rows that actually carry a sensitive field —
  # checked on the DECRYPTED view, not on whether the RAW stored value
  # already looks like `enc:v1:` ciphertext. That distinction matters: a
  # row written while encryption was off (or predating the feature) has a
  # genuine secret sitting in `value_json` as plain text, no prefix at
  # all. `Encryption.decrypt_fields/1` passes plaintext through unchanged,
  # so it still shows up in `decrypted` — checking the raw value instead
  # would silently skip exactly the rows a first rotation exists to
  # protect (reported success, wrote nothing, for a scenario that is
  # rotation's whole point per the moduledoc's "First adoption" case).
  defp has_sensitive_field?({:fields, _setting, decrypted}) do
    Enum.any?(Encryption.sensitive_fields(), fn field ->
      present?(Map.get(decrypted, field))
    end)
  end

  defp has_sensitive_field?({:value, _setting, decrypted}), do: present?(decrypted)
  defp has_sensitive_field?({:bucket, _bucket, decrypted}), do: present?(decrypted)
  defp has_sensitive_field?({:console_link, _link, decrypted}), do: present?(decrypted)
  defp has_sensitive_field?({:module_column, _row, decrypted}), do: present?(decrypted)

  defp present?(value), do: is_binary(value) and value != ""

  # `log: false` on both writes, for the same reason as
  # `PhoenixKit.Settings.Queries.update_setting/2`: Ecto's SQL debug logger
  # prints the bound params, and every row written here is a secret — so an
  # unsilenced rotation printed the fresh ciphertext of EVERY integration
  # connection and restricted setting in one go. The reads above stay
  # logged: their params are key names, and result rows are never logged.
  defp rotate_row({:fields, setting, decrypted}, new_secret, repo) do
    new_value = Encryption.encrypt_fields_with_secret(decrypted, new_secret)

    setting
    |> Setting.update_changeset(%{value_json: new_value})
    |> repo.update!(log: false)
  end

  defp rotate_row({:value, setting, decrypted}, new_secret, repo) do
    new_value = Encryption.encrypt_value_with_secret(decrypted, new_secret)

    setting
    |> Setting.update_changeset(%{value: new_value})
    |> repo.update!(log: false)
  end

  # `change/2`, not `Bucket.changeset/2`: rotation rewrites one column of a row
  # it did not load for editing, and the changeset would re-run the whole
  # row's validations (credentials present, endpoint, ...) on data that may
  # predate them, failing the transaction for reasons unrelated to the key.
  # `log: false` for the reason above.
  defp rotate_row({:bucket, bucket, decrypted}, new_secret, repo) do
    new_value = Encryption.encrypt_value_with_secret(decrypted, new_secret)

    bucket
    |> Ecto.Changeset.change(secret_access_key: new_value)
    |> repo.update!(log: false)
  end

  defp rotate_row({:console_link, link, decrypted}, new_secret, repo) do
    new_value = Encryption.encrypt_value_with_secret(decrypted, new_secret)

    link
    |> Ecto.Changeset.change(private_key: new_value)
    |> repo.update!(log: false)
  end

  # Only a value still carrying the prefix is written, so a row a writer turned
  # into plaintext meanwhile (it could not: the row is locked) is left alone.
  defp rotate_row({:module_column, row, decrypted}, new_secret, repo) do
    new_value = Encryption.encrypt_value_with_secret(decrypted, new_secret)

    repo.query!(
      "UPDATE #{row.table} SET #{row.column} = $1 WHERE #{row.pk_column} = $2 AND #{row.column} LIKE 'enc:v1:%'",
      [new_value, row.pk],
      log: false
    )
  end

  defp normalize_result({:ok, count}), do: {:ok, %{rotated: count, dry_run: false}}
  defp normalize_result({:error, {:decrypt_failed, _uuid, _reason}} = error), do: error

  # Decrypts every row under the CURRENTLY active key and confirms nothing
  # was silently dropped by `Encryption.decrypt_fields/1`'s failure path —
  # any originally-encrypted field that didn't come back means that field
  # failed to decrypt. Halts on the first such row: partial results here
  # would tempt a caller into writing SOME rows under the new secret while
  # leaving others on the old one, which is the exact mixed state atomicity
  # is meant to prevent.
  defp decrypt_all(rows) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, acc} ->
      case decrypt_row(row) do
        {:ok, plan} -> {:cont, {:ok, [plan | acc]}}
        {:error, reason} -> {:halt, {:error, row.uuid, reason}}
      end
    end)
  end

  defp decrypt_row(%{__module_column__: true} = row) do
    case Encryption.decrypt_value(row.value) do
      {:ok, decrypted} -> {:ok, {:module_column, row, decrypted}}
      {:error, _reason} -> {:error, :decrypt_failed_under_current_key}
    end
  end

  defp decrypt_row(%Bucket{} = bucket) do
    case Encryption.decrypt_value(bucket.secret_access_key) do
      {:ok, decrypted} -> {:ok, {:bucket, bucket, decrypted}}
      {:error, _reason} -> {:error, :decrypt_failed_under_current_key}
    end
  end

  defp decrypt_row(%PhoenixKit.ConsoleAgent.Link{} = link) do
    case Encryption.decrypt_value(link.private_key) do
      {:ok, decrypted} -> {:ok, {:console_link, link, decrypted}}
      {:error, _reason} -> {:error, :decrypt_failed_under_current_key}
    end
  end

  defp decrypt_row(%Setting{module: @settings_module} = setting) do
    original = setting.value_json || %{}
    decrypted = Encryption.decrypt_fields(original)

    if decrypt_failed?(original, decrypted) do
      {:error, :decrypt_failed_under_current_key}
    else
      {:ok, {:fields, setting, decrypted}}
    end
  end

  # A restricted `PhoenixKit.Settings` row — plain `value` string, not
  # `value_json`. `Encryption.decrypt_value/1` already returns an explicit
  # `{:error, _}` on a genuine decrypt failure (no silent-drop detection
  # needed here the way `decrypt_failed?/2` reconstructs it for the
  # multi-field case above).
  defp decrypt_row(%Setting{} = setting) do
    case Encryption.decrypt_value(setting.value) do
      {:ok, decrypted} -> {:ok, {:value, setting, decrypted}}
      {:error, _reason} -> {:error, :decrypt_failed_under_current_key}
    end
  end

  defp decrypt_failed?(original, decrypted) do
    Enum.any?(Encryption.sensitive_fields(), fn field ->
      value = Map.get(original, field)
      Encryption.encrypted?(value) and not Map.has_key?(decrypted, field)
    end)
  end
end
