defmodule PhoenixKit.Install.MailerConfigIdempotenceTest do
  @moduledoc """
  `MailerConfig.add_mailer_configuration/1` reads the project through Igniter,
  so a second run (an update after the install) finds what the first one wrote
  and adds nothing, whatever the process's working directory holds.
  """
  use ExUnit.Case, async: true

  import Igniter.Test

  alias PhoenixKit.Install.MailerConfig

  defp content(igniter, path) do
    {:ok, source} = Rewrite.source(igniter.rewrite, path)
    Rewrite.Source.get(source, :content)
  end

  defp count(text, needle), do: length(String.split(text, needle)) - 1

  test "a second run adds no second copy of either block" do
    once =
      test_project(files: %{"config/dev.exs" => "import Config\n"})
      |> MailerConfig.add_mailer_configuration()

    twice = MailerConfig.add_mailer_configuration(once)

    assert twice.issues == []
    prod = content(twice, "config/prod.exs")
    assert count(prod, "# Configure PhoenixKit mailer for production") == 1

    dev = content(twice, "config/dev.exs")
    assert count(dev, "Swoosh.Adapters.Local") == 1
  end

  test "an existing prod.exs in the project gets the pointer, not a new file" do
    igniter =
      test_project(
        files: %{
          "config/config.exs" => "import Config\n",
          "config/prod.exs" => "import Config\nconfig :x, y: 1\n"
        }
      )
      |> MailerConfig.add_mailer_configuration()

    assert igniter.issues == []
    prod = content(igniter, "config/prod.exs")
    assert prod =~ "config :x, y: 1"
    assert count(prod, "# Configure PhoenixKit mailer for production") == 1
  end
end
