bash -s <<'PHOENIXKIT'
set -euo pipefail
export AWS_PAGER=""
aws() { command aws "$@" </dev/null; }
USER_NAME="phoenixkit-ses-example-com-main"
POLICY_NAME="phoenixkit-ses-setup"
if aws iam get-user --user-name "$USER_NAME" >/dev/null 2>&1; then
  TAG=$(aws iam list-user-tags --user-name "$USER_NAME" \
    --query "Tags[?Key=='created-by'].Value | [0]" --output text)
  if [ "$TAG" != "phoenix_kit" ]; then
    echo "An IAM user $USER_NAME exists and was not made by PhoenixKit. Pick another name."; exit 1
  fi
else
  aws iam create-user --user-name "$USER_NAME" --tags Key=created-by,Value=phoenix_kit >/dev/null
  aws iam wait user-exists --user-name "$USER_NAME"
fi
KEYS=$(aws iam list-access-keys --user-name "$USER_NAME" --query 'length(AccessKeyMetadata)' --output text)
case "$KEYS" in ''|*[!0-9]*) echo "Could not read the access keys of $USER_NAME"; exit 1;; esac
if [ "$KEYS" -ge 2 ]; then
  echo "$USER_NAME already has 2 access keys. Delete one: https://console.aws.amazon.com/iam/home#/users/details/$USER_NAME?section=security_credentials"; exit 1
fi
aws iam put-user-policy --user-name "$USER_NAME" --policy-name "$POLICY_NAME" \
  --policy-document "$(cat <<'POLICY'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "Send",
      "Effect": "Allow",
      "Action": [
        "ses:SendRawEmail",
        "ses:SendEmail",
        "ses:GetSendQuota",
        "ses:GetAccount",
        "ses:ListEmailIdentities"
      ],
      "Resource": "*"
    },
    {
      "Sid": "SetupInfrastructure",
      "Effect": "Allow",
      "Action": [
        "ses:CreateConfigurationSet",
        "ses:CreateConfigurationSetEventDestination",
        "ses:UpdateConfigurationSetEventDestination",
        "sns:CreateTopic",
        "sns:Subscribe",
        "sqs:CreateQueue",
        "sqs:GetQueueUrl",
        "sqs:SetQueueAttributes"
      ],
      "Resource": [
        "arn:aws:ses:eu-north-1:*:configuration-set/demo-emailing",
        "arn:aws:sns:eu-north-1:*:demo-email-events",
        "arn:aws:sqs:eu-north-1:*:demo-email-queue",
        "arn:aws:sqs:eu-north-1:*:demo-email-dlq"
      ]
    },
    {
      "Sid": "ReadDeliveryEvents",
      "Effect": "Allow",
      "Action": [
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage"
      ],
      "Resource": [
        "arn:aws:sqs:eu-north-1:*:demo-email-queue",
        "arn:aws:sqs:eu-north-1:*:demo-email-dlq"
      ]
    }
  ]
}
POLICY
)"
aws iam create-access-key --user-name "$USER_NAME" \
  --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text \
  | awk '{print "Access Key ID:     " $1 "\nSecret Access Key: " $2}'
PHOENIXKIT
