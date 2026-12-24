# AWS Email Setup Guide

How to send mail through Amazon SES from a PhoenixKit site, and how to receive
its delivery events (delivered, bounced, complained) through SNS and SQS.

Sending is part of PhoenixKit itself. Delivery events are the job of the
`phoenix_kit_emails` module; without it you need only the sending steps.

## The short version

1. In Settings → Integrations add an **Amazon SES** connection. Type its
   **Connection Name** first (it becomes part of the IAM user's name), then
   choose the region: the first field after the name.
2. Get an access key for an IAM user that has the **setup policy**: with the
   CloudShell script the connection form gives you (recommended), with a
   temporary admin key the site uses once, or by hand in the IAM console.
3. Paste the access key into the connection form and save.
4. Verify your sender in SES.
5. In Settings → Emails Transactional, set the sender on the **Sender
   Identity** tab, choose the connection on the **Default Integration** tab and
   send yourself a message from the **Test Send** tab.
6. In the same place, on the **Delivery Event Tracking** tab, open the
   **Amazon SES** row, add the connection as an account and press **Setup
   Infrastructure**.
7. Replace the setup policy with the **running policy**.

The policies below are the only ones the key needs. The connection form in
Settings → Integrations shows the same two, with your site's names and region
already filled in and a Copy button: prefer those over typing the placeholders
here by hand.

## IAM policies

The key needs more while the infrastructure is being created than it does
afterwards, so there are two policies, used one after the other.

In both, replace:

- `<region>` with the AWS region of the connection, for example `eu-north-1`;
- `<project>` with your project name: the site's project title in lower case,
  with every character outside `a-z`, `0-9` and `-` turned into `-` and the
  dashes at both ends removed. "My App!" gives `my-app`. A title that leaves
  nothing gives `myapp`.

### 1. Setup policy

Attach it before you create the connection and keep it until **Setup
Infrastructure** has succeeded.

```json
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
        "arn:aws:ses:<region>:*:configuration-set/<project>-emailing",
        "arn:aws:sns:<region>:*:<project>-email-events",
        "arn:aws:sqs:<region>:*:<project>-email-queue",
        "arn:aws:sqs:<region>:*:<project>-email-dlq"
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
        "arn:aws:sqs:<region>:*:<project>-email-queue",
        "arn:aws:sqs:<region>:*:<project>-email-dlq"
      ]
    }
  ]
}
```

### 2. Running policy

Once the setup has succeeded, replace the setup policy with this one. It is
the setup policy without the `SetupInfrastructure` statement: the key that
stays on your server can send and read its two queues, and can create or
reconfigure nothing.

```json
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
      "Sid": "ReadDeliveryEvents",
      "Effect": "Allow",
      "Action": [
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage"
      ],
      "Resource": [
        "arn:aws:sqs:<region>:*:<project>-email-queue",
        "arn:aws:sqs:<region>:*:<project>-email-dlq"
      ]
    }
  ]
}
```

### A site that only sends

With no delivery events there is nothing to set up, and the key needs the
`Send` statement alone:

```json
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
    }
  ]
}
```

### Things to know

- **Running the setup again needs the setup policy again.** The setup is safe
  to repeat: it finds what already exists and leaves it as it is.
- **A failed setup names what was missing.** When AWS refuses a call, the
  error shows the action it refused. Compare your policy with the setup
  policy above and try again.
- **If the project title changed after the setup,** the queues keep the names
  they were created with. Use those names in the policy: each account under
  Delivery Event Tracking shows its queue, topic and configuration set.
- **`ses:SendEmail` is not used today.** Mail is sent with `SendRawEmail`. The
  other action is in the policy so that a later move to the newer SES API
  breaks no key.
- **Almost no List or Describe permission is needed.** Older instructions asked
  for `sqs:ListQueues`, `sns:ListTopics`, `ses:ListConfigurationSets` and
  `ec2:DescribeRegions`, or for `ses:*`, `sqs:*` and `sns:*`. Nothing calls
  them; you can remove them. The two exceptions are in the policies on
  purpose: `ses:ListEmailIdentities` and `ses:GetAccount` are read-only and are
  used only by **Check regions**.

### What each permission is for

| When | What PhoenixKit does | IAM action |
|---|---|---|
| Sending | sends the message | `ses:SendRawEmail` |
| Test Connection | reads the send quota; if refused, the test still passes with a note | `ses:GetSendQuota` |
| Check regions | reads, in every SES region, whether the account is out of the sandbox, its quota and its verified domains; a key without these two actions gets a "probably" answer from the send quota | `ses:GetAccount`, `ses:ListEmailIdentities` |
| Test Connection, setup | asks AWS whose key this is | `sts:GetCallerIdentity` (allowed to every key, not in the policy) |
| Setup | creates the queue and the dead-letter queue, or finds them | `sqs:CreateQueue`, `sqs:GetQueueUrl` |
| Setup | sets who may send to and read the queues | `sqs:SetQueueAttributes` |
| Setup | creates the topic and subscribes the queue to it | `sns:CreateTopic`, `sns:Subscribe` |
| Setup | creates the configuration set and its event destination | `ses:CreateConfigurationSet`, `ses:CreateConfigurationSetEventDestination` |
| Setup | turns open and click tracking on or off on an event destination that already exists | `ses:UpdateConfigurationSetEventDestination` |
| Running | reads delivery events and removes the ones it has processed | `sqs:ReceiveMessage`, `sqs:DeleteMessage` |

The resources the setup creates:

| Resource | Name |
|---|---|
| SQS queue | `<project>-email-queue` |
| SQS dead-letter queue | `<project>-email-dlq` |
| SNS topic | `<project>-email-events` |
| SES configuration set | `<project>-emailing` |

## Step by step

### 1. Choose the region

In Settings → Integrations add an **Amazon SES** connection, type its
Connection Name, and choose the region: the first field after the name. Mail is sent from one region, and SES keeps the verified
identities and the sandbox state per region: the region decides the policy in
the script, the links of the instructions and where the key will send. Not sure
which region has your verified domain or production access? Paste a key later
and press **Check regions**: it shows, for that key, every region where SES
answers.

### 2. Get an access key

Three ways. They end the same: an IAM user made for this site, holding the setup
policy, and an access key for it.

#### The CloudShell script (recommended)

The connection form shows the script, made for your region and site, under
Setup Instructions → CloudShell script (it appears once the region is chosen).
It needs no copying of policies and no clicking through the IAM console.

1. Open [AWS CloudShell](https://us-east-1.console.aws.amazon.com/cloudshell/home?region=us-east-1)
   while signed in to AWS as the account owner or an administrator. It is a
   terminal in the browser; nothing is installed.
2. Copy the script from the form, paste it into CloudShell and press Enter.
3. Copy the two lines it prints (`Access Key ID` and `Secret Access Key`) into
   the form and save. The secret is shown once.

What the script does, in order:

- stops if an IAM user of that name exists and was not made by PhoenixKit (it
  carries the tag `created-by=phoenix_kit`), and says so;
- otherwise creates the user and waits until IAM shows it, or reuses the one it
  made earlier;
- stops if the user already has two access keys, with a link to delete one
  (nothing has been changed by then);
- sets the **setup policy** on it as an inline policy named
  `phoenixkit-ses-setup` (a connection of a user's own page gets the sending
  policy, `phoenixkit-ses-sending`);
- creates an access key and prints it.

The IAM user is named `phoenixkit-ses-<site host>-<connection name>`, one per
connection, so two connections of a site do not overwrite each other's policy.
The script takes the name the Connection Name field has when you leave it, so
name the connection before you copy the script.
The name can be edited above the script (letters, digits and `+ = , . @ _ -`,
up to 64 characters, starting with a letter or digit). The script holds no secret: the key is
created and printed in your own CloudShell, and the site never sees it until you
paste it into the form.

Running the script again is safe: it reuses the user and makes a new key. The
earlier key stays active until you delete it in the IAM console, and the setup
policy goes back over a running policy you narrowed to.

Once Setup Infrastructure has succeeded (step 6), the form also gives the
one-line command that replaces the setup policy with the running policy in
CloudShell. The queue names in that policy come from the project title as it is
now, so run the command only if the title has not changed since Setup
Infrastructure.

#### A temporary admin key

The same user, policy and key, made by the site instead of by you in CloudShell.
You give the site an admin key for the few seconds it needs, and it deletes that
key afterwards. This way is on the website-wide connection form only: a
connection of a user's own page never takes an admin key.

1. In the [IAM console](https://console.aws.amazon.com/iam/home#/users/create)
   create a user named `phoenixkit-setup-temp` without console access and attach
   the AWS managed policy **IAMFullAccess** to it (Set permissions → Attach
   policies directly).
2. Open that user, then
   [Security credentials](https://console.aws.amazon.com/iam/home#/users/details/phoenixkit-setup-temp?section=security_credentials)
   → Create access key → **Application running outside AWS**.
3. In the form, under Setup Instructions → Temporary admin key, paste the access
   key ID and the secret (and the session token, only for a temporary `ASIA…` key
   from IAM Identity Center), check the IAM user name and press **Set up with
   this key**. The region is the one chosen above.

A key that can create users with any rights is as strong as an admin key,
whatever it is called, so it must not outlive the setup. **Never use the root
user's key**: the site refuses it, and the page then tells you to delete that root
key. The box *Delete this admin key when the setup is done* is on by default. A
temporary key (its ID starts with `ASIA`, from IAM Identity Center) is never
deleted by the site, because AWS does not allow it; it expires on its own. The
temporary admin key sets up only the regions of the SES region list, and only
regions of the commercial AWS partition (not GovCloud or China, even when the
host added one to the list); for any other region use the CloudShell script or
the console.

**Keep the page open until the result shows**: the new key is made first and the
connection is saved the moment AWS answers. If the page closes before that (a
closed tab, a reconnect), nothing is saved: the site finishes its calls, then
deletes the key it made, if it made one (AWS shows the secret once, so nobody
could use it), and, if the box is on, the admin key. The admin key is also deleted
when the run stops with an error after AWS accepted it (a user that is not
PhoenixKit's, a user with two keys, a missing permission, an error from AWS, no
answer); a key AWS refuses, and a root key, are not touched. The site cannot do
this when the page closes in the very instant AWS answers, or when the server
restarts: the new key and the admin key then stay active, so delete both on the
user's pages (the user's *Security credentials*). Once the connection is saved, the site deletes the admin key even
if the page is closed.

What the site does, in order:

1. Asks AWS who the key belongs to; stops if AWS does not accept it or if it is the
   root user's.
2. Creates the IAM user (tagged `created-by=phoenix_kit`) or reuses one it made
   earlier; stops if a user of that name exists and was not made by PhoenixKit.
3. Sets the **setup policy** of the region on it, as the inline policy
   `phoenixkit-ses-setup` (on a user it just made, IAM may need a moment to know
   it: the site asks again, twice at most).
4. Stops if the user already has two access keys, with a link to delete one.
5. Makes **one** access key (it is never retried: a second attempt could make a
   second key) and saves it in the connection straight away. A new connection is
   created; on a saved one only the access key, the secret and the region are
   replaced, and the old key stays active in AWS until you delete it. The user is
   named after the connection (leave *IAM user name* empty), so two connections
   get two users and neither overwrites the other's policy. When you
   edit a connection, the proposed user is usually the one it already uses: the
   run puts the setup policy back over a running policy you narrowed to, as the
   script does, so narrow it again afterwards (step 7).
6. Deletes the admin key, signed by the admin key itself, as soon as the
   connection is saved. Then waits up to 15 seconds for AWS to accept the new key
   (a new key takes seconds to spread) and tests the connection.
7. The saved key holds the setup policy. After Setup Infrastructure has
   succeeded, narrow it: the tab then shows the same command the CloudShell tab
   does.

Afterwards delete the user `phoenixkit-setup-temp`: a user cannot delete itself
with a key that is already gone, so that last step is yours (the page links to
it). If you cleared the box, or the site could not delete the key, the page says
*Delete the temporary admin key now* and links to the user's keys. The same
message shows when the run stopped after AWS took the admin key but before the
connection was saved (a user that was not made by PhoenixKit, a user with two
keys, a missing permission, an error from AWS): the admin key is then still active.
If the connection could not be saved, the page shows the new key once so you can
copy it: AWS does not show the secret again, and the admin key is kept so you can
try again.

If you make a narrower key than IAMFullAccess yourself, it needs these
permissions (the form lists them with a Copy button): `iam:GetUser`,
`iam:ListUserTags`, `iam:CreateUser`, `iam:TagUser`, `iam:PutUserPolicy`,
`iam:ListAccessKeys`, `iam:CreateAccessKey` and `iam:DeleteAccessKey` (on the admin
key itself and on the key a run made, which the site deletes when the page closed
before it could be saved).

The admin secret reaches the server once, in the form's submit, under a field
name that contains `password` (Phoenix's default parameter filter hides it), and
is kept in the struct `PhoenixKit.AWS.AdminCredentials` (the new key in
`PhoenixKit.AWS.IssuedKey`), both of which print the key ID only. It is not
stored, not logged and not put in the activity log (that records the user name and
the new key's ID). One thing no code can cover: if the LiveView process itself crashed
while handling the submit, Phoenix's crash report would print that event's
parameters.

#### By hand in the console

1. Open the [IAM console](https://console.aws.amazon.com/iam/home#/users/create)
   and create a user. It needs no console access.
2. On the user, choose Permissions → Add permissions → Create inline policy →
   JSON, paste the **setup policy** and name it `phoenixkit-ses-setup` (the
   running-policy command above replaces the policy of that name; a policy
   under another name would stay next to it).
3. Under Security credentials, create an access key and, when asked for the use
   case, choose **Application running outside AWS**. Copy the access key ID and
   the secret access key: the secret is shown once.

### 3. Save the connection

1. Enter the access key ID and the secret access key in the form, below the
   region. If you do not know where the account can send, press **Check
   regions** (see below) and change the region.
2. Press **Test Connection**. It checks the key against SES and shows the AWS
   account it belongs to.
3. Save.

**The region list and Check regions.** The region is a list of the regions
that have the SES API, with nothing chosen at first. **Check regions** tries
the typed key in every one of them, without saving anything, and shows for each
region whether the account is in production or in the sandbox, its sending
quota and its verified domains. If exactly one region is in production and has
a verified domain, it is chosen for you. A status can be:

- **Production**, **Sandbox** or **Paused**: what SES says about the account
  there. Paused means sending is switched off or AWS has shut the account down.
  An account AWS has put under review still sends: it is shown as Production
  with a link to the account dashboard, where AWS says why.
- **Not enabled**: the region is an opt-in region that is switched off for the
  account, or the key is only seconds old.
- **Access denied**: the key may not read the SES account in that region (its
  policy, or an organization policy). Sending may still work: the sending
  policy alone does not allow these reads.
- **No answer**: a timeout or a busy AWS; press the button again after a
  moment.

A status marked **(probably)** was read from the send quota alone, because the
key's policy has no `ses:GetAccount` yet. Copy the policy above again to see the
exact status and the verified domains. *Not readable with this key* in the
domains column means the key may read the account but not list its identities.

The check makes 65 requests to AWS, so a person may run it ten times in ten
minutes (`config :phoenix_kit, PhoenixKit.Users.RateLimiter,
aws_region_check_limit:` and `aws_region_check_window_ms:`).

**A region the list lacks.** The list is the one AWS published when this release
was made. If you send from a region AWS opened later, name it in the host's
config and it is offered, checked and accepted like the others:

```elixir
config :phoenix_kit, :ses_extra_regions, [
  {"eu-north-2", "Europe (Example)"},
  "us-gov-west-1"
]
```

An entry is `{code, name}` or a bare code; it is read at runtime. A region of
another partition (GovCloud, China) can be added this way too: the connection
sends, the policies and the CloudShell script are written with that partition's
ARNs, and Setup Infrastructure builds them the same way. The console links of the
form and the temporary admin key are for the commercial partition only.

### 4. Verify your sender

1. In the [SES console](https://console.aws.amazon.com/ses/home#/identities)
   (the form's link opens the region you chose) verify your domain or your
   sender address; see
   [how to verify a domain](https://docs.aws.amazon.com/ses/latest/dg/creating-identities.html#verify-domain-procedure).
   SES refuses mail from an identity that is not verified.
2. A new account starts in the SES sandbox and can send to verified
   recipients only. The account dashboard (`…/ses/home#/account`) shows which
   one you are in.
   [Request production access](https://docs.aws.amazon.com/ses/latest/dg/request-production-access.html)
   before real sending. Identities and the sandbox are kept per region:
   [SES regions](https://docs.aws.amazon.com/ses/latest/dg/regions.html).

### 5. Choose the connection for sending

In Settings → Emails Transactional:

1. On the **Sender Identity** tab, enter the From name and address. The
   address must be on the identity you verified in step 4: without one the
   site sends as `PhoenixKit <noreply@localhost>`, which SES refuses.
2. On the **Default Integration** tab, choose the Amazon SES connection. All
   of the site's mail (sign-up, password reset, notifications) then goes
   through it.
3. On the **Test Send** tab, send yourself a message.

**In development**, a `mix phx.new` app has this line in `config/dev.exs`:

```elixir
config :swoosh, :api_client, false
```

It switches off the HTTP client every API-based Swoosh adapter (SES, Brevo)
sends through, so a send fails with "Swoosh has no HTTP client". Change it to
`config :swoosh, :api_client, Swoosh.ApiClient.Finch` (PhoenixKit's installer
starts the `Swoosh.Finch` pool) and restart the server. `mix phoenix_kit.doctor`
reports the line. Leave `config/test.exs` as it is.

### 6. Set up delivery events

This step needs the `phoenix_kit_emails` module.

1. In Settings → Emails Transactional, open the **Delivery Event Tracking**
   tab and its **Amazon SES** row.
2. Press **Add account** and choose the connection.
3. Press **Setup Infrastructure**. It creates the two queues, the topic, the
   subscription, the configuration set and its event destination in the
   connection's region, and saves their names.
4. Turn polling on.

### 7. Narrow the key

Replace the setup policy on the user with the **running policy**: with the
one-line command the form gives under the CloudShell script, or by hand in the
IAM console. Polling and sending go on working.

## Open and click tracking

The setup publishes eight delivery events: `SEND`, `REJECT`, `BOUNCE`,
`COMPLAINT`, `DELIVERY`, `RENDERING_FAILURE`, `DELIVERY_DELAY` and
`SUBSCRIPTION`.

It does not publish `OPEN` and `CLICK` unless asked to. With those two on, SES
adds a tracking pixel to every message and rewrites every link in it to pass
through its own redirect host. That includes the links of sign-in,
confirmation and password-reset mail, with their tokens.

Each account under Delivery Event Tracking has a **Track opens and clicks**
box. **Setup Infrastructure** applies it: tick or untick it, save, attach the
setup policy and run the setup. It changes the event destination to match,
whether it is new or already there.

**A site set up before this changed** has both on, and its box shows unticked
until someone saves it. Run the setup once with the box as you want it. You
can also do it by hand: in the
[SES console](https://console.aws.amazon.com/ses/home#/configuration-sets)
choose the configuration set `<project>-emailing`, open Event destinations,
edit `email-events-to-sns` and untick **Opens** and **Clicks**.

A setup run by code that does not say what it wants (an older
`phoenix_kit_emails`) leaves an existing event destination as it is.

## Queue settings

The setup creates the queues with these values:

| | Queue | Dead-letter queue |
|---|---|---|
| Visibility timeout | 10 minutes | 1 minute |
| Message retention | 14 days | 14 days |
| Moves to the dead-letter queue after | 3 failed reads | |

Polling interval, messages per poll and the visibility timeout used while
reading are set under SQS Worker Tuning in the same settings section.

## Troubleshooting

**"Swoosh has no HTTP client" / `function false.post/4 is undefined`.**
`config :swoosh, :api_client, false` is in effect, usually from
`config/dev.exs`: see "In development" under step 5.

**The first mail arrives from "PhoenixKit", or SES answers "Email address is
not verified".** The sender is not set: Settings → Emails Transactional →
Sender Identity. A blank field there falls back to `config :phoenix_kit,
from_email:` / `from_name:`, then to the built-in placeholder.

**"Invalid credentials" on Test Connection.** The access key ID or the secret
is wrong, or the key was deleted or deactivated in IAM.

**"Credentials are valid, but not authorised for GetSendQuota".** The key
works but has no `ses:GetSendQuota`. Sending is unaffected; add the action if
you want the quota shown.

**Check regions shows "(probably)" or "Access denied".** "(probably)" means the
key's policy has no `ses:GetAccount` or `ses:ListEmailIdentities`; attach the
current policy from this guide and press the button again. "Access denied" in
a region means the key may not read SES there at all (not even
`ses:GetSendQuota`) or an organization policy blocks the region. Sending is
unaffected either way.

**The setup fails with AccessDenied or "not authorized to perform".** The key
lacks an action of the setup policy; AWS names it in the message. Attach the
setup policy and run the setup again.

**The setup fails although the policy is attached.** Check that `<region>` and
`<project>` in your policy match the connection's region and your project
name. A policy written for another region or another name matches none of the
resources.

**Events stop arriving after the key was narrowed.** The running policy names
the two queues. If they were created under an earlier project title, the
policy must carry the names they have: each account under Delivery Event
Tracking shows them.

**Mail is sent but no event arrives.** Check that polling is on, that the
message was sent with the configuration set (the account must be the one that
sends), and in the SNS console that the topic has a confirmed subscription to
the queue.

## AWS documentation

- [SES Developer Guide](https://docs.aws.amazon.com/ses/latest/dg/Welcome.html)
- [SQS Developer Guide](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/welcome.html)
- [SNS Developer Guide](https://docs.aws.amazon.com/sns/latest/dg/welcome.html)
- [Actions, resources and condition keys for Amazon SES](https://docs.aws.amazon.com/service-authorization/latest/reference/list_amazonses.html)
