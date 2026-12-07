# terraform-aws-github-ops-app

Terraform module that deploys
[github-ops-app](https://github.com/cruxstack/github-ops-app) to AWS Lambda,
with an API Gateway REST API for GitHub webhooks and Slack commands, and
EventBridge schedules for its periodic jobs.

## Features

- **Okta group sync** - Sync Okta group members to GitHub teams on a schedule
  and after someone changes a team outside Okta
- **Member policy** - Keep members out of synced teams while their SSH keys
  are of a prohibited type or their GitHub profile lacks their name, and tell
  each one in Slack how to fix it
- **PR compliance monitoring** - Report PRs merged without the reviews and
  status checks their branch requires
- **Security alerts monitoring** - Report stale Dependabot, code scanning, and
  secret scanning alerts, leaving out archived repositories
- **GitHub App installer** - Optionally create the GitHub App from the
  function, with its credentials saved to SSM
- **Secrets in SSM** - Secrets are SecureString parameters the function reads
  at startup, not values in its configuration
- **Slack notifications** - Reports for each feature, in per-feature channels
- **Slack setup page** - Optionally create and install the Slack app from the
  function, with its credentials saved to SSM
- **Slack slash command** - Let allowed users resync Okta groups or post the
  security alerts report on demand
- **Daily reports** - Run the checks hourly, and post a report when it changes
  and otherwise once a day
- **Post-quantum TLS** - The API negotiates hybrid post-quantum key exchange
  (X25519MLKEM768), optionally on a custom domain

## Requirements

| Name      | Version     |
| --------- | ----------- |
| terraform | `>= 1.7`    |
| aws       | `>= 6.72.0` |
| buildkit  | `>= 0.0.2`  |
| random    | `>= 3.9.1`  |

The module builds the function from source with the
[cruxstack/buildkit](https://registry.terraform.io/providers/cruxstack/buildkit)
provider, which needs a BuildKit endpoint where Terraform runs: Docker Desktop,
OrbStack, or Colima, `BUILDKIT_HOST`, or an embedded rootless `buildkitd` on
Linux.

## Usage

```hcl
module "github_ops_app" {
  source = "github.com/cruxstack/terraform-aws-github-ops-app?ref=v1.0.0"

  name = "github-ops"

  github_app_config = {
    org         = "acme"
    app_id      = "123456"
    private_key = var.github_app_private_key
  }

  okta_config = {
    enabled     = true
    domain      = "acme.okta.com"
    client_id   = var.okta_client_id
    private_key = var.okta_private_key
    sync_rules = [
      {
        okta_group_pattern     = "^github-eng-"
        strip_prefix           = "github-eng-"
        github_team_prefix     = "eng-"
        create_team_if_missing = true
      },
    ]
  }

  okta_sync_schedule = {
    enabled = true
  }

  pr_compliance_config = {
    enabled            = true
    monitored_branches = ["main", "release/*"]
  }

  slack_config = {
    enabled = true
    token   = var.slack_token
    channel = "C01234ABCDE"
  }
}
```

Then set the GitHub App's webhook URL and secret to the `webhook_url` and
`webhook_secret` outputs. The app needs the permissions listed in
[github-ops-app's setup guide](https://github.com/cruxstack/github-ops-app/blob/main/docs/github-app-setup.md#permissions).

See [examples/complete](examples/complete) for every feature.

### GitHub App Installer

Leave out the GitHub App's credentials and enable the installer to create the
app from the function:

```hcl
module "github_ops_app" {
  source = "github.com/cruxstack/terraform-aws-github-ops-app?ref=v1.0.0"

  name = "github-ops"

  github_app_config = { org = "acme" }
  installer_config  = { enabled = true }
}
```

1. Apply, and open the `setup_url` output.
2. Create the app; the installer fills in the webhook URL, and GitHub asks you
   to confirm.
3. Install the app on the organization from the success page.
4. Add the app's icon: GitHub can't set it from the manifest, so the success
   page offers it to download and links to the app's settings to upload it.

The installer saves the app's credentials as SSM parameters under the
`ssm_parameter_prefix` output, and the next invocation reads them. Once an app
is registered, the function refuses new installer codes. Afterwards, set
`installer_config.enabled = false`; the function keeps reading the saved
credentials. Terraform doesn't manage the parameters the installer creates, so
`terraform destroy` leaves them.

### Slack Setup Page

Leave out the Slack token and enable the setup page to create the Slack app
from the function:

```hcl
  slack_config = {
    enabled = true
    channel = "C01234ABCDE"
  }

  slack_setup_config = { enabled = true }
```

1. Apply, and open the `slack_setup_url` output.
2. Create the app, with an app configuration token or by hand, and install it
   in the workspace. The page shows your Slack user ID.
3. Add the user IDs that may run the slash command to
   `slack_config.command_allowed_users`, turn the page off with
   `slack_setup_config = { enabled = false }`, and apply.

The page saves the token and signing secret as SSM parameters under the
`ssm_parameter_prefix` output. While `slack_config.token` is empty, the
function reads them from there, before and after the setup is turned off.
Terraform doesn't manage these parameters either.

### Slash Command

`/github-ops sync` runs the Okta sync and `/github-ops security-alerts` posts
the security alerts report, for the Slack user IDs in
`slack_config.command_allowed_users`. An app from the setup page has the
command already. For an app you made yourself, add the command with the
`slack_command_url` output as its request URL, and set the signing secret:

```hcl
  slack_config = {
    enabled               = true
    token                 = var.slack_token
    signing_secret        = var.slack_signing_secret
    channel               = "C01234ABCDE"
    command_allowed_users = ["U01ABC2DEFG"]
  }
```

The command answers Slack at once and runs its job in an asynchronous
invocation of the function, so the function's role may invoke itself.

### Daily Reports

By default, the Okta sync, orphaned users, and security alerts reports post
after every run. To check hourly without hourly messages:

```hcl
  report_config = {
    repeat     = "daily"
    daily_time = "09:00"
    timezone   = "America/New_York"
  }

  okta_sync_schedule       = { enabled = true }
  security_alerts_schedule = { enabled = true }
```

A report then posts when the run changed team members or the report differs
from the last one posted, and otherwise once a day, at the first run after
`daily_time`. Both schedules default to `rate(1 hour)`. The function keeps
what each report last posted as String parameters under the
`report_state_parameter_prefix` output, and may read and write only those.

### Member Policy

A member policy, which needs `okta_config` and github-ops-app v1.5.0 or later,
sets what group members' GitHub accounts must meet to be synced to teams:

```hcl
  member_policy_config = {
    prohibited_key_types = ["ed25519", "rsa-2048"]
    name                 = "present"
  }
```

`prohibited_key_types` takes the types of `ssh-keygen -t`: `dsa`, `rsa`,
`ecdsa`, `ecdsa-sk`, `ed25519`, and `ed25519-sk`. A size limits a type to keys
of that size or smaller, so `rsa-2048` prohibits RSA keys of 2048 bits or
fewer. Both the keys members push with and the keys they sign commits with
are checked; GPG keys aren't. `name` sets what the GitHub profile name must
have: `present`, a first and a last name; `last-name`, the Okta last name; or
`full-name`, the Okta first name or nickname, and last name.

Members who fail the policy are kept out of every synced team, and added back
at the first sync after they fix their account; with `enforce = false` they
are only reported. `name_grace_days` gives members whose only problem is their
name that many days to fix it. With Slack, each member who fails it gets a
direct message, unless `notify_members` is false, with `slack_footer_note`
added; the Slack app needs the `users:read` and `users:read.email` scopes to
find them, so an app installed before v1.5.0 must be reinstalled. See
[github-ops-app's member policy](https://github.com/cruxstack/github-ops-app#member-policy)
for the details.

Messages and grace periods keep state under the
`report_state_parameter_prefix` output, as daily reports do.

### Custom Domain and TLS

The API is a regional REST API whose TLS security policy defaults to
`SecurityPolicy_TLS13_1_2_PFS_PQ_2025_09`: TLS 1.3 and 1.2 with forward
secrecy, and hybrid post-quantum key exchange (X25519MLKEM768) for clients
that offer it. An API Gateway HTTP API can't use it. To serve the API on your
own host name:

```hcl
  api_gateway_config = {
    domain_name     = "github-ops.example.com"
    certificate_arn = "arn:aws:acm:us-east-1:111122223333:certificate/..."
    route53_zone_id = "Z0123456789ABC"
  }
```

The certificate must be an ACM certificate in the API's region. The domain
uses the same security policy, is mapped to the API without a base path, and
the `execute-api` endpoint is turned off, so every client goes through the
domain. With `route53_zone_id`, the module adds an alias record; without it,
point the domain at the `api_gateway_domain_regional_domain_name` and
`api_gateway_domain_regional_zone_id` outputs yourself.

`security_policy` and `endpoint_access_mode` (`BASIC` by default, or `STRICT`)
apply to the API and the domain. See
[API Gateway security policies](https://docs.aws.amazon.com/apigateway/latest/developerguide/apigateway-security-policies.html).

REST API access logs need the region's API Gateway account settings to name a
CloudWatch Logs role (the `aws_api_gateway_account` resource). It is set once
per account and region; without it, creating the stage fails.

### Secrets

Each secret the module passes to the function (the GitHub App private key,
webhook secret, Okta private key, Slack token and signing secret, and admin
token) is a
SecureString parameter under `ssm_config.parameter_prefix`, and the function
gets the parameter's ARN, so the value doesn't appear in the function's
configuration. The function's role can read only those parameters. Set
`ssm_config.store_secrets = false` to pass them as plain environment variables
instead.

To keep a secret out of Terraform, set it to the ARN of a parameter you
manage. The module passes the ARN as is and lets the function read that
parameter:

```hcl
  slack_config = {
    enabled = true
    token   = "arn:aws:ssm:us-east-1:111122223333:parameter/slack/token"
    channel = "C01234ABCDE"
  }
```

## Inputs

In addition to the variables documented below, this module includes several
other optional variables (e.g., `name`, `tags`, etc.) provided by the
`cloudposse/label/null` module. Please refer to its [documentation](https://registry.terraform.io/modules/cloudposse/label/null/latest)
for more details on these variables.

| Name                           | Description                                                                                                  | Type           | Default                                             | Required |
| ------------------------------ | ------------------------------------------------------------------------------------------------------------ | -------------- | --------------------------------------------------- | -------- |
| `github_app_config`            | GitHub App: `org`, `app_id`, `private_key`, `installation_id`, `webhook_secret`, `base_url` (sensitive)      | `object`       | n/a                                                 | yes      |
| `app_version`                  | git tag, branch, or commit of github-ops-app to build, v1.4.0 or later; `latest` builds its default branch   | `string`       | `"v1.5.0"`                                          | no       |
| `app_repo`                     | git URL of the github-ops-app source                                                                         | `string`       | `"https://github.com/cruxstack/github-ops-app.git"` | no       |
| `app_force_rebuild_id`         | change to force a rebuild of the function's code                                                             | `string`       | `""`                                                | no       |
| `log_level`                    | `debug`, `info`, `warn`, or `error`                                                                          | `string`       | `"info"`                                            | no       |
| `installer_config`             | `enabled`: serve the GitHub App installer at `/setup`                                                        | `object`       | `{}`                                                | no       |
| `ssm_config`                   | `store_secrets`, `parameter_prefix` (default `/<id>/`), `kms_key_arn`                                        | `object`       | `{}`                                                | no       |
| `ssm_parameter_arns`           | other parameter ARNs the function may read                                                                   | `list(string)` | `[]`                                                | no       |
| `admin_token_config`           | `enabled`, `token` (generated if empty, at least 16 characters) (sensitive)                                  | `object`       | `{}`                                                | no       |
| `okta_config`                  | Okta group sync; see [below](#okta-sync-rules) (sensitive)                                                   | `object`       | `{}`                                                | no       |
| `okta_sync_schedule`           | `enabled`, `schedule_expression` (default `rate(1 hour)`)                                                    | `object`       | `{}`                                                | no       |
| `member_policy_config`         | `prohibited_key_types`, `name`, `enforce`, `name_grace_days`; see [above](#member-policy)                    | `object`       | `{}`                                                | no       |
| `pr_compliance_config`         | `enabled`, `monitored_branches` (names or globs), `slack_footer_note`                                        | `object`       | `{}`                                                | no       |
| `security_alerts_config`       | `enabled`, `min_age_days` (`30`), `min_severity` (`high`), `include_archived_repos` (`false`)                | `object`       | `{}`                                                | no       |
| `security_alerts_schedule`     | `enabled`, `schedule_expression` (default `rate(1 hour)` with daily reports, else `rate(24 hours)`)          | `object`       | `{}`                                                | no       |
| `report_config`                | `repeat` (`every-run` or `daily`), `daily_time` (`09:00`), `timezone` (`UTC`), `state_parameter_prefix`      | `object`       | `{}`                                                | no       |
| `slack_config`                 | `enabled`, `token`, `signing_secret`, `channel`, `channel_*`, `command`, `command_allowed_users` (sensitive) | `object`       | `{}`                                                | no       |
| `slack_setup_config`           | `enabled`: serve the Slack setup page at `/slack/setup`; `app_name`                                          | `object`       | `{}`                                                | no       |
| `api_gateway_config`           | `enabled`, `stage_name` (path prefix, `v1`), throttling, domain, TLS; see [above](#custom-domain-and-tls)    | `object`       | `{}`                                                | no       |
| `http_api_enabled`             | keep the HTTP API of v1 at its old URL while callers move; see [Upgrading to v2](#upgrading-to-v2)           | `bool`         | `false`                                             | no       |
| `lambda_config`                | `memory_size` (256), `timeout` (600), `architecture` (`arm64`), `reserved_concurrent_executions`             | `object`       | `{}`                                                | no       |
| `lambda_log_retention_days`    | days to keep the function's and API's logs                                                                   | `number`       | `30`                                                | no       |
| `lambda_environment_variables` | more environment variables for the function; they override the module's                                      | `map(string)`  | `{}`                                                | no       |

### Okta Sync Rules

`okta_config` takes the domain, `client_id`, `private_key`, optional
`private_key_id` and `scopes`, `github_user_field` (default `githubUsername`),
`sync_safety_threshold` (default `0.5`), `orphaned_user_notifications`
(default `true`), and `sync_rules`. Each rule sets exactly one of
`okta_group_name` and `okta_group_pattern`:

```hcl
sync_rules = [
  {
    name                   = "platform"
    okta_group_name        = "Platform Engineers"
    github_team_name       = "platform"
    create_team_if_missing = true
  },
  {
    name               = "engineering-teams"
    okta_group_pattern = "^github-eng-"
    strip_prefix       = "github-eng-"
    github_team_prefix = "eng-"
    team_privacy       = "secret"
  },
]
```

The other fields are `enabled`, `sync_members`, and `create_team_if_missing`,
which defaults to `false`: a missing team is reported instead of created. See
[github-ops-app's sync rules](https://github.com/cruxstack/github-ops-app#okta-sync-rules)
for what each does.

## Outputs

| Name                                      | Description                                                                  |
| ----------------------------------------- | ---------------------------------------------------------------------------- |
| `webhook_url`                             | webhook URL to set in the GitHub App's settings                              |
| `webhook_secret`                          | webhook secret to set in the GitHub App (sensitive); null with the installer |
| `setup_url`                               | URL of the GitHub App installer, when enabled                                |
| `slack_setup_url`                         | URL of the Slack setup page, when enabled                                    |
| `slack_command_url`                       | request URL of the slash command, for a Slack app's manifest                 |
| `report_state_parameter_prefix`           | SSM path of the state of daily reports and the member policy, if any         |
| `public_url`                              | base URL of the app's routes, including the `stage_name` path                |
| `admin_token`                             | token for the `/server/*` and `/scheduled/*` endpoints (sensitive)           |
| `ssm_parameter_prefix`                    | SSM path of the secrets and the installer's credentials                      |
| `ssm_parameter_arns`                      | ARNs of the secret parameters the module manages, by name                    |
| `lambda_function_arn`                     | ARN of the Lambda function                                                   |
| `lambda_function_name`                    | name of the Lambda function                                                  |
| `lambda_function_qualified_arn`           | qualified ARN of the Lambda function                                         |
| `lambda_function_invoke_arn`              | invoke ARN of the Lambda function                                            |
| `lambda_role_arn`                         | ARN of the function's IAM role                                               |
| `lambda_role_name`                        | name of the function's IAM role                                              |
| `cloudwatch_log_group_name`               | name of the function's log group                                             |
| `cloudwatch_log_group_arn`                | ARN of the function's log group                                              |
| `api_gateway_id`                          | ID of the REST API                                                           |
| `api_gateway_arn`                         | ARN of the REST API                                                          |
| `api_gateway_endpoint`                    | the custom domain's URL, or the stage's invoke URL; without `stage_name`     |
| `api_gateway_execution_arn`               | execution ARN of the REST API                                                |
| `api_gateway_domain_regional_domain_name` | target of a DNS record for the custom domain, when set                       |
| `api_gateway_domain_regional_zone_id`     | hosted zone ID of a DNS alias record for the custom domain, when set         |
| `http_api_endpoint`                       | base URL of v1's HTTP API, without its stage, while `http_api_enabled`       |
| `eventbridge_rule_arn`                    | ARN of the Okta sync schedule, if enabled                                    |
| `eventbridge_rule_name`                   | name of the Okta sync schedule, if enabled                                   |
| `eventbridge_security_alerts_rule_arn`    | ARN of the security alerts schedule, if enabled                              |
| `eventbridge_security_alerts_rule_name`   | name of the security alerts schedule, if enabled                             |

## Architecture

```
                                    +------------------+
                                    |   GitHub App     |
                                    +--------+---------+
                                             |
                                             | webhooks
                                             v
+------------------+              +----------+---------+     +-------------+
|   EventBridge    |              |    API Gateway     |     |     SSM     |
|   schedules      |              |    REST API        |     |   secrets   |
+--------+---------+              +----------+---------+     +------+------+
         |                                   |                      |
         |  {"action": "okta-sync"}          |  /webhooks           |
         |                                   |                      |
         +----------------+------------------+                      |
                          |                                         |
                          v                                         |
               +----------+---------+                               |
               |       Lambda       | <-----------------------------+
               |   github-ops-app   |
               +----------+---------+
                          |
          +---------------+---------------+
          |               |               |
          v               v               v
   +------+------+ +------+------+ +------+------+
   |   GitHub    | |    Okta     | |    Slack    |
   |     API     | |     API     | |     API     |
   +-------------+ +-------------+ +-------------+
```

## Upgrading to v2

v2 replaces the API Gateway HTTP API with a REST API, which can use a TLS
policy with post-quantum key exchange. The REST API has a new URL, and it
needs github-ops-app v1.4.0 or later, which accepts its events; a pinned
`app_version` before v1.4.0 fails the plan. Its access logs also need the
region's API Gateway CloudWatch Logs role; see
[Custom Domain and TLS](#custom-domain-and-tls).

Applying v2 as is removes the HTTP API, and GitHub and Slack keep calling its
URL until you change them. To move without a gap:

1. Upgrade with `http_api_enabled = true`, and a custom domain if you want
   one, and apply. The REST API is added next to the HTTP API, which keeps its
   URL; both reach the same function. The URL outputs (`webhook_url`,
   `slack_command_url`, `setup_url`, `slack_setup_url`, `public_url`) now
   point to the REST API, and `http_api_endpoint` is the old base URL.
2. Move every caller to the new URLs:
   - the GitHub App's webhook URL, in its settings, to `webhook_url`
   - the Slack app's slash command request URL to `slack_command_url`, and
     for an app from the setup page, its OAuth redirect URL to
     `<public_url>/slack/oauth/callback`
   - anything that calls `/server/*` or `/scheduled/*` with the admin token
3. Check that GitHub's recent deliveries and the slash command reach the new
   URL; the REST API's requests are in the `/aws/apigateway/<id>` log group.
4. Set `http_api_enabled = false`, or remove it, and apply. The HTTP API is
   removed.

Other changes:

- `stage_name` is now a path prefix: the REST API's resources are under
  `/<stage_name>`, as the HTTP API's stage put them, so paths stay the same.
  The REST API's own stage is `default`, which is in the `execute-api` URL
  but not in a custom domain's.
- The `api_gateway_*` outputs describe the REST API. `api_gateway_endpoint`
  is the custom domain's URL, or else the stage's invoke URL, which ends in
  `/default`.
- Request bodies reach the function base64-encoded (binary media type `*/*`);
  the app decodes them.
- Access logs keep their keys; `routeKey` holds the REST API's resource path.

## Upgrading to v1

v1 runs [github-ops-app v1](https://github.com/cruxstack/github-ops-app/blob/main/docs/upgrading-to-v1.md),
which validates its configuration at startup, requires signed webhooks, and
needs two more GitHub App permissions; read its upgrade guide too.

| v0                                                | v1                                                              |
| ------------------------------------------------- | --------------------------------------------------------------- |
| `bot_version` (default `latest`)                  | `app_version` (pinned to `v1.0.0`)                              |
| `bot_repo`                                        | `app_repo`                                                      |
| `bot_force_rebuild_id`                            | `app_force_rebuild_id`                                          |
| `okta_config.key_id`                              | `okta_config.private_key_id`; the old one never reached the app |
| `okta_config.github_user_field` (default `login`) | default `githubUsername`, as in the app                         |
| `okta_config.sync_rules` (`list(any)`)            | typed rules; unknown fields are an error                        |
| `api_gateway_config.cors_allow_origins`           | removed; webhooks don't need CORS                               |
| `lambda_config.runtime`                           | removed; always `provided.al2023`                               |

Other changes:

- **The function is built with the buildkit provider** instead of the
  docker-based artifact packager, and redeploys when its code changes. The
  packager's resources are forgotten from the state, not destroyed.
- **Secrets move to SSM** SecureString parameters. Set
  `ssm_config.store_secrets = false` to keep plain environment variables.
- **The function runs on `arm64`** by default, built for the architecture you
  choose; v0 always built an amd64 binary. Set
  `lambda_config.architecture = "x86_64"` to keep the v0 architecture.
- **The timeout is 600 seconds** by default, so a full Okta sync can finish.
- `github_app_config.installation_id` is optional; the app looks it up.
- `github_app_config.base_url` supports GitHub Enterprise Server.
- `create_team_if_missing` defaults to `false` in the app; set it on rules that
  should create teams.
- With `stage_name = "$default"`, routes have no base path; v0 set a base path
  of `/$default`, which broke every route.
- The PR bypass footer note is sent without a PR bypass channel.
- A schedule without its feature enabled is an error.
- API Gateway routes are throttled (burst 100, 50 requests per second).
- The module is checked with `terraform test` and tflint in CI.

## License

MIT Licensed. See [LICENSE](LICENSE) for full details.
