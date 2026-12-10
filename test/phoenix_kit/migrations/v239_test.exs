defmodule PhoenixKit.Migrations.Postgres.V239Test do
  @moduledoc """
  V239's `last_used_at` on session tokens, run as the real SQL: present and nullable, the
  backfill copying `inserted_at` so an expired session stays expired, a rollback and a re-run,
  the connection's lock_timeout left alone, and the manifest declaring it.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.API.KeyTestSupport
  alias PhoenixKit.Migrations.ExpectedSchema
  alias PhoenixKit.Migrations.Postgres.V239
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.Auth

  defp run(statements), do: Enum.each(statements, &Repo.query!/1)
  defp query(sql, params \\ []), do: Repo.query!(sql, params).rows

  defp marker do
    [[marker]] = query("SELECT obj_description('public.phoenix_kit'::regclass)")
    marker
  end

  defp column do
    query("""
    SELECT data_type, is_nullable FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'phoenix_kit_users_tokens'
      AND column_name = 'last_used_at'
    """)
  end

  # A token row as code older than V239 wrote it: no `last_used_at` to write.
  defp insert_token!(user_uuid, context, days_ago) do
    token = :crypto.strong_rand_bytes(32)

    query(
      """
      INSERT INTO public.phoenix_kit_users_tokens (token, context, user_uuid, inserted_at)
      VALUES ($1, $2, $3, now() - make_interval(days => $4))
      """,
      [token, context, Ecto.UUID.dump!(user_uuid), days_ago]
    )

    token
  end

  defp times(token) do
    [[inserted_at, last_used_at]] =
      query(
        "SELECT inserted_at, last_used_at FROM public.phoenix_kit_users_tokens WHERE token = $1",
        [token]
      )

    {inserted_at, last_used_at}
  end

  test "the chain is at 239 or later, with a nullable timestamptz last_used_at" do
    assert String.to_integer(marker()) >= 239
    assert column() == [["timestamp with time zone", "YES"]]
  end

  test "the backfill copies inserted_at into session rows and revives nothing" do
    user = KeyTestSupport.register_user!()
    run(V239.down_statements("public"))

    live = insert_token!(user.uuid, "session", 30)
    expired = insert_token!(user.uuid, "session", 61)
    other = insert_token!(user.uuid, "confirm", 1)

    run(V239.up_statements("public"))

    {inserted_at, last_used_at} = times(live)
    assert last_used_at == inserted_at
    {inserted_at, last_used_at} = times(expired)
    assert last_used_at == inserted_at
    assert {_, nil} = times(other)

    assert Auth.get_user_by_session_token(live).uuid == user.uuid
    refute Auth.get_user_by_session_token(expired)
    refute Auth.get_session_token_record(expired)
  end

  test "rolls back, forward, and again without change" do
    run(V239.down_statements("public"))
    assert column() == []
    assert marker() == "238"

    run(V239.down_statements("public"))
    assert column() == []

    run(V239.up_statements("public"))
    assert column() == [["timestamp with time zone", "YES"]]
    assert marker() == "239"

    run(V239.up_statements("public"))
    assert column() == [["timestamp with time zone", "YES"]]
  end

  test "a re-run leaves a last use already recorded alone" do
    user = KeyTestSupport.register_user!()
    token = Auth.generate_user_session_token(user)

    query(
      "UPDATE public.phoenix_kit_users_tokens SET inserted_at = now() - interval '90 days' WHERE token = $1",
      [token]
    )

    {_inserted_at, last_used_at} = times(token)
    run(V239.up_statements("public"))
    assert {_, ^last_used_at} = times(token)
    assert Auth.get_user_by_session_token(token)
  end

  test "up and down leave the connection's lock_timeout as they found it" do
    %{rows: [[before]]} = Repo.query!("SHOW lock_timeout")

    run(V239.down_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")

    run(V239.up_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")
  end

  test "the manifest declares the column" do
    ids = "public" |> ExpectedSchema.objects() |> Enum.map(& &1.id)
    assert "column:phoenix_kit_users_tokens.last_used_at" in ids
  end
end
