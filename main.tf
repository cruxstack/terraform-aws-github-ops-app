# =================================================================== locals ===

locals {
  enabled = module.this.enabled

  aws_account_id  = data.aws_caller_identity.current.account_id
  aws_region_name = data.aws_region.current.region
  aws_partition   = data.aws_partition.current.partition

  goarch = var.lambda_config.architecture == "arm64" ? "arm64" : "amd64"

  # the config objects are sensitive as a whole; these flags reveal nothing
  installer_enabled   = var.installer_config.enabled
  okta_enabled        = nonsensitive(var.okta_config.enabled)
  slack_enabled       = nonsensitive(var.slack_config.enabled)
  slack_setup_enabled = var.slack_setup_config.enabled
  admin_enabled       = nonsensitive(var.admin_token_config.enabled)
  store_secrets       = var.ssm_config.store_secrets

  # without a token, slack's token and signing secret are the ones the setup
  # page saves under the prefix
  slack_saved_credentials = local.slack_enabled && nonsensitive(var.slack_config.token == "")
  slack_signing_secret    = local.slack_enabled && nonsensitive(var.slack_config.signing_secret != "")
  # the slash command runs its jobs in async invocations of the function
  slack_commands = local.slack_saved_credentials || local.slack_signing_secret
  # the installer and the slack setup page save credentials under the prefix
  saves_credentials = local.installer_enabled || local.slack_setup_enabled

  reports_daily        = var.report_config.repeat == "daily"
  security_alerts_rate = coalesce(var.security_alerts_schedule.schedule_expression, local.reports_daily ? "rate(1 hour)" : "rate(24 hours)")

  member_policy_enabled = length(var.member_policy_config.prohibited_key_types) > 0 || var.member_policy_config.name != "off"
  # the app messages members only through slack
  member_policy_notifies = local.member_policy_enabled && local.slack_enabled && var.member_policy_config.notify_members
  member_policy_grace    = local.member_policy_enabled && var.member_policy_config.name_grace_days > 0

  # daily reports remember what they last posted, member policy messages whom
  # they told, and name grace periods when each began; the app refuses a
  # state prefix that nothing uses
  keeps_state  = local.reports_daily || local.member_policy_notifies || local.member_policy_grace
  state_prefix = var.report_config.state_parameter_prefix != "" ? var.report_config.state_parameter_prefix : "${local.ssm_parameter_prefix}state/"

  # built from its parts, since the function's own arn would make its role
  # policy depend on it
  function_arn = "arn:${local.aws_partition}:lambda:${local.aws_region_name}:${local.aws_account_id}:function:${module.this.id}"

  generate_webhook_secret = !local.installer_enabled && nonsensitive(var.github_app_config.webhook_secret == "")
  generate_admin_token    = local.admin_enabled && nonsensitive(var.admin_token_config.token == "")

  # one() is null when the module is disabled and nothing is generated
  github_webhook_secret = local.installer_enabled ? "" : (local.generate_webhook_secret ? one(random_password.webhook_secret[*].result) : var.github_app_config.webhook_secret)
  admin_token           = local.admin_enabled ? (local.generate_admin_token ? one(random_password.admin_token[*].result) : var.admin_token_config.token) : ""

  ssm_parameter_prefix     = var.ssm_config.parameter_prefix != "" ? var.ssm_config.parameter_prefix : "/${module.this.id}/"
  ssm_parameter_arn_prefix = "arn:${local.aws_partition}:ssm:${local.aws_region_name}:${local.aws_account_id}:parameter${local.ssm_parameter_prefix}"

  # secrets passed to the function, as ssm parameters or plain variables; in
  # installer mode the installer saves the github app's own credentials
  provided_secrets = merge(
    local.installer_enabled ? {} : { APP_GITHUB_APP_PRIVATE_KEY = var.github_app_config.private_key },
    local.installer_enabled || local.generate_webhook_secret ? {} : { APP_GITHUB_WEBHOOK_SECRET = var.github_app_config.webhook_secret },
    local.okta_enabled ? { APP_OKTA_PRIVATE_KEY = var.okta_config.private_key } : {},
    local.slack_enabled && !local.slack_saved_credentials ? { APP_SLACK_TOKEN = var.slack_config.token } : {},
    local.slack_signing_secret ? { APP_SLACK_SIGNING_SECRET = var.slack_config.signing_secret } : {},
    local.admin_enabled && !local.generate_admin_token ? { APP_ADMIN_TOKEN = var.admin_token_config.token } : {},
  )
  generated_secrets = merge(
    local.generate_webhook_secret ? { APP_GITHUB_WEBHOOK_SECRET = local.github_webhook_secret } : {},
    local.generate_admin_token ? { APP_ADMIN_TOKEN = local.admin_token } : {},
  )
  secrets      = merge(local.provided_secrets, local.generated_secrets)
  secret_names = nonsensitive(toset(keys(local.secrets)))
  # a secret given as an ssm parameter arn is passed as is, and its parameter
  # is readable; only whether it is an arn is revealed. generated secrets are
  # never arns, and are unknown until apply.
  secret_given_arns = {
    for name in nonsensitive(keys(local.provided_secrets)) : name => nonsensitive(local.provided_secrets[name])
    if nonsensitive(can(regex("^arn:aws[a-z-]*:ssm:", local.provided_secrets[name])))
  }
  stored_secret_names = local.store_secrets ? toset([
    for name in local.secret_names : name if !contains(keys(local.secret_given_arns), name)
  ]) : toset([])
  secret_environment = {
    for name in local.secret_names :
    name => contains(local.stored_secret_names, name) ? try(aws_ssm_parameter.secret[name].arn, null) : local.secrets[name]
  }
  slack_saved_credential_arns = local.slack_saved_credentials ? {
    APP_SLACK_TOKEN          = "${local.ssm_parameter_arn_prefix}APP_SLACK_TOKEN"
    APP_SLACK_SIGNING_SECRET = "${local.ssm_parameter_arn_prefix}APP_SLACK_SIGNING_SECRET"
  } : {}
  readable_parameter_arns = distinct(concat(var.ssm_parameter_arns, values(local.secret_given_arns), values(local.slack_saved_credential_arns)))

  # the installers save credentials under the prefix
  credential_store_environment = local.saves_credentials ? merge({
    STORAGE_MODE             = "aws-ssm"
    AWS_SSM_PARAMETER_PREFIX = local.ssm_parameter_prefix
  }, var.ssm_config.kms_key_arn != "" ? { AWS_SSM_KMS_KEY_ID = var.ssm_config.kms_key_arn } : {}) : {}

  # the installer saves the credentials under the prefix, and the function
  # reads them from there once they exist
  github_credentials_environment = local.installer_enabled ? {
    GITHUB_APP_INSTALLER_ENABLED = "true"
    APP_GITHUB_APP_ID            = "${local.ssm_parameter_arn_prefix}APP_GITHUB_APP_ID"
    APP_GITHUB_APP_PRIVATE_KEY   = "${local.ssm_parameter_arn_prefix}APP_GITHUB_APP_PRIVATE_KEY"
    APP_GITHUB_WEBHOOK_SECRET    = "${local.ssm_parameter_arn_prefix}APP_GITHUB_WEBHOOK_SECRET"
    } : {
    APP_GITHUB_APP_ID = var.github_app_config.app_id
  }

  api_enabled        = local.enabled && var.api_gateway_config.enabled
  http_api_enabled   = local.api_enabled && var.http_api_enabled
  api_domain_enabled = local.api_enabled && var.api_gateway_config.domain_name != ""
  # the http api's named stage prefixes every path, and the rest api's
  # resources sit under the same prefix, so both pass the function one path
  base_path  = var.api_gateway_config.enabled && var.api_gateway_config.stage_name != "$default" ? "/${var.api_gateway_config.stage_name}" : ""
  api_url    = local.api_domain_enabled ? "https://${var.api_gateway_config.domain_name}" : one(aws_api_gateway_stage.this[*].invoke_url)
  public_url = local.api_enabled ? "${local.api_url}${local.base_path}" : ""

  # endpoint access mode applies only to the enhanced security policies
  api_endpoint_access_mode = startswith(var.api_gateway_config.security_policy, "SecurityPolicy_") ? var.api_gateway_config.endpoint_access_mode : null

  # built from its parts, so the api doesn't depend on the function, whose
  # environment has the api's url
  function_invoke_arn = "arn:${local.aws_partition}:apigateway:${local.aws_region_name}:lambda:path/2015-03-31/functions/${local.function_arn}/invocations"

  # routes as "METHOD /path"; the rest api's are under the base path
  api_routes = ["ANY /{proxy+}"]
  rest_api_operations = {
    for route in local.api_routes : "${local.base_path}${split(" ", route)[1]}" => {
      (split(" ", route)[0] == "ANY" ? "x-amazon-apigateway-any-method" : lower(split(" ", route)[0])) = {
        parameters = [
          for match in regexall("\\{([A-Za-z0-9_]+)\\+?\\}", split(" ", route)[1]) :
          { name = match[0], in = "path", required = true, schema = { type = "string" } }
        ]
        "x-amazon-apigateway-integration" = {
          type                 = "aws_proxy"
          httpMethod           = "POST"
          uri                  = local.function_invoke_arn
          payloadFormatVersion = "1.0"
        }
      }
    }...
  }
  rest_api_body = jsonencode({
    openapi = "3.0.1"
    info    = { title = module.this.id, version = "1.0" }
    paths   = { for path, operations in local.rest_api_operations : path => merge(operations...) }
  })

  # unset rule fields are left out, so the app applies its defaults
  okta_sync_rules = jsonencode([
    for rule in var.okta_config.sync_rules : { for k, v in rule : k => v if v != null }
  ])

  lambda_environment = merge(
    {
      APP_LOG_LEVEL               = var.log_level
      APP_GITHUB_ORG              = var.github_app_config.org
      APP_PR_COMPLIANCE_ENABLED   = tostring(var.pr_compliance_config.enabled)
      APP_SECURITY_ALERTS_ENABLED = tostring(var.security_alerts_config.enabled)
    },
    var.github_app_config.installation_id != "" ? { APP_GITHUB_INSTALLATION_ID = var.github_app_config.installation_id } : {},
    var.github_app_config.base_url != "" ? { APP_GITHUB_BASE_URL = var.github_app_config.base_url } : {},
    local.base_path != "" ? { APP_BASE_PATH = local.base_path } : {},
    local.public_url != "" ? { APP_PUBLIC_URL = local.public_url } : {},
    var.pr_compliance_config.enabled ? {
      APP_PR_MONITORED_BRANCHES = join(",", var.pr_compliance_config.monitored_branches)
    } : {},
    var.security_alerts_config.enabled ? {
      APP_SECURITY_ALERTS_MIN_AGE_DAYS = tostring(var.security_alerts_config.min_age_days)
      APP_SECURITY_ALERTS_MIN_SEVERITY = var.security_alerts_config.min_severity
    } : {},
    var.security_alerts_config.enabled && var.security_alerts_config.include_archived_repos ? {
      APP_SECURITY_ALERTS_INCLUDE_ARCHIVED_REPOS = "true"
    } : {},
    local.okta_enabled ? merge(
      {
        APP_OKTA_DOMAIN                      = var.okta_config.domain
        APP_OKTA_CLIENT_ID                   = var.okta_config.client_id
        APP_OKTA_GITHUB_USER_FIELD           = var.okta_config.github_user_field
        APP_OKTA_SYNC_RULES                  = local.okta_sync_rules
        APP_OKTA_SYNC_SAFETY_THRESHOLD       = tostring(var.okta_config.sync_safety_threshold)
        APP_OKTA_ORPHANED_USER_NOTIFICATIONS = tostring(var.okta_config.orphaned_user_notifications)
      },
      var.okta_config.private_key_id != "" ? { APP_OKTA_PRIVATE_KEY_ID = var.okta_config.private_key_id } : {},
      length(var.okta_config.scopes) > 0 ? { APP_OKTA_SCOPES = join(",", var.okta_config.scopes) } : {},
    ) : {},
    local.slack_enabled ? merge(
      { APP_SLACK_CHANNEL = var.slack_config.channel },
      var.slack_config.channel_pr_bypass != "" ? { APP_SLACK_CHANNEL_PR_BYPASS = var.slack_config.channel_pr_bypass } : {},
      var.slack_config.channel_okta_sync != "" ? { APP_SLACK_CHANNEL_OKTA_SYNC = var.slack_config.channel_okta_sync } : {},
      var.slack_config.channel_orphaned_users != "" ? { APP_SLACK_CHANNEL_ORPHANED_USERS = var.slack_config.channel_orphaned_users } : {},
      var.slack_config.channel_security_alerts != "" ? { APP_SLACK_CHANNEL_SECURITY_ALERTS = var.slack_config.channel_security_alerts } : {},
      var.pr_compliance_config.slack_footer_note != "" ? { APP_SLACK_FOOTER_NOTE_PR_BYPASS = var.pr_compliance_config.slack_footer_note } : {},
      var.slack_config.command != "" ? { APP_SLACK_COMMAND = var.slack_config.command } : {},
      length(var.slack_config.command_allowed_users) > 0 ? { APP_SLACK_COMMAND_ALLOWED_USERS = join(",", var.slack_config.command_allowed_users) } : {},
    ) : {},
    local.slack_setup_enabled ? merge(
      { APP_SLACK_SETUP_ENABLED = "true" },
      var.slack_setup_config.app_name != "" ? { APP_SLACK_APP_NAME = var.slack_setup_config.app_name } : {},
    ) : {},
    local.member_policy_enabled ? merge(
      { APP_MEMBER_POLICY_ENFORCE = tostring(var.member_policy_config.enforce) },
      length(var.member_policy_config.prohibited_key_types) > 0 ? {
        APP_MEMBER_POLICY_PROHIBITED_KEY_TYPES = join(",", var.member_policy_config.prohibited_key_types)
      } : {},
      var.member_policy_config.name != "off" ? { APP_MEMBER_POLICY_NAME = var.member_policy_config.name } : {},
      local.member_policy_grace ? { APP_MEMBER_POLICY_NAME_GRACE_DAYS = tostring(var.member_policy_config.name_grace_days) } : {},
      # set without slack, the app refuses it
      local.slack_enabled ? { APP_MEMBER_POLICY_NOTIFY_MEMBERS = tostring(var.member_policy_config.notify_members) } : {},
      var.member_policy_config.slack_footer_note != "" ? { APP_SLACK_FOOTER_NOTE_MEMBER_POLICY = var.member_policy_config.slack_footer_note } : {},
    ) : {},
    local.reports_daily ? {
      APP_REPORT_REPEAT     = "daily"
      APP_REPORT_DAILY_TIME = var.report_config.daily_time
      APP_REPORT_TIMEZONE   = var.report_config.timezone
    } : {},
    local.keeps_state ? { APP_STATE_SSM_PREFIX = local.state_prefix } : {},
    local.credential_store_environment,
    local.github_credentials_environment,
    local.slack_saved_credential_arns,
    local.secret_environment,
    var.lambda_environment_variables,
  )
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}

