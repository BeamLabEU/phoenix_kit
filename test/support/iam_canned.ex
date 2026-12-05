defmodule PhoenixKit.Test.IamCanned do
  @moduledoc """
  Canned Amazon answers for tests of the temporary admin key provisioning
  (`PhoenixKit.AWS.IamProvisioner`), to be returned by the responder of
  `PhoenixKit.Test.AwsHttpRecorder`.

  `answer/2` takes the request and a map of overrides from an action name
  (`"GetCallerIdentity"`, `"GetUser"`, `"CreateUser"`, `"ListUserTags"`,
  `"PutUserPolicy"`, `"ListAccessKeys"`, `"CreateAccessKey"`, `"DeleteAccessKey"`)
  to an answer (`{status, body}`) or a function of the request that returns one.
  Without an override an action gets the answer of a user PhoenixKit does not have
  yet: the user is absent and is created, with no key. Requests to SES are
  answered as a production account. Every key and secret here is made up.
  """

  alias PhoenixKit.Test.SESCanned

  @admin_key_id "AKIAFAKEADMIN0000001"
  @admin_secret "AdminSecretMustNotLeak/0123+abcdefXYZ"
  @admin_token "FakeSessionTokenMustNotLeak/Zz09+Qq"
  @new_key_id "AKIAFAKENEWKEY000001"
  @new_secret "NewSecretMustNotLeak/9876+zyxwvuTSR"

  def admin_key_id, do: @admin_key_id
  def admin_secret, do: @admin_secret
  def admin_token, do: @admin_token
  def new_key_id, do: @new_key_id
  def new_secret, do: @new_secret

  @doc "Every secret value that must never show up, raw and URL-encoded."
  def secrets do
    for secret <- [@admin_secret, @admin_token, @new_secret],
        value <- [secret, URI.encode_www_form(secret)],
        do: value
  end

  @doc "The `Action` of a request to IAM or STS, or `nil` for any other request."
  def action({:post, url, _headers, body}) do
    if String.contains?(url, "://iam.") or String.contains?(url, "://sts.") do
      body |> URI.decode_query() |> Map.get("Action")
    end
  end

  def action(_request), do: nil

  @doc "The decoded form parameters of a request body."
  def params({_method, _url, _headers, body}), do: URI.decode_query(body)

  def answer(request, overrides \\ %{}) do
    case action(request) do
      nil -> SESCanned.answer(request, fn _region -> :production end)
      action -> respond(action, Map.get(overrides, action), request)
    end
  end

  defp respond(_action, fun, request) when is_function(fun, 1), do: fun.(request)
  defp respond(_action, {_status, _body} = answer, _request), do: answer
  defp respond(_action, {_status, _body, _headers} = answer, _request), do: answer
  defp respond(action, nil, _request), do: default(action)

  def default("GetCallerIdentity"),
    do: {200, caller_xml("arn:aws:iam::123456789012:user/phoenixkit-setup-temp")}

  def default("GetUser"), do: error(404, "NoSuchEntity", "The user cannot be found.")
  def default("CreateUser"), do: {200, empty_xml("CreateUser")}
  def default("PutUserPolicy"), do: {200, empty_xml("PutUserPolicy")}
  def default("ListAccessKeys"), do: {200, keys_xml(0)}
  def default("CreateAccessKey"), do: {200, new_key_xml()}
  def default("DeleteAccessKey"), do: {200, empty_xml("DeleteAccessKey")}
  def default("ListUserTags"), do: {200, tags_xml([{"created-by", "phoenix_kit"}])}

  def caller_xml(arn) do
    """
    <GetCallerIdentityResponse xmlns="https://sts.amazonaws.com/doc/2011-06-15/">
      <GetCallerIdentityResult>
        <Arn>#{arn}</Arn>
        <UserId>AIDAFAKEFAKEFAKEFAKE</UserId>
        <Account>123456789012</Account>
      </GetCallerIdentityResult>
    </GetCallerIdentityResponse>
    """
  end

  def error(status, code, message) do
    {status,
     """
     <ErrorResponse xmlns="https://iam.amazonaws.com/doc/2010-05-08/">
       <Error><Type>Sender</Type><Code>#{code}</Code><Message>#{message}</Message></Error>
       <RequestId>req-1</RequestId>
     </ErrorResponse>
     """}
  end

  def empty_xml(action) do
    ~s(<#{action}Response xmlns="https://iam.amazonaws.com/doc/2010-05-08/"><ResponseMetadata><RequestId>req-1</RequestId></ResponseMetadata></#{action}Response>)
  end

  def user_xml(name) do
    """
    <GetUserResponse xmlns="https://iam.amazonaws.com/doc/2010-05-08/">
      <GetUserResult><User><UserName>#{name}</UserName></User></GetUserResult>
    </GetUserResponse>
    """
  end

  def tags_xml(tags) do
    members =
      Enum.map_join(tags, fn {key, value} ->
        "<member><Value>#{value}</Value><Key>#{key}</Key></member>"
      end)

    """
    <ListUserTagsResponse xmlns="https://iam.amazonaws.com/doc/2010-05-08/">
      <ListUserTagsResult><IsTruncated>false</IsTruncated><Tags>#{members}</Tags></ListUserTagsResult>
    </ListUserTagsResponse>
    """
  end

  def keys_xml(count) do
    members =
      Enum.map_join(1..count//1, fn n ->
        "<member><AccessKeyId>AKIAFAKEEXISTING00000#{n}</AccessKeyId><Status>Active</Status></member>"
      end)

    """
    <ListAccessKeysResponse xmlns="https://iam.amazonaws.com/doc/2010-05-08/">
      <ListAccessKeysResult><AccessKeyMetadata>#{members}</AccessKeyMetadata><IsTruncated>false</IsTruncated></ListAccessKeysResult>
    </ListAccessKeysResponse>
    """
  end

  def new_key_xml do
    """
    <CreateAccessKeyResponse xmlns="https://iam.amazonaws.com/doc/2010-05-08/">
      <CreateAccessKeyResult>
        <AccessKey>
          <UserName>phoenixkit-ses-example-com-main</UserName>
          <AccessKeyId>#{@new_key_id}</AccessKeyId>
          <Status>Active</Status>
          <SecretAccessKey>#{@new_secret}</SecretAccessKey>
        </AccessKey>
      </CreateAccessKeyResult>
    </CreateAccessKeyResponse>
    """
  end
end
