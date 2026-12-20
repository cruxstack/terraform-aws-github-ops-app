# terraform-aws-github-ops-app

Terraform module to deploy
[github-ops-app](https://github.com/cruxstack/github-ops-app), which syncs Okta
groups to GitHub teams and reports on pull requests and security alerts, to AWS
Lambda behind an API Gateway REST API, with EventBridge schedules for its jobs.

## Features

- Sync Okta group members to GitHub teams on a schedule
- Keep members out of synced teams until their SSH keys and name meet a policy
- Report PRs merged without the reviews and checks their branch requires
- Report stale Dependabot, code scanning and secret scanning alerts
- Slack reports after each run or once a day, and a slash command to run jobs
- Optional setup pages that create the GitHub App and the Slack app for you
- Secrets kept in SSM parameters, out of the function's configuration
- Post-quantum TLS on the API, optionally on your own domain

## Usage

```hcl
module "github_ops_app" {
  source = "github.com/cruxstack/terraform-aws-github-ops-app?ref=v2.x.x"

  name = "github-ops"

  github_app_config = {
    org         = "acme"
    app_id      = "123456"
    private_key = var.github_app_private_key
  }
}
```

Turn on features with `okta_config`, `pr_compliance_config`,
`security_alerts_config` and `slack_config`; see
[`examples/complete`](examples/complete) for all of them. Then set the GitHub
App's webhook URL and secret to the `webhook_url` and `webhook_secret` outputs.
The app needs the permissions in
[github-ops-app's setup guide](https://github.com/cruxstack/github-ops-app/blob/main/docs/github-app-setup.md#permissions).

The machine running Terraform needs a BuildKit endpoint, such as Docker
Desktop, OrbStack, Colima or `BUILDKIT_HOST`, to build the function. The
region's API Gateway account settings must name a CloudWatch Logs role, or
creating the API stage fails.

## Inputs

This module also accepts the [`cloudposse/label/null`](https://registry.terraform.io/modules/cloudposse/label/null/latest) context inputs, such as `name`, `tags` and `context`.

| Name | Description | Type | Default | Required |
| --- | --- | --- | --- | --- |
| `github_app_config` | GitHub App the function runs as. `app_id` and `private_key` are required unless the installer is enabled. `installation_id` is looked up from the org when empty, and a `webhook_secret` is generated when empty. `base_url` is the API URL of a GitHub Enterprise Server. | `object` | n/a | yes |
| `installer_config` | GitHub App installer. When enabled, the function serves `/setup`, which creates the GitHub App from a manifest and saves its credentials to SSM under `ssm_config.parameter_prefix`; `github_app_config` then needs only `org`. | `object` | `{}` | no |
| `app_version` | Git tag, branch, or commit of github-ops-app to build. `latest` builds its default branch, which can include breaking changes. | `string` | `"v1.5.0"` | no |
| `okta_config` | Okta group sync. `github_user_field` is the Okta profile attribute with each user's GitHub username. See the github-ops-app README for the sync rule fields. | `object` | `{}` | no |
| `okta_sync_schedule` | EventBridge schedule for the Okta sync. | `object` | `{}` | no |
| `member_policy_config` | What group members' GitHub accounts must meet to be synced to teams. It needs `okta_config`, whose sync enforces it, and github-ops-app v1.5.0 or later. `prohibited_key_types` lists the SSH key types, as `ssh-keygen -t` names them, that members may not push or sign commits with; a size limits a type to keys of that size or smaller, as `rsa-2048` does. `name` is what the GitHub profile name must have: `off`, `present` (a first and a last name), `last-name` (the Okta last name), or `full-name` (the Okta first name or nickname, and last name). Members who fail it are kept out of synced teams, or only reported when `enforce` is false; `name_grace_days` gives those whose only problem is their name that many days to fix it. With Slack, `notify_members` sends each one a direct message, which needs the Slack app's `users:read` and `users:read.email` scopes, and `slack_footer_note` is Slack mrkdwn added to it. Messages and grace periods keep state under `report_config.state_parameter_prefix`. | `object` | `{}` | no |
| `pr_compliance_config` | Reports of PRs merged into `monitored_branches` (names or globs, such as `release/*`) without meeting their branch's requirements. `slack_footer_note` is Slack mrkdwn added to each report. | `object` | `{}` | no |
| `security_alerts_config` | Reports of open Dependabot, code scanning, and secret scanning alerts older than `min_age_days` at or above `min_severity`. Alerts in archived repositories are left out unless `include_archived_repos` is true. | `object` | `{}` | no |
| `security_alerts_schedule` | EventBridge schedule for the security alerts report. The default is `rate(1 hour)` when `report_config.repeat` is `daily`, and `rate(24 hours)` otherwise. | `object` | `{}` | no |
| `report_config` | How often the scheduled reports post to Slack. `every-run` posts after every run. `daily` posts a report when it changes, and otherwise once a day at the first run after `daily_time` (24-hour) in `timezone`, so the schedules can run hourly; the function keeps what each report last posted in SSM String parameters under `state_parameter_prefix` (default `<ssm_config.parameter_prefix>state/`), where `member_policy_config` keeps its state too. | `object` | `{}` | no |
| `slack_config` | Slack notifications and the slash command. Each `channel_*` overrides `channel` for one report. Leave `token` empty to use the token and signing secret the Slack setup page saves under `ssm_config.parameter_prefix` (see `slack_setup_config`). `signing_secret` turns on the slash command, `command` (default `/github-ops`), whose actions only the Slack user IDs in `command_allowed_users` may run. | `object` | `{}` | no |
| `slack_setup_config` | Slack setup page. When enabled, the function serves `/slack/setup`, which creates and installs the Slack app and saves its token and signing secret to SSM under `ssm_config.parameter_prefix`, where the function reads them while `slack_config.token` is empty. `app_name` is the app's name in Slack (default `GitHub Ops`). Disable it once the app is installed. | `object` | `{}` | no |
| `api_gateway_config` | REST API that receives GitHub webhooks and Slack commands. With a `stage_name` other than `$default`, every route is under `/<stage_name>`; the REST API's own stage is `default`. Requests above the throttling limits get `429`. `domain_name` serves the API at `https://<domain_name>` with `certificate_arn`, an ACM certificate in the API's region, and turns off the `execute-api` endpoint; `route53_zone_id` adds an alias record for it. `security_policy` and `endpoint_access_mode` (`BASIC` or `STRICT`, only for `SecurityPolicy_*` policies) apply to the API and its domain; the default policy negotiates hybrid post-quantum key exchange. | `object` | `{}` | no |
| `ssm_config` | Where secrets are kept. With `store_secrets`, the module stores each secret it passes to the function as an SSM SecureString parameter under `parameter_prefix` (default `/<id>/`), and the function reads it at startup, so it doesn't appear in the function's configuration. The installer saves the GitHub App's credentials under the same prefix. `kms_key_arn` encrypts the parameters with a customer managed key instead of `aws/ssm`. | `object` | `{}` | no |
| `admin_token_config` | Admin token that protects the `/server/*` and `/scheduled/*` endpoints. A token is generated when none is given. When disabled, those endpoints are off; EventBridge schedules work either way. | `object` | `{}` | no |
| `lambda_config` | Configuration of the Lambda function. A full Okta sync can take minutes, so keep the timeout long. | `object` | `{}` | no |
| `lambda_log_retention_days` | Number of days to keep the function's and API Gateway's logs in CloudWatch Logs. | `number` | `30` | no |
| `log_level` | Log level of the function: `debug`, `info`, `warn`, or `error`. | `string` | `"info"` | no |

See the [registry](https://registry.terraform.io/modules/cruxstack/github-ops-app/aws/latest?tab=inputs)
for every input.

## Outputs

| Name | Description |
| --- | --- |
| `admin_token` | Admin token for the `/server/*` and `/scheduled/*` endpoints (generated if not provided) |
| `api_gateway_arn` | ARN of the API Gateway REST API |
| `api_gateway_domain_regional_domain_name` | Target of a DNS alias or CNAME record for the custom domain, when api_gateway_config.domain_name is set |
| `api_gateway_domain_regional_zone_id` | Hosted zone ID of a DNS alias record for the custom domain, when api_gateway_config.domain_name is set |
| `api_gateway_endpoint` | Base URL of the REST API: the custom domain's URL, or else the stage's invoke URL; without the stage_name path |
| `api_gateway_execution_arn` | Execution ARN of the API Gateway REST API |
| `api_gateway_id` | ID of the API Gateway REST API |
| `cloudwatch_log_group_arn` | ARN of the Lambda function's log group |
| `cloudwatch_log_group_name` | Name of the Lambda function's log group |
| `eventbridge_rule_arn` | ARN of the Okta sync schedule rule, if enabled |
| `eventbridge_rule_name` | Name of the Okta sync schedule rule, if enabled |
| `eventbridge_security_alerts_rule_arn` | ARN of the security alerts schedule rule, if enabled |
| `eventbridge_security_alerts_rule_name` | Name of the security alerts schedule rule, if enabled |
| `http_api_endpoint` | Base URL of the previous HTTP API, without its stage, while http_api_enabled is true |
| `lambda_function_arn` | ARN of the Lambda function |
| `lambda_function_invoke_arn` | Invoke ARN of the Lambda function |
| `lambda_function_name` | Name of the Lambda function |
| `lambda_function_qualified_arn` | Qualified ARN of the Lambda function |
| `lambda_role_arn` | ARN of the Lambda function's IAM role |
| `lambda_role_name` | Name of the Lambda function's IAM role |
| `public_url` | Base URL of the app's routes on the REST API, including the stage_name path |
| `report_state_parameter_prefix` | SSM path where the function keeps state between runs, for daily reports, member policy messages, and name grace periods; null when it keeps none |
| `setup_url` | URL of the GitHub App installer, when it is enabled |
| `slack_command_url` | Request URL of the Slack slash command, for an app's manifest; null without Slack |
| `slack_setup_url` | URL of the Slack setup page, when it is enabled |
| `ssm_parameter_arns` | ARNs of the secret parameters the module manages, by variable name |
| `ssm_parameter_prefix` | SSM path under which secrets and the installer's credentials are kept |
| `webhook_secret` | Webhook secret to set in the GitHub App's settings (generated if not provided); null when the installer creates the app |
| `webhook_url` | Webhook URL to set in the GitHub App's settings |

## Architecture

```text
+---------------+     +---------------+     +---------------+
|  EventBridge  |     |  API Gateway  |<----|  GitHub App,  |
|   schedules   |     |   REST API    |     |  Slack app    |
+-------+-------+     +-------+-------+     +---------------+
        |                     |
        +----------+----------+
                   v
         +---------+---------+     +---------------+
         |      Lambda       |<----|      SSM      |
         |  github-ops-app   |     |    secrets    |
         +---------+---------+     +---------------+
                   |
       +-----------+-----------+
       v           v           v
   GitHub API   Okta API   Slack API
```

## Okta sync rules

With `enabled`, `okta_config` needs `domain`, `client_id`, `private_key` and at
least one rule in `sync_rules`. It also takes `private_key_id`, `scopes`,
`github_user_field` (default `githubUsername`), `sync_safety_threshold`
(default `0.5`) and `orphaned_user_notifications` (default `true`). Each rule
sets exactly one of `okta_group_name` and `okta_group_pattern`:

```hcl
  okta_config = {
    enabled     = true
    domain      = "acme.okta.com"
    client_id   = var.okta_client_id
    private_key = var.okta_private_key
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
  }

  okta_sync_schedule = { enabled = true }
```

A rule with a pattern names its teams with `github_team_prefix` and
`strip_prefix`, not `github_team_name`. The other fields are `name`,
`enabled`, `sync_members`, `team_privacy` and `create_team_if_missing`; without
the last, a missing team is reported instead of created. See
[github-ops-app's sync rules](https://github.com/cruxstack/github-ops-app#okta-sync-rules)
for what each does.

## Member policy

A member policy sets what group members' GitHub accounts must meet to be
synced to teams. It needs `okta_config` and github-ops-app v1.5.0 or later:

```hcl
  member_policy_config = {
    prohibited_key_types = ["ed25519", "rsa-2048"]
    name                 = "present"
  }
```

`prohibited_key_types` takes the types of `ssh-keygen -t`: `dsa`, `rsa`,
`ecdsa`, `ecdsa-sk`, `ed25519` and `ed25519-sk`. A size limits `rsa` or
`ecdsa` to keys of that size or smaller, so `rsa-2048` prohibits RSA keys of
2048 bits or fewer. Keys members push with and keys they sign commits with are
both checked. `name` sets what the GitHub profile name must have: `present`, a
first and a last name; `last-name`, the Okta last name; or `full-name`, the
Okta first name or nickname, and last name.

Members who fail the policy are kept out of every synced team, and added back
at the first sync after they fix their account; with `enforce = false` they are
only reported. `name_grace_days` gives members whose only problem is their
name that many days to fix it. With Slack, each one gets a direct message
unless `notify_members` is false. The Slack app needs the `users:read` and
`users:read.email` scopes for that, so an app installed before github-ops-app
v1.5.0 must be reinstalled. See
[github-ops-app's member policy](https://github.com/cruxstack/github-ops-app#member-policy)
for details.

## Daily reports

By default, the Okta sync, orphaned users and security alerts reports post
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
`daily_time`. Both schedules then default to `rate(1 hour)`. The function keeps
what each report last posted, and the member policy's state, in SSM String
parameters under the `report_state_parameter_prefix` output.

## Creating the GitHub App

Leave out the app's credentials and turn on the installer to create the app
from the function:

```hcl
  github_app_config = { org = "acme" }
  installer_config  = { enabled = true }
```

1. Apply, and open the `setup_url` output.
2. Create the app. The installer fills in the webhook URL.
3. Install the app on the organization from the success page.
4. Upload the app's icon, which GitHub can't set from a manifest; the success
   page offers it to download.

The installer saves the app's ID, private key and webhook secret as SSM
parameters under the `ssm_parameter_prefix` output, and the function reads
them from there. Once an app is registered, the function refuses new installer
codes, so the installer can stay on. To turn it off, set `app_id` to the app's
ID, and `private_key` and `webhook_secret` to the ARNs of the
`APP_GITHUB_APP_PRIVATE_KEY` and `APP_GITHUB_WEBHOOK_SECRET` parameters.
Terraform doesn't manage the parameters the installer creates, so
`terraform destroy` leaves them.

## Slack setup page

Leave out the Slack token and turn on the setup page to create the Slack app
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
   `slack_config.command_allowed_users`, set `slack_setup_config` to
   `{ enabled = false }`, and apply.

The page saves the token and signing secret as SSM parameters under the
`ssm_parameter_prefix` output. While `slack_config.token` is empty, the
function reads them from there. Terraform doesn't manage these parameters
either.

## Slash command

`/github-ops sync` runs the Okta sync and `/github-ops security-alerts` posts
the security alerts report, for the Slack user IDs in
`slack_config.command_allowed_users`. An app from the setup page has the
command already. For your own app, add the command with the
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

## Custom domain and TLS

The API is a regional REST API whose TLS security policy defaults to
`SecurityPolicy_TLS13_1_2_PFS_PQ_2025_09`: TLS 1.3 and 1.2 with forward
secrecy, and hybrid post-quantum key exchange (X25519MLKEM768) for clients that
offer it. To serve the API on your own host name:

```hcl
  api_gateway_config = {
    domain_name     = "github-ops.example.com"
    certificate_arn = "arn:aws:acm:us-east-1:111122223333:certificate/..."
    route53_zone_id = "Z0123456789ABC"
  }
```

The certificate must be an ACM certificate in the API's region. The domain
uses the same security policy and maps to the API without a base path, and the
`execute-api` endpoint is turned off. With `route53_zone_id`, the module adds
an alias record; without it, point the domain at the
`api_gateway_domain_regional_domain_name` and
`api_gateway_domain_regional_zone_id` outputs. `security_policy` and
`endpoint_access_mode` (`BASIC` or `STRICT`) apply to the API and the domain;
see
[API Gateway security policies](https://docs.aws.amazon.com/apigateway/latest/developerguide/apigateway-security-policies.html).

## Secrets

Each secret the module passes to the function (the GitHub App private key,
webhook secret, Okta private key, Slack token and signing secret, and admin
token) is an SSM SecureString parameter under `ssm_config.parameter_prefix`.
The function gets the parameter's ARN, so the value doesn't appear in its
configuration, and its role can read only those parameters. Set
`ssm_config.store_secrets = false` to pass them as plain environment variables
instead.

To keep a secret out of Terraform, set it to the ARN of a parameter you manage.
The module passes the ARN as is and lets the function read that parameter:

```hcl
  slack_config = {
    enabled = true
    token   = "arn:aws:ssm:us-east-1:111122223333:parameter/slack/token"
    channel = "C01234ABCDE"
  }
```

## Upgrading

### From v1 to v2

v2 replaces the API Gateway HTTP API with a REST API, which can use a TLS
policy with post-quantum key exchange. The REST API has a new URL and needs
github-ops-app v1.4.0 or later; an older `app_version` fails the plan. Its
access logs need the region's API Gateway CloudWatch Logs role.

Applying v2 as is removes the HTTP API, and GitHub and Slack keep calling its
URL until you change them. To move without a gap:

1. Upgrade with `http_api_enabled = true`, and a custom domain if you want one,
   and apply. The REST API is added next to the HTTP API, which keeps its URL.
   The URL outputs (`webhook_url`, `slack_command_url`, `setup_url`,
   `slack_setup_url`, `public_url`) now point to the REST API, and
   `http_api_endpoint` is the old base URL.
2. Move every caller to the new URLs:
   - the GitHub App's webhook URL to `webhook_url`
   - the Slack slash command's request URL to `slack_command_url`, and for an
     app from the setup page, its OAuth redirect URL to
     `<public_url>/slack/oauth/callback`
   - anything that calls `/server/*` or `/scheduled/*` with the admin token
3. Check that GitHub's recent deliveries and the slash command reach the new
   URL; the REST API's requests are in the `/aws/apigateway/<id>` log group.
4. Remove `http_api_enabled` and apply. The HTTP API is removed.

Other changes:

- `stage_name` is now a path prefix: the REST API's resources are under
  `/<stage_name>`, so paths stay the same. The REST API's own stage is
  `default`, which is in the `execute-api` URL but not in a custom domain's.
- The `api_gateway_*` outputs describe the REST API. `api_gateway_endpoint` is
  the custom domain's URL, or else the stage's invoke URL, ending in `/default`.
- Request bodies reach the function base64-encoded; the app decodes them.
- Access logs keep their keys; `routeKey` holds the REST API's resource path.

### From v0 to v1

v1 runs
[github-ops-app v1](https://github.com/cruxstack/github-ops-app/blob/main/docs/upgrading-to-v1.md),
which validates its configuration at startup, requires signed webhooks, and
needs two more GitHub App permissions; read its upgrade guide too.

| v0 | v1 |
| --- | --- |
| `bot_version` (default `latest`) | `app_version` (pinned to a release) |
| `bot_repo` | `app_repo` |
| `bot_force_rebuild_id` | `app_force_rebuild_id` |
| `okta_config.key_id` | `okta_config.private_key_id`; the old one never reached the app |
| `okta_config.github_user_field` (default `login`) | default `githubUsername`, as in the app |
| `okta_config.sync_rules` (`list(any)`) | typed rules; unknown fields are an error |
| `api_gateway_config.cors_allow_origins` | removed; webhooks don't need CORS |
| `lambda_config.runtime` | removed; always `provided.al2023` |

Other changes:

- The function is built with the buildkit provider instead of the Docker-based
  artifact packager. The packager's resources are forgotten from the state,
  not destroyed.
- Secrets move to SSM SecureString parameters. Set
  `ssm_config.store_secrets = false` to keep plain environment variables.
- The function runs on `arm64` by default; v0 always built for amd64. Set
  `lambda_config.architecture = "x86_64"` to keep it.
- The timeout defaults to 600 seconds, so a full Okta sync can finish.
- `github_app_config.installation_id` is optional; the app looks it up.
- `github_app_config.base_url` supports GitHub Enterprise Server.
- `create_team_if_missing` defaults to `false` in the app; set it on rules that
  should create teams.
- With `stage_name = "$default"`, routes have no base path; v0 set a base path
  of `/$default`, which broke every route.
- A schedule without its feature enabled is an error.
- API routes are throttled (burst 100, 50 requests per second).

## License

Apache-2.0. See [LICENSE](LICENSE).