# ================================================================= secrets ===

resource "random_password" "webhook_secret" {
  count = local.enabled && local.generate_webhook_secret ? 1 : 0

  length  = 32
  special = false
}

resource "random_password" "admin_token" {
  count = local.enabled && local.generate_admin_token ? 1 : 0

  length  = 32
  special = false
}

resource "aws_ssm_parameter" "secret" {
  for_each = local.enabled ? local.stored_secret_names : toset([])

  name        = "${local.ssm_parameter_prefix}${each.key}"
  description = "${each.key} for ${module.this.id}"
  type        = "SecureString"
  value       = local.secrets[each.key]
  key_id      = var.ssm_config.kms_key_arn != "" ? var.ssm_config.kms_key_arn : null

  tags = module.this.tags
}

# ================================================================== lambda ===

# transitional: forget the pre-buildkit module.bot_artifact from state on
# upgrade, instead of trying to destroy its docker image
removed {
  from = module.bot_artifact

  lifecycle {
    destroy = false
  }
}

data "buildkit_context" "app" {
  count = local.enabled ? 1 : 0

  path = abspath("${path.module}/assets/lambda-function")
}

# github-ops-app built at app_version for the function's architecture
resource "buildkit_artifact" "app" {
  count = local.enabled ? 1 : 0

  build_context     = abspath("${path.module}/assets/lambda-function")
  dockerfile        = "Dockerfile"
  target            = "package"
  artifact_src_path = "/tmp/package.zip"
  artifact_src_type = "zip"
  artifact_dst_path = "${path.module}/dist/${module.this.id}/package.zip"

  build_args = {
    APP_VERSION = var.app_version
    APP_REPO    = var.app_repo
    GOARCH      = local.goarch
  }

  triggers = {
    context          = data.buildkit_context.app[0].digest
    app_version      = var.app_version
    app_repo         = var.app_repo
    goarch           = local.goarch
    force_rebuild_id = var.app_force_rebuild_id
  }
}

