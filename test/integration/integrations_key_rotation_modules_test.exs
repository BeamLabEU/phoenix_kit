defmodule PhoenixKit.Test.EncryptedColumnsModule do
  @moduledoc false
  # A module that declares one encrypted column of its own table.
  def module_key, do: "encrypted_columns_stub"
  def module_name, do: "Encrypted columns stub"
  def enabled?, do: false

  def encrypted_columns,
    do: [
      {"pk_test_module_secrets", "uuid", "secret"},
      {"pk_test_not_migrated_yet", "uuid", "secret"},
      # The table exists, this column is not migrated yet.
      {"pk_test_module_secrets", "uuid", "secret_v2"}
    ]
end

defmodule PhoenixKit.Test.ReservedWordColumnsModule do
  @moduledoc false
  # A column named after a reserved word: unquoted, `user` reads as CURRENT_USER.
  def module_key, do: "encrypted_columns_reserved"
  def module_name, do: "Reserved word columns"
  def enabled?, do: false
  def encrypted_columns, do: [{"pk_test_module_reserved", "uuid", "user"}]
end

defmodule PhoenixKit.Test.MalformedEncryptedColumnsModule do
  @moduledoc false
  def module_key, do: "encrypted_columns_bad"
  def module_name, do: "Malformed encrypted columns"
  def enabled?, do: false
  def encrypted_columns, do: [{"pk_test_module_secrets; DROP TABLE x", "uuid", "secret"}]
end

defmodule PhoenixKit.Test.JsonbColumnsModule do
  @moduledoc false
  # Declares a jsonb column, which cannot hold an `enc:v1:` string.
  def module_key, do: "encrypted_columns_jsonb"
  def module_name, do: "Jsonb columns"
  def enabled?, do: false
  def encrypted_columns, do: [{"pk_test_module_json", "uuid", "payload"}]
end

