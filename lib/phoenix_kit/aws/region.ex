defmodule PhoenixKit.AWS.Region do
  @moduledoc """
  The shape of an AWS region code, checked before one goes into a hostname.
  """

  @doc """
  Whether `region` is shaped like an AWS region: a 2-4 letter prefix
  (`us-east-1` ... `eusc-de-east-1`) and a small number. It does not say the
  region exists.

  The pattern ends in `\\z`, not `$`: the latter also matches before a trailing
  newline, which would end up in a hostname.
  """
  @spec valid?(term()) :: boolean()
  def valid?(region) when is_binary(region) do
    Regex.match?(~r/^[a-z]{2,4}(-[a-z]+)+-\d{1,2}\z/, region)
  end

  def valid?(_region), do: false
end
