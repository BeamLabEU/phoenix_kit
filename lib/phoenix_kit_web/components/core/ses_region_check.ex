defmodule PhoenixKitWeb.Components.Core.SESRegionCheck do
  @moduledoc """
  The Amazon SES region select of the connection form and the result of its
  "Check regions" button.

  `region_field/4` turns the provider's `aws_region` field into one with options
  (every region of `PhoenixKit.AWS.SESRegions`, the saved one when it is not in
  the list, and, after a check, each region's status and verified domains, the
  production ones first). `region_check/1` renders the button's result: an
  error, or one row per region with what to do about it.

  Both forms (`Live.Settings.IntegrationForm` and
  `Live.Integrations.MyIntegrationForm`) use the same pieces; the state lives in
  `PhoenixKitWeb.Live.Integrations.SESRegionCheckState`. The result is an assign
  of the open form: nothing here stores anything, and nothing holds the key.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  alias PhoenixKit.AWS.SESAccount
  alias PhoenixKit.AWS.SESRegionProbe
  alias PhoenixKit.AWS.SESRegions
  alias PhoenixKit.Utils.Number

  # How many verified domains a region's row names; the rest is a count.
  @shown_identities 3

  @doc """
  The results of a check, cut down to what the page shows of them: the first
  few verified identities of each region and their total (`verified_count`).
  An account can hold thousands of identities per region, and the result lives
  in the form's assigns. Whether a region has any stays readable from the list.
  """
  @spec compact_results([SESRegionProbe.result()]) :: [map()]
  def compact_results(results), do: Enum.map(results, &compact_result/1)

  defp compact_result(%{account: %{verified: verified} = account} = result)
       when is_list(verified) do
    account =
      Map.merge(account, %{
        verified: Enum.take(verified, @shown_identities),
        verified_count: length(verified)
      })

    %{result | account: account}
  end

  defp compact_result(result), do: result

  @doc """
  The field to render for `field` of `provider`.

  Only the `aws_region` field of Amazon SES changes: it gets its options (see the
  moduledoc). Any other field is returned as it is.
  """
  @spec region_field(map() | nil, map(), map(), map() | nil) :: map()
  def region_field(%{key: "aws_ses"}, %{key: "aws_region"} = field, data, probe) do
    Map.put(field, :options, region_options(saved_region(data), probe))
  end

  def region_field(_provider, field, _data, _probe), do: field

  @doc """
  What the field shows as typed: the form's region for the SES region field,
  the typed value of the form for any other.
  """
  @spec typed_value(map() | nil, map(), map(), String.t()) :: String.t() | nil
  def typed_value(%{key: "aws_ses"}, %{key: "aws_region"}, _form_values, region), do: region
  def typed_value(_provider, field, form_values, _region), do: Map.get(form_values, field.key)

  @doc """
  The attributes of the `<fieldset>` that holds the Access Key ID or the Secret
  Access Key of an Amazon SES connection form; none for any other field.

  LiveView patches every input that is not focused back to what the server
  rendered, and the typed key and secret are not rendered back (they must not sit
  in an assign). Pressing "Check regions" or choosing a region would therefore
  blank them. `phx-update="ignore"` keeps the browser's typed text through those
  re-renders. An ignored element is never patched, so its id says when it must be
  a new element instead: the mode and the connection (Create moves the page to
  the saved connection) and the generation, which
  `SESRegionCheckState.credentials_saved/1` raises on every successful save. A
  saved secret is then shown as the "already configured" placeholder again, not
  left in the box as typed.
  """
  @spec credential_attrs(map() | nil, map(), atom(), String.t() | nil, non_neg_integer()) ::
          keyword()
  def credential_attrs(%{key: "aws_ses"}, %{key: key}, live_action, uuid, generation)
      when key in ["access_key", "secret_key"] do
    [
      id: "aws-ses-#{key}-#{live_action}-#{uuid || "new"}-#{generation}",
      "phx-update": "ignore"
    ]
  end

  def credential_attrs(_provider, _field, _live_action, _uuid, _generation), do: []

  @doc """
  The attributes of the `<div>` around the Connection Name input of an Amazon SES
  form; none for any other provider. The same reason and the same id rule as
  `credential_attrs/5`: a typed name is not rendered back, so a re-render by
  Check regions or by a region change would reset it (a rename in an edit form
  would revert). A successful save renews it, so it shows the saved name.
  """
  @spec name_attrs(map() | nil, atom(), String.t() | nil, non_neg_integer()) :: keyword()
  def name_attrs(%{key: "aws_ses"}, live_action, uuid, generation) do
    [
      id: "aws-ses-name-#{live_action}-#{uuid || "new"}-#{generation}",
      "phx-update": "ignore"
    ]
  end

  def name_attrs(_provider, _live_action, _uuid, _generation), do: []

  @doc "The region saved in a connection's data, trimmed; `\"\"` when there is none."
  @spec saved_region(map() | nil) :: String.t()
  def saved_region(%{"aws_region" => region}) when is_binary(region), do: String.trim(region)
  def saved_region(_data), do: ""

  @doc """
  The options of the region select: the saved region first when it is not in the
  list (marked "(saved)", so a save that only renames keeps it), then the
  list, production regions first once a check has run.
  """
  @spec region_options(String.t(), map() | nil) :: [%{value: String.t(), label: String.t()}]
  def region_options(saved, probe) do
    results = Map.new(probe_results(probe), &{&1.region, &1})
    ordered = probed_first(SESRegions.list(), probe_results(probe))

    options =
      for {code, name} <- ordered do
        %{value: code, label: option_label(code, name, results[code])}
      end

    if saved == "" or SESRegions.known?(saved) do
      options
    else
      [%{value: saved, label: gettext("%{region} (saved)", region: saved)} | options]
    end
  end

  defp probed_first(list, []), do: list

  defp probed_first(list, results) do
    order = results |> Enum.map(& &1.region) |> Enum.with_index() |> Map.new()
    Enum.sort_by(list, fn {code, _name} -> Map.get(order, code, map_size(order)) end)
  end

  defp option_label(code, name, nil), do: "#{code} · #{name}"

  defp option_label(code, name, result) do
    ["#{code} · #{name}", status_label(result), domains_label(result)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp probe_results(%{results: results}) when is_list(results), do: results
  defp probe_results(_probe), do: []

  # ── Labels ──────────────────────────────────────────────────────────────

  @doc "The status of a probe result as a word, \"(probably)\" when it was inferred."
  @spec status_label(SESRegionProbe.result()) :: String.t()
  def status_label(%{status: :no_answer, error: :throttled}),
    do: gettext("No answer (AWS busy, try again)")

  def status_label(%{status: :no_answer, error: {:aws, _code}}),
    do: gettext("No answer (AWS error)")

  def status_label(%{status: status, account: account}) do
    label = status_text(status)

    if match?(%{exact?: false}, account) and status in [:production, :sandbox],
      do: gettext("%{status} (probably)", status: label),
      else: label
  end

  defp status_text(:production), do: gettext("Production")
  defp status_text(:sandbox), do: gettext("Sandbox")
  defp status_text(:paused), do: gettext("Paused")
  defp status_text(:not_enabled), do: gettext("Not enabled")
  defp status_text(:denied), do: gettext("Access denied")
  defp status_text(:no_answer), do: gettext("No answer")

  defp domains_label(%{account: %{verified: [_ | _] = verified} = account}) do
    shown = Enum.take(verified, @shown_identities)

    case Map.get(account, :verified_count, length(verified)) - length(shown) do
      0 -> Enum.join(shown, ", ")
      more -> Enum.join(shown, ", ") <> " " <> ngettext("+%{count} more", "+%{count} more", more)
    end
  end

  # The account answered, but the key may not list its identities.
  defp domains_label(%{account: %{verified_read?: false, exact?: true}}),
    do: gettext("Not readable with this key")

  defp domains_label(_result), do: nil

  defp quota_label(%{account: %{max_24h: max, max_rate: rate}}) do
    max_text = if max == -1.0, do: gettext("unlimited"), else: Number.format(round(max))
    gettext("%{max}/day, %{rate}/s", max: max_text, rate: Number.format(round(rate)))
  end

  defp quota_label(_result), do: nil

  defp badge_class(:production), do: "badge-success"
  defp badge_class(:sandbox), do: "badge-warning"
  defp badge_class(:paused), do: "badge-error"
  defp badge_class(_status), do: "badge-ghost"

  # The console opens in the region asked for: its account page is where the
  # sandbox is left and where a paused account says why.
  @doc "The SES account page of `region` in the AWS console."
  @spec account_url(String.t()) :: String.t()
  def account_url(region),
    do: "https://#{region}.console.aws.amazon.com/ses/home?region=#{region}#/account"

  defp error_text(:missing_key_id), do: gettext("Enter the access key ID to check regions.")
  defp error_text(:missing_secret), do: gettext("Enter the secret access key to check regions.")

  defp error_text(:retype_secret),
    do: gettext("The access key ID differs from the saved one: type the secret too.")

  defp error_text(:invalid_credentials),
    do: gettext("AWS does not accept this key. Check the access key ID and the secret.")

  defp error_text(:unavailable),
    do: gettext("Could not reach AWS to check the key. Try again in a moment.")

  defp error_text(_other), do: gettext("The check stopped unexpectedly. Try again in a moment.")

  # ── Components ──────────────────────────────────────────────────────────

  @doc """
  The "Check regions" button, to sit among the form's buttons. It submits the
  connection form with `_intent=probe_regions`, which the form's `save_form`
  sends to the probe instead of saving.
  """
  attr :probing, :boolean, required: true

  def check_button(assigns) do
    ~H"""
    <button
      id="aws-ses-check-regions"
      type="submit"
      name="_intent"
      value="probe_regions"
      formnovalidate
      class="btn btn-outline"
      disabled={@probing}
      phx-disable-with={gettext("Checking…")}
    >
      <.icon :if={!@probing} name="hero-globe-alt" class="w-4 h-4" />
      <span :if={@probing} class="loading loading-spinner loading-xs"></span>
      {if @probing, do: gettext("Checking regions…"), else: gettext("Check regions")}
    </button>
    """
  end

  @doc "The result of the last check: an error, or a row per region."
  attr :probe, :map, default: nil
  attr :probing, :boolean, default: false

  def region_check(assigns) do
    results = probe_results(assigns.probe)

    assigns =
      assigns
      |> assign(:inexact?, Enum.any?(results, &inexact?/1))
      |> assign(:truncated?, Enum.any?(results, &truncated?/1))

    ~H"""
    <div id="aws-ses-region-check" class="space-y-3" aria-live="polite">
      <p :if={@probing} id="aws-ses-region-check-running" class="text-sm text-base-content/70">
        {gettext("Asking AWS about every region. This takes a few seconds.")}
      </p>

      <div
        :if={@probe && @probe.error}
        id="aws-ses-region-check-error"
        class="alert alert-warning text-sm"
        role="alert"
      >
        <.icon name="hero-exclamation-triangle" class="w-5 h-5 shrink-0" />
        <span>{error_text(@probe.error)}</span>
      </div>

      <p
        :if={@probe && @probe.notice == :cooldown}
        id="aws-ses-region-check-cooldown"
        class="text-sm text-base-content/70"
      >
        {gettext("Checked a moment ago. Wait a few seconds before checking again.")}
      </p>

      <p
        :if={@probe && @probe.notice == :limit}
        id="aws-ses-region-check-limit"
        class="text-sm text-base-content/70"
      >
        {gettext("Too many checks. Try again in a few minutes.")}
      </p>

      <div
        :if={@probe && @probe.auto_selected}
        id="aws-ses-region-check-auto"
        class="alert alert-info text-sm"
      >
        <.icon name="hero-information-circle" class="w-5 h-5 shrink-0" />
        <span>
          {gettext(
            "Only one region has production access and a verified domain, so %{region} is selected.",
            region: @probe.auto_selected
          )}
        </span>
      </div>

      <div :if={probe_results(@probe) != []} class="overflow-x-auto max-h-80 overflow-y-auto">
        <table id="aws-ses-region-check-table" class="table table-xs">
          <thead>
            <tr>
              <th>{gettext("Region")}</th>
              <th>{gettext("Status")}</th>
              <th>{gettext("Quota")}</th>
              <th>{gettext("Verified")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={result <- probe_results(@probe)} id={"aws-region-row-#{result.region}"}>
              <td class="whitespace-nowrap">
                <span class="font-mono">{result.region}</span>
                <span class="text-base-content/50">{SESRegions.name(result.region)}</span>
              </td>
              <td class="whitespace-nowrap">
                <span class={["badge badge-sm", badge_class(result.status)]}>
                  {status_label(result)}
                </span>
                <.explanation result={result} />
              </td>
              <td class="whitespace-nowrap">{quota_label(result)}</td>
              <td>{domains_label(result)}</td>
            </tr>
          </tbody>
        </table>
      </div>

      <p
        :if={@truncated?}
        id="aws-ses-region-check-truncated"
        class="text-xs text-base-content/60"
      >
        {gettext(
          "Some accounts have more identities than are read here (the first %{count} per region): the verified domains shown may be incomplete.",
          count: SESAccount.max_identities()
        )}
      </p>

      <p :if={@inexact?} id="aws-ses-region-check-inexact" class="text-xs text-base-content/60">
        {gettext(
          "\"Probably\" means the status was read from the send quota only. Update the key's policy (copy it again from the instructions below) to see the exact status and the verified domains."
        )}
      </p>
    </div>
    """
  end

  attr :result, :map, required: true

  # Under review (PROBATION): the account still sends, and its page says why.
  defp explanation(%{result: %{status: status, account: %{enforcement: "PROBATION"}}} = assigns)
       when status in [:production, :sandbox] do
    ~H"""
    <a
      href={account_url(@result.region)}
      target="_blank"
      rel="noopener noreferrer"
      class="link link-warning ml-2"
    >
      {gettext("Under review by AWS: open the account dashboard")}
    </a>
    """
  end

  defp explanation(%{result: %{status: :sandbox}} = assigns) do
    ~H"""
    <a
      href={account_url(@result.region)}
      target="_blank"
      rel="noopener noreferrer"
      class="link link-primary ml-2"
    >
      {gettext("Request production access")}
    </a>
    """
  end

  defp explanation(%{result: %{status: :paused}} = assigns) do
    ~H"""
    <a
      href={account_url(@result.region)}
      target="_blank"
      rel="noopener noreferrer"
      class="link link-primary ml-2"
    >
      {gettext("Open the account dashboard")}
    </a>
    """
  end

  defp explanation(%{result: %{status: :not_enabled}} = assigns) do
    ~H"""
    <span class="text-base-content/60 ml-2">
      {gettext("The region is off for this account, or the key is seconds old.")}
    </span>
    """
  end

  defp explanation(%{result: %{status: :denied}} = assigns) do
    ~H"""
    <span class="text-base-content/60 ml-2">
      {gettext(
        "This key may not read the SES account here (its policy, or an organisation policy). Sending may still work."
      )}
    </span>
    """
  end

  defp explanation(assigns), do: ~H""

  defp truncated?(%{account: %{verified_truncated?: true}}), do: true
  defp truncated?(_result), do: false

  defp inexact?(%{account: %{exact?: false}}), do: true
  defp inexact?(_result), do: false
end
