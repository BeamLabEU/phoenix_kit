defmodule PhoenixKit.Test.SESCanned do
  @moduledoc """
  Canned Amazon answers for tests of the SES account and region checks, to be
  returned by the responder of `PhoenixKit.Test.AwsHttpRecorder`.

  `answer/2` takes the request and a function from the region to a *scenario*
  (`:production`, `:sandbox`, `:paused`, `:under_review`, `:old_policy_production`,
  `:old_policy_sandbox`, `:old_policy_denied`, `:denied`, `:not_enabled`, `:throttled`,
  `:no_identity_list`, `:no_identity_list_shutdown`,
  `:production_no_identities` (production, nothing verified), `:production_many_identities`
  (production, every page of identities has a next one), `:production_six_domains` (production,
  six verified domains),
  `:server_error`, or `:hang` to block until the task is killed) and answers the
  way AWS does: STS, SES v2 `GetAccount` and `ListEmailIdentities`, SES v1
  `GetSendQuota`. STS is answered 200 for any endpoint and region — a test of
  the partition-aware pre-check (`SESRegionProbe`) names its own responder.
  """

  @header {"x-amzn-ErrorType", "AccessDeniedException:http://internal.amazon.com/coral/"}

  @doc "The region in the URL of a request."
  def region(url) do
    # The region is the first label after `email.`/`sts.`, whatever DNS suffix
    # the partition uses (amazonaws.com, .com.cn, .eu, ...).
    case Regex.run(~r{^https://(?:email|sts)\.([a-z0-9-]+)\.}, url) do
      [_, region] -> region
      _ -> nil
    end
  end

  def answer({method, url, _headers, body}, scenarios) do
    region = region(url)
    scenario = scenarios.(region)
    respond(operation(method, url, body), scenario)
  end

  defp operation(:post, url, body) do
    cond do
      String.contains?(url, "://sts.") -> :sts
      body =~ "GetSendQuota" -> :quota
      true -> :other
    end
  end

  defp operation(:get, url, _body) do
    cond do
      String.contains?(url, "/v2/email/account") -> :account
      String.contains?(url, "/v2/email/identities") -> :identities
      true -> :other
    end
  end

  defp operation(_method, _url, _body), do: :other

  defp respond(:sts, _scenario), do: {200, sts_body()}

  defp respond(_operation, :hang), do: Process.sleep(:infinity)
  defp respond(_operation, :server_error), do: {500, ~s({"message":"boom"})}

  defp respond(_operation, :not_enabled),
    do:
      {403, ~s({"message":"The security token included in the request is invalid."}),
       [{"x-amzn-ErrorType", "UnrecognizedClientException"}]}

  defp respond(_operation, :denied), do: denied()

  defp respond(_operation, :throttled),
    do:
      {429, ~s({"message":"Too many requests"}),
       [{"x-amzn-ErrorType", "TooManyRequestsException"}]}

  defp respond(:account, :old_policy_denied), do: denied()
  defp respond(:identities, :old_policy_denied), do: denied()
  defp respond(:account, :old_policy_production), do: denied()
  defp respond(:identities, :old_policy_production), do: denied()
  defp respond(:account, :old_policy_sandbox), do: denied()
  defp respond(:identities, :old_policy_sandbox), do: denied()

  defp respond(:quota, :old_policy_denied), do: denied_xml()
  defp respond(:quota, :old_policy_production), do: {200, quota_xml(50_000.0, 14.0, 3.0)}
  defp respond(:quota, :old_policy_sandbox), do: {200, quota_xml(200.0, 1.0, 0.0)}

  defp respond(:account, scenario)
       when scenario in [
              :production_no_identities,
              :production_many_identities,
              :production_six_domains
            ],
       do: {200, account_json(true, true, "HEALTHY", 50_000.0, 14.0)}

  defp respond(:identities, :production_no_identities), do: {200, ~s({"EmailIdentities":[]})}

  defp respond(:identities, :production_six_domains),
    do:
      {200,
       JSON.encode!(%{
         "EmailIdentities" =>
           for n <- 1..6 do
             %{"IdentityName" => "d#{n}.example.com", "VerificationStatus" => "SUCCESS"}
           end
       })}

  defp respond(:identities, :production_many_identities),
    do:
      {200,
       JSON.encode!(%{
         "EmailIdentities" => [
           %{"IdentityName" => "many.example.com", "VerificationStatus" => "SUCCESS"}
         ],
         "NextToken" => "more"
       })}

  defp respond(:account, :production),
    do: {200, account_json(true, true, "HEALTHY", 50_000.0, 14.0)}

  defp respond(:account, :sandbox), do: {200, account_json(false, true, "HEALTHY", 200.0, 1.0)}
  defp respond(:account, :paused), do: {200, account_json(true, false, "HEALTHY", 50_000.0, 14.0)}

  defp respond(:account, :under_review),
    do: {200, account_json(true, true, "PROBATION", 50_000.0, 14.0)}

  # A key that may read the account but not list its identities.
  defp respond(:account, :no_identity_list),
    do: {200, account_json(true, true, "HEALTHY", 50_000.0, 14.0)}

  defp respond(:account, :no_identity_list_shutdown),
    do: {200, account_json(true, true, "SHUTDOWN", 50_000.0, 14.0)}

  defp respond(:identities, scenario)
       when scenario in [:no_identity_list, :no_identity_list_shutdown],
       do: denied()

  defp respond(:identities, _scenario), do: {200, identities_json()}
  defp respond(_operation, _scenario), do: {200, "{}"}

  defp denied do
    {403,
     ~s({"message":"User: arn:aws:iam::123456789012:user/ses is not authorized to perform: ses:GetAccount on resource: *"}),
     [@header]}
  end

  defp denied_xml do
    {403,
     "<ErrorResponse><Error><Type>Sender</Type><Code>AccessDenied</Code><Message>no</Message></Error></ErrorResponse>"}
  end

  def sts_body do
    """
    <GetCallerIdentityResponse xmlns="https://sts.amazonaws.com/doc/2011-06-15/">
      <GetCallerIdentityResult>
        <Arn>arn:aws:iam::123456789012:user/ses</Arn>
        <UserId>AIDAFAKEFAKEFAKEFAKE</UserId>
        <Account>123456789012</Account>
      </GetCallerIdentityResult>
    </GetCallerIdentityResponse>
    """
  end

  def account_json(production?, sending?, enforcement, max, rate) do
    JSON.encode!(%{
      "ProductionAccessEnabled" => production?,
      "SendingEnabled" => sending?,
      "EnforcementStatus" => enforcement,
      "SendQuota" => %{"Max24HourSend" => max, "MaxSendRate" => rate, "SentLast24Hours" => 3.0}
    })
  end

  def identities_json do
    JSON.encode!(%{
      "EmailIdentities" => [
        %{"IdentityName" => "example.com", "VerificationStatus" => "SUCCESS"},
        %{"IdentityName" => "pending.example.org", "VerificationStatus" => "PENDING"},
        %{"IdentityName" => "me@example.net", "VerificationStatus" => "SUCCESS"}
      ]
    })
  end

  def quota_xml(max, rate, sent) do
    """
    <GetSendQuotaResponse xmlns="http://ses.amazonaws.com/doc/2010-12-01/">
      <GetSendQuotaResult>
        <Max24HourSend>#{max}</Max24HourSend>
        <MaxSendRate>#{rate}</MaxSendRate>
        <SentLast24Hours>#{sent}</SentLast24Hours>
      </GetSendQuotaResult>
    </GetSendQuotaResponse>
    """
  end
end