defmodule PhoenixKit.Integration.KeyRotationModulesTest do
  @moduledoc """
  Key rotation covers the columns modules declare with
  `PhoenixKit.Module.encrypted_columns/0`: rewritten in the same transaction as
  core's rows, `enc:v1:` values only, and a value that does not decrypt aborts
  everything.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Integrations.Encryption
  alias PhoenixKit.Integrations.KeyRotation
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Test.EncryptedColumnsModule
  alias PhoenixKit.Test.JsonbColumnsModule
  alias PhoenixKit.Test.MalformedEncryptedColumnsModule
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Test.ReservedWordColumnsModule

  @new_secret "brand-new-secret-well-over-min-length"

  setup do
    original_dedicated = Application.get_env(:phoenix_kit, :integrations_encryption_key)
    original_flat = Application.get_env(:phoenix_kit, :secret_key_base)

    on_exit(fn ->
      restore_env(:integrations_encryption_key, original_dedicated)
      restore_env(:secret_key_base, original_flat)
      ModuleRegistry.unregister(EncryptedColumnsModule)
      ModuleRegistry.unregister(MalformedEncryptedColumnsModule)
      ModuleRegistry.unregister(ReservedWordColumnsModule)
      ModuleRegistry.unregister(JsonbColumnsModule)
    end)

    Application.delete_env(:phoenix_kit, :integrations_encryption_key)
    Application.put_env(:phoenix_kit, :secret_key_base, "current-secret-under-test")

    Repo.query!("CREATE TABLE pk_test_module_secrets (uuid uuid PRIMARY KEY, secret text)")
    ModuleRegistry.register(EncryptedColumnsModule)
    :ok
  end

  defp restore_env(key, nil), do: Application.delete_env(:phoenix_kit, key)
  defp restore_env(key, value), do: Application.put_env(:phoenix_kit, key, value)

  defp insert!(value) do
    uuid = Ecto.UUID.generate()

    Repo.query!("INSERT INTO pk_test_module_secrets (uuid, secret) VALUES ($1::text::uuid, $2)", [
      uuid,
      value
    ])

    uuid
  end

  defp raw(uuid) do
    %{rows: [[value]]} =
      Repo.query!("SELECT secret FROM pk_test_module_secrets WHERE uuid = $1::text::uuid", [uuid])

    value
  end

  test "a declared column is rotated; plaintext in it is left as it is" do
    encrypted = insert!(Encryption.encrypt_value("module-secret"))
    plain = insert!(~s({"json": "not encrypted"}))

    assert {:ok, %{dry_run: true, rotated: dry}} = KeyRotation.rotate(@new_secret, dry_run: true)
    assert dry >= 1

    assert {:ok, %{dry_run: false}} = KeyRotation.rotate(@new_secret)

    assert raw(plain) == ~s({"json": "not encrypted"})

    Application.put_env(:phoenix_kit, :integrations_encryption_key, @new_secret)
    assert Encryption.decrypt_value(raw(encrypted)) == {:ok, "module-secret"}
  end

  test "a module value that does not decrypt rolls back core's rows too" do
    {:ok, bucket} =
      Storage.create_bucket(%{
        name: "rollback",
        provider: "s3",
        bucket_name: "bucket-rollback",
        access_key_id: "AKIArollback",
        secret_access_key: "s3-secret"
      })

    before_bucket = Storage.get_bucket(bucket.uuid).secret_access_key

    good = insert!(Encryption.encrypt_value("fine"))
    before_good = raw(good)

    # Encrypted under some other key: not readable with the current one.
    foreign =
      Encryption.encrypt_value_with_secret("elsewhere", "a-completely-different-secret-xx")

    _bad = insert!(foreign)

    assert {:error, {:decrypt_failed, where, _reason}} = KeyRotation.rotate(@new_secret)
    assert where =~ "pk_test_module_secrets.secret"
    assert {:error, {:decrypt_failed, _, _}} = KeyRotation.rotate(@new_secret, dry_run: true)

    assert raw(good) == before_good
    assert Storage.get_bucket(bucket.uuid).secret_access_key == before_bucket
  end

  test "a declared column not migrated yet on an existing table is skipped, not a crash" do
    encrypted = insert!(Encryption.encrypt_value("module-secret"))

    assert {:ok, %{dry_run: true}} = KeyRotation.rotate(@new_secret, dry_run: true)
    assert {:ok, %{dry_run: false}} = KeyRotation.rotate(@new_secret)

    Application.put_env(:phoenix_kit, :integrations_encryption_key, @new_secret)
    assert Encryption.decrypt_value(raw(encrypted)) == {:ok, "module-secret"}
  end

  test "a column named after a reserved word is rotated" do
    Repo.query!(~s|CREATE TABLE pk_test_module_reserved (uuid uuid PRIMARY KEY, "user" text)|)
    ModuleRegistry.register(ReservedWordColumnsModule)
    uuid = Ecto.UUID.generate()

    Repo.query!(
      ~s|INSERT INTO pk_test_module_reserved (uuid, "user") VALUES ($1::text::uuid, $2)|,
      [uuid, Encryption.encrypt_value("reserved-secret")]
    )

    assert {:ok, %{dry_run: false}} = KeyRotation.rotate(@new_secret)

    %{rows: [[value]]} =
      Repo.query!(~s|SELECT "user" FROM pk_test_module_reserved WHERE uuid = $1::text::uuid|, [
        uuid
      ])

    Application.put_env(:phoenix_kit, :integrations_encryption_key, @new_secret)
    assert Encryption.decrypt_value(value) == {:ok, "reserved-secret"}
  end

  test "a declared column that is not text refuses the rotation instead of crashing it" do
    Repo.query!("CREATE TABLE pk_test_module_json (uuid uuid PRIMARY KEY, payload jsonb)")
    ModuleRegistry.register(JsonbColumnsModule)

    assert {:error, {:module_columns, message}} = KeyRotation.rotate(@new_secret)
    assert message =~ "pk_test_module_json.payload"
    assert message =~ "not a text column"
    assert {:error, {:module_columns, _}} = KeyRotation.rotate(@new_secret, dry_run: true)
  end

  test "a malformed declaration refuses the rotation" do
    ModuleRegistry.register(MalformedEncryptedColumnsModule)

    assert {:error, {:module_columns, message}} = KeyRotation.rotate(@new_secret)
    assert message =~ "malformed"
    assert {:error, {:module_columns, _}} = KeyRotation.rotate(@new_secret, dry_run: true)
  end

  test "a declaration where pk equals the encrypted column is rejected as malformed" do
    defmodule SamePkAndColumnModule do
      def encrypted_columns, do: [{"pk_test_module_secrets", "secret", "secret"}]
    end

    ModuleRegistry.register(SamePkAndColumnModule)

    on_exit(fn -> ModuleRegistry.unregister(SamePkAndColumnModule) end)

    assert {:error, {:module_columns, message}} = KeyRotation.declared_columns()
    assert message =~ "malformed"
  end

  test "duplicate declarations of the same table and column are deduplicated" do
    defmodule DuplicateEncryptedColumnsModule do
      def encrypted_columns do
        [
          {"pk_test_module_secrets", "uuid", "secret"},
          {"pk_test_module_secrets", "uuid", "secret"}
        ]
      end
    end

    ModuleRegistry.register(DuplicateEncryptedColumnsModule)

    on_exit(fn -> ModuleRegistry.unregister(DuplicateEncryptedColumnsModule) end)

    assert {:ok, columns} = KeyRotation.declared_columns()

    matching =
      Enum.filter(columns, fn {_mod, table, _pk, col} ->
        table == "pk_test_module_secrets" and col == "secret"
      end)

    assert length(matching) == 1
  end
end