resource "aws_lambda_function" "this" {
  count = local.enabled ? 1 : 0

  function_name                  = module.this.id
  description                    = "GitHub Ops App: Okta group sync, PR compliance, and security alert reports"
  role                           = aws_iam_role.this[0].arn
  handler                        = "bootstrap"
  runtime                        = "provided.al2023"
  memory_size                    = var.lambda_config.memory_size
  timeout                        = var.lambda_config.timeout
  reserved_concurrent_executions = var.lambda_config.reserved_concurrent_executions
  architectures                  = [var.lambda_config.architecture]

  filename         = buildkit_artifact.app[0].artifact_path
  source_code_hash = buildkit_artifact.app[0].artifact_sha256

  environment {
    variables = local.lambda_environment
  }

  lifecycle {
    precondition {
      condition     = local.installer_enabled || nonsensitive(var.github_app_config.app_id != "" && var.github_app_config.private_key != "")
      error_message = "github_app_config.app_id and private_key are required unless installer_config.enabled is true."
    }
    precondition {
      condition     = !local.slack_setup_enabled || local.slack_saved_credentials
      error_message = "slack_setup_config.enabled requires slack_config.enabled with an empty token, so the function reads what the setup page saves."
    }
    precondition {
      condition     = !local.member_policy_enabled || local.okta_enabled
      error_message = "member_policy_config requires okta_config.enabled, since the okta sync enforces it."
    }
    precondition {
      condition     = !local.member_policy_enabled || !can(regex("^v(0|1\\.[0-4])\\.", var.app_version))
      error_message = "member_policy_config needs github-ops-app v1.5.0 or later; app_version is ${var.app_version}."
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.lambda,
    aws_iam_role_policy.this,
  ]

  tags = module.this.tags
}

resource "aws_cloudwatch_log_group" "lambda" {
  count = local.enabled ? 1 : 0

  name              = "/aws/lambda/${module.this.id}"
  retention_in_days = var.lambda_log_retention_days
  tags              = module.this.tags
}

# ============================================================= api gateway ===

resource "aws_api_gateway_rest_api" "this" {
  count = local.api_enabled ? 1 : 0

  name                         = module.this.id
  description                  = "GitHub Ops App webhooks and admin API"
  body                         = local.rest_api_body
  binary_media_types           = ["*/*"] # request bodies reach the function as base64
  security_policy              = var.api_gateway_config.security_policy
  endpoint_access_mode         = local.api_endpoint_access_mode
  disable_execute_api_endpoint = local.api_domain_enabled

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  lifecycle {
    precondition {
      condition     = !can(regex("^v(0|1\\.[0-3])\\.", var.app_version))
      error_message = "The REST API needs github-ops-app v1.4.0 or later, which accepts its payload format 1.0 events; app_version is ${var.app_version}."
    }
  }

  tags = module.this.tags
}

resource "aws_api_gateway_deployment" "this" {
  count = local.api_enabled ? 1 : 0

  rest_api_id = aws_api_gateway_rest_api.this[0].id

  triggers = {
    redeployment = sha1(local.rest_api_body)
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_stage" "this" {
  count = local.api_enabled ? 1 : 0

  rest_api_id   = aws_api_gateway_rest_api.this[0].id
  deployment_id = aws_api_gateway_deployment.this[0].id
  stage_name    = "default"

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_gateway[0].arn
    format = jsonencode({
      requestId         = "$context.requestId"
      ip                = "$context.identity.sourceIp"
      requestTime       = "$context.requestTime"
      httpMethod        = "$context.httpMethod"
      path              = "$context.path"
      routeKey          = "$context.resourcePath"
      status            = "$context.status"
      protocol          = "$context.protocol"
      responseLength    = "$context.responseLength"
      integrationStatus = "$context.integration.status"
      integrationError  = "$context.integration.error"
    })
  }

  tags = module.this.tags
}

resource "aws_api_gateway_method_settings" "this" {
  count = local.api_enabled ? 1 : 0

  rest_api_id = aws_api_gateway_rest_api.this[0].id
  stage_name  = aws_api_gateway_stage.this[0].stage_name
  method_path = "*/*"

  settings {
    metrics_enabled        = false
    logging_level          = "OFF"
    throttling_burst_limit = var.api_gateway_config.throttling_burst_limit
    throttling_rate_limit  = var.api_gateway_config.throttling_rate_limit
  }
}

resource "aws_cloudwatch_log_group" "api_gateway" {
  count = local.api_enabled ? 1 : 0

  name              = "/aws/apigateway/${module.this.id}"
  retention_in_days = var.lambda_log_retention_days
  tags              = module.this.tags
}

resource "aws_lambda_permission" "rest_api" {
  count = local.api_enabled ? 1 : 0

  statement_id  = "AllowExecutionFromAPIGatewayRESTAPI"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this[0].function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.this[0].execution_arn}/*"
}

# ----------------------------------------------------------- custom domain ---

resource "aws_api_gateway_domain_name" "this" {
  count = local.api_domain_enabled ? 1 : 0

  domain_name              = var.api_gateway_config.domain_name
  regional_certificate_arn = var.api_gateway_config.certificate_arn
  security_policy          = var.api_gateway_config.security_policy
  endpoint_access_mode     = local.api_endpoint_access_mode

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  tags = module.this.tags
}

resource "aws_api_gateway_base_path_mapping" "this" {
  count = local.api_domain_enabled ? 1 : 0

  api_id      = aws_api_gateway_rest_api.this[0].id
  stage_name  = aws_api_gateway_stage.this[0].stage_name
  domain_name = aws_api_gateway_domain_name.this[0].domain_name
}

resource "aws_route53_record" "api" {
  count = local.api_domain_enabled && var.api_gateway_config.route53_zone_id != "" ? 1 : 0

  zone_id = var.api_gateway_config.route53_zone_id
  name    = aws_api_gateway_domain_name.this[0].domain_name
  type    = "A"

  alias {
    name                   = aws_api_gateway_domain_name.this[0].regional_domain_name
    zone_id                = aws_api_gateway_domain_name.this[0].regional_zone_id
    evaluate_target_health = false
  }
}

# ---------------------------------------------------------------- http api ---

# the http api of module versions before v2, kept by http_api_enabled at its
# old url while callers move to the rest api

resource "aws_apigatewayv2_api" "this" {
  count = local.http_api_enabled ? 1 : 0

  name          = module.this.id
  protocol_type = "HTTP"
  description   = "GitHub Ops App webhooks and admin API"

  tags = module.this.tags
}

resource "aws_apigatewayv2_stage" "this" {
  count = local.http_api_enabled ? 1 : 0

  api_id      = aws_apigatewayv2_api.this[0].id
  name        = var.api_gateway_config.stage_name
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = var.api_gateway_config.throttling_burst_limit
    throttling_rate_limit  = var.api_gateway_config.throttling_rate_limit
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_gateway[0].arn
    format = jsonencode({
      requestId         = "$context.requestId"
      ip                = "$context.identity.sourceIp"
      requestTime       = "$context.requestTime"
      httpMethod        = "$context.httpMethod"
      path              = "$context.path"
      routeKey          = "$context.routeKey"
      status            = "$context.status"
      protocol          = "$context.protocol"
      responseLength    = "$context.responseLength"
      integrationStatus = "$context.integrationStatus"
      integrationError  = "$context.integrationErrorMessage"
    })
  }

  tags = module.this.tags
}

resource "aws_apigatewayv2_integration" "this" {
  count = local.http_api_enabled ? 1 : 0

  api_id                 = aws_apigatewayv2_api.this[0].id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.this[0].invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "proxy" {
  count = local.http_api_enabled ? 1 : 0

  api_id    = aws_apigatewayv2_api.this[0].id
  route_key = local.api_routes[0]
  target    = "integrations/${aws_apigatewayv2_integration.this[0].id}"
}

resource "aws_lambda_permission" "api_gateway" {
  count = local.http_api_enabled ? 1 : 0

  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this[0].function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.this[0].execution_arn}/*/*"
}

