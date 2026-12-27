defmodule PhoenixKit.Install.MailerConfigTemplateTest do
  @moduledoc """
  What `mix phoenix_kit.install` appends to a host's `config/prod.exs`: a short
  pointer to the guide, not a hundred lines of commented how-to (which pointed
  at a file that does not exist and suggested literal AWS keys in config).
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Install.MailerConfig

  test "starts with the marker the installer checks before adding it again" do
    assert MailerConfig.get_prod_mailer_template()
           |> String.starts_with?("# Configure PhoenixKit mailer for production\n")
  end

  test "is a short pointer to the guide" do
    template = MailerConfig.get_prod_mailer_template()

    assert length(String.split(template, "\n", trim: true)) <= 12
    assert template =~ "https://hexdocs.pm/phoenix_kit/aws-email-setup.html"
    refute template =~ "AWS_SES_SETUP"
    refute template =~ "secret_access_key"
  end
end
