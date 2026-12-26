defmodule PhoenixKit.Test.EncryptedColumnsModule do
  @moduledoc false
  # A module that declares one encrypted column of its own table.
  def module_key, do: "encrypted_columns_stub"
  def module_name, do: "Encrypted columns stub"
  def enabled?, do: false

  def encrypted_columns,
    do: [
      {"pk_test_module_secrets", "uuid", "secret"},
      {"pk_test_not_migrated_yet", "uuid", "secret"}
    ]
end

defmodule PhoenixKit.Test.MalformedEncryptedColumnsModule do
  @moduledoc false
  def module_key, do: "encrypted_columns_bad"
  def module_name, do: "Malformed encrypted columns"
  def enabled?, do: false
  def encrypted_columns, do: [{"pk_test_module_secrets; DROP TABLE x", "uuid", "secret"}]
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
  alias PhoenixKit.Test.MalformedEncryptedColumnsModule
  alias PhoenixKit.Test.Repo

  @new_secret "brand-new-secret-well-over-min-length"

  setup do
    original_dedicated = Application.get_env(:phoenix_kit, :integrations_encryption_key)
    original_flat = Application.get_env(:phoenix_kit, :secret_key_base)

    on_exit(fn ->
      restore_env(:integrations_encryption_key, original_dedicated)
      restore_env(:secret_key_base, original_flat)
      ModuleRegistry.unregister(EncryptedColumnsModule)
      ModuleRegistry.unregister(MalformedEncryptedColumnsModule)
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

  test "a malformed declaration refuses the rotation" do
    ModuleRegistry.register(MalformedEncryptedColumnsModule)

    assert {:error, {:module_columns, message}} = KeyRotation.rotate(@new_secret)
    assert message =~ "malformed"
    assert {:error, {:module_columns, _}} = KeyRotation.rotate(@new_secret, dry_run: true)
  end
end