# ============================================================= eventbridge ===

# each schedule sends an event whose detail names the scheduled action

resource "aws_cloudwatch_event_rule" "okta_sync" {
  count = local.enabled && var.okta_sync_schedule.enabled ? 1 : 0

  name                = "${module.this.id}-okta-sync"
  description         = "Scheduled Okta group sync of ${module.this.id}"
  schedule_expression = var.okta_sync_schedule.schedule_expression
  tags                = module.this.tags

  lifecycle {
    precondition {
      condition     = local.okta_enabled
      error_message = "okta_sync_schedule requires okta_config.enabled."
    }
  }
}

resource "aws_cloudwatch_event_target" "okta_sync" {
  count = local.enabled && var.okta_sync_schedule.enabled ? 1 : 0

  rule      = aws_cloudwatch_event_rule.okta_sync[0].name
  target_id = "OktaSyncLambda"
  arn       = aws_lambda_function.this[0].arn

  input_transformer {
    input_paths = {
      id          = "$.id"
      source      = "$.source"
      detail_type = "$.detail-type"
      time        = "$.time"
      region      = "$.region"
    }
    input_template = <<-EOF
      {
        "version": "0",
        "id": <id>,
        "source": <source>,
        "detail-type": <detail_type>,
        "time": <time>,
        "region": <region>,
        "detail": {"action": "okta-sync"}
      }
    EOF
  }
}

