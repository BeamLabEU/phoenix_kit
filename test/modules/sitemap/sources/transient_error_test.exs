defmodule PhoenixKit.Modules.Sitemap.Sources.TransientErrorTest do
  @moduledoc """
  `Source.reraise_transient/2`: the built-in sources rescue their own errors (an
  optional module that is not installed, a table that does not exist), and must
  not swallow a database hiccup the same way, or a timeout publishes the sitemap
  without that source's URLs.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Modules.Sitemap.Sources.Source

  test "a lost connection and a cancelled or refused query are transient" do
    assert Source.transient_error?(%DBConnection.ConnectionError{message: "timeout"})

    for code <- [:query_canceled, :too_many_connections, :deadlock_detected, :admin_shutdown] do
      assert Source.transient_error?(%Postgrex.Error{postgres: %{code: code}})
    end
  end

  test "a missing table, and anything that is not a database error, is not" do
    refute Source.transient_error?(%Postgrex.Error{postgres: %{code: :undefined_table}})
    refute Source.transient_error?(%Postgrex.Error{postgres: %{code: :undefined_column}})
    refute Source.transient_error?(%RuntimeError{message: "boom"})
    refute Source.transient_error?(:timeout)
  end

  test "reraise_transient/2 raises the transient error again and lets the rest pass" do
    assert Source.reraise_transient(%RuntimeError{message: "boom"}, []) == :ok

    assert_raise DBConnection.ConnectionError, fn ->
      try do
        raise DBConnection.ConnectionError, "connection not available"
      rescue
        error -> Source.reraise_transient(error, __STACKTRACE__)
      end
    end
  end
end
