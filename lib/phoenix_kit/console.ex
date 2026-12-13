defmodule PhoenixKit.Console do
  @moduledoc """
  Deprecated: renamed to `PhoenixKit.CLI`, which has the same functions. This module
  delegates to it so existing `rpc` calls and scripts keep working, and goes away in a
  later release.

  The name "console" now belongs to PhoenixKit Console, the central console that sites
  link to.
  """

  alias PhoenixKit.CLI

  @typedoc "Deprecated: `t:PhoenixKit.CLI.setting/0`."
  @type setting :: CLI.setting()

  @typedoc "Deprecated: `t:PhoenixKit.CLI.module_row/0`."
  @type module_row :: CLI.module_row()

  @deprecated "Use PhoenixKit.CLI.settings_list/0"
  defdelegate settings_list(), to: CLI

  @deprecated "Use PhoenixKit.CLI.settings_get/1"
  defdelegate settings_get(key), to: CLI

  @deprecated "Use PhoenixKit.CLI.settings_set/2"
  defdelegate settings_set(key, value), to: CLI

  @deprecated "Use PhoenixKit.CLI.known_setting?/1"
  defdelegate known_setting?(key), to: CLI

  @deprecated "Use PhoenixKit.CLI.modules_list/0"
  defdelegate modules_list(), to: CLI

  @deprecated "Use PhoenixKit.CLI.module_enable/1"
  defdelegate module_enable(key), to: CLI

  @deprecated "Use PhoenixKit.CLI.module_disable/1"
  defdelegate module_disable(key), to: CLI
end