resource "aws_lambda_permission" "eventbridge" {
  count = local.enabled && var.okta_sync_schedule.enabled ? 1 : 0

  statement_id  = "AllowExecutionFromEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this[0].function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.okta_sync[0].arn
}

resource "aws_cloudwatch_event_rule" "security_alerts" {
  count = local.enabled && var.security_alerts_schedule.enabled ? 1 : 0

  name                = "${module.this.id}-security-alerts"
  description         = "Scheduled security alerts report of ${module.this.id}"
  schedule_expression = local.security_alerts_rate
  tags                = module.this.tags

  lifecycle {
    precondition {
      condition     = var.security_alerts_config.enabled
      error_message = "security_alerts_schedule requires security_alerts_config.enabled."
    }
  }
}

resource "aws_cloudwatch_event_target" "security_alerts" {
  count = local.enabled && var.security_alerts_schedule.enabled ? 1 : 0

  rule      = aws_cloudwatch_event_rule.security_alerts[0].name
  target_id = "SecurityAlertsLambda"
  arn       = aws_lambda_function.this[0].arn

  input_transformer {
    input_paths = {
      id          = "$.id"
      source      = "$.source"
      detail_type = "$.detail-type"
      time        = "$.time"
      region      = "$.region"
    }
    input_template = <<-EOF
      {
        "version": "0",
        "id": <id>,
        "source": <source>,
        "detail-type": <detail_type>,
        "time": <time>,
        "region": <region>,
        "detail": {"action": "security-alerts"}
      }
    EOF
  }
}

