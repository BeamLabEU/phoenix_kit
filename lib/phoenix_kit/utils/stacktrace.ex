defmodule PhoenixKit.Utils.Stacktrace do
  @moduledoc false
  # What a log may keep of a stacktrace.

  @doc false
  # A frame with its arguments replaced by their count: the
  # `{module, function, arguments, location}` of a call and the
  # `{fun, arguments, location}` of an anonymous function. The arguments can be
  # anything the failed call was given.
  def without_arguments({module, function, arguments, location}) when is_list(arguments),
    do: {module, function, length(arguments), location}

  def without_arguments({fun, arguments, location}) when is_list(arguments),
    do: {fun, length(arguments), location}

  def without_arguments(frame), do: frame
end