resource "aws_lambda_permission" "eventbridge_security_alerts" {
  count = local.enabled && var.security_alerts_schedule.enabled ? 1 : 0

  statement_id  = "AllowExecutionFromEventBridgeSecurityAlerts"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this[0].function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.security_alerts[0].arn
}

# --------------------------------------------------------------------- iam ---

resource "aws_iam_role" "this" {
  count = local.enabled ? 1 : 0

  name        = module.this.id
  description = "Role of the ${module.this.id} Lambda function"

  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [{
      Effect    = "Allow"
      Principal = { "Service" : "lambda.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })

  tags = module.this.tags
}

data "aws_iam_policy_document" "this" {
  count = local.enabled ? 1 : 0

  statement {
    sid    = "CloudWatchLogsAccess"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["${aws_cloudwatch_log_group.lambda[0].arn}:*"]
  }

  dynamic "statement" {
    for_each = length(local.stored_secret_names) > 0 ? [1] : []

    content {
      sid       = "ReadSecrets"
      effect    = "Allow"
      actions   = ["ssm:GetParameter"]
      resources = [for name in local.stored_secret_names : aws_ssm_parameter.secret[name].arn]
    }
  }

  # the installers read their status and save credentials under the prefix
  dynamic "statement" {
    for_each = local.saves_credentials ? [1] : []

    content {
      sid    = "InstallerCredentials"
      effect = "Allow"
      actions = [
        "ssm:GetParameter",
        "ssm:PutParameter",
      ]
      resources = ["${local.ssm_parameter_arn_prefix}*"]
    }
  }

  dynamic "statement" {
    for_each = var.ssm_config.kms_key_arn != "" ? [1] : []

    content {
      sid       = "SecretsKey"
      effect    = "Allow"
      actions   = local.saves_credentials ? ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey"] : ["kms:Decrypt"]
      resources = [var.ssm_config.kms_key_arn]
    }
  }

  dynamic "statement" {
    for_each = length(local.readable_parameter_arns) > 0 ? [1] : []

    content {
      sid       = "ReadParameters"
      effect    = "Allow"
      actions   = ["ssm:GetParameter"]
      resources = local.readable_parameter_arns
    }
  }

  # what the app remembers between runs: see keeps_state
  dynamic "statement" {
    for_each = local.keeps_state ? [1] : []

    content {
      sid    = "AppState"
      effect = "Allow"
      actions = [
        "ssm:GetParameter",
        "ssm:PutParameter",
      ]
      resources = ["arn:${local.aws_partition}:ssm:${local.aws_region_name}:${local.aws_account_id}:parameter${local.state_prefix}*"]
    }
  }

  # the slash command answers slack at once and runs its job in an async
  # invocation of the function
  dynamic "statement" {
    for_each = local.slack_commands ? [1] : []

    content {
      sid       = "SlackCommandJobs"
      effect    = "Allow"
      actions   = ["lambda:InvokeFunction"]
      resources = [local.function_arn, "${local.function_arn}:*"]
    }
  }
}

resource "aws_iam_role_policy" "this" {
  count = local.enabled ? 1 : 0

  name   = module.this.id
  role   = aws_iam_role.this[0].id
  policy = data.aws_iam_policy_document.this[0].json
}
