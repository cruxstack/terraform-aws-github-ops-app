# ================================================================== lambda ===

output "lambda_function_arn" {
  description = "ARN of the Lambda function"
  value       = try(aws_lambda_function.this[0].arn, null)
}

output "lambda_function_name" {
  description = "Name of the Lambda function"
  value       = try(aws_lambda_function.this[0].function_name, null)
}

output "lambda_function_qualified_arn" {
  description = "Qualified ARN of the Lambda function"
  value       = try(aws_lambda_function.this[0].qualified_arn, null)
}

output "lambda_function_invoke_arn" {
  description = "Invoke ARN of the Lambda function"
  value       = try(aws_lambda_function.this[0].invoke_arn, null)
}

# --------------------------------------------------------------------- iam ---

output "lambda_role_arn" {
  description = "ARN of the Lambda function's IAM role"
  value       = try(aws_iam_role.this[0].arn, null)
}

output "lambda_role_name" {
  description = "Name of the Lambda function's IAM role"
  value       = try(aws_iam_role.this[0].name, null)
}

# -------------------------------------------------------------- cloudwatch ---

output "cloudwatch_log_group_name" {
  description = "Name of the Lambda function's log group"
  value       = try(aws_cloudwatch_log_group.lambda[0].name, null)
}

output "cloudwatch_log_group_arn" {
  description = "ARN of the Lambda function's log group"
  value       = try(aws_cloudwatch_log_group.lambda[0].arn, null)
}

# ------------------------------------------------------------- api gateway ---

output "api_gateway_id" {
  description = "ID of the API Gateway REST API"
  value       = try(aws_api_gateway_rest_api.this[0].id, null)
}

output "api_gateway_arn" {
  description = "ARN of the API Gateway REST API"
  value       = try(aws_api_gateway_rest_api.this[0].arn, null)
}

output "api_gateway_endpoint" {
  description = "Base URL of the REST API: the custom domain's URL, or else the stage's invoke URL; without the stage_name path"
  value       = local.api_enabled ? local.api_url : null
}

output "api_gateway_execution_arn" {
  description = "Execution ARN of the API Gateway REST API"
  value       = try(aws_api_gateway_rest_api.this[0].execution_arn, null)
}

output "api_gateway_domain_regional_domain_name" {
  description = "Target of a DNS alias or CNAME record for the custom domain, when api_gateway_config.domain_name is set"
  value       = try(aws_api_gateway_domain_name.this[0].regional_domain_name, null)
}

output "api_gateway_domain_regional_zone_id" {
  description = "Hosted zone ID of a DNS alias record for the custom domain, when api_gateway_config.domain_name is set"
  value       = try(aws_api_gateway_domain_name.this[0].regional_zone_id, null)
}

output "http_api_endpoint" {
  description = "Base URL of the previous HTTP API, without its stage, while http_api_enabled is true"
  value       = try(aws_apigatewayv2_api.this[0].api_endpoint, null)
}

output "public_url" {
  description = "Base URL of the app's routes on the REST API, including the stage_name path"
  value       = local.public_url != "" ? local.public_url : null
}

output "webhook_url" {
  description = "Webhook URL to set in the GitHub App's settings"
  value       = local.public_url != "" ? "${local.public_url}/webhooks" : null
}

output "setup_url" {
  description = "URL of the GitHub App installer, when it is enabled"
  value       = local.public_url != "" && local.installer_enabled ? "${local.public_url}/setup" : null
}

output "slack_setup_url" {
  description = "URL of the Slack setup page, when it is enabled"
  value       = local.public_url != "" && local.slack_setup_enabled ? "${local.public_url}/slack/setup" : null
}

output "slack_command_url" {
  description = "Request URL of the Slack slash command, for an app's manifest; null without Slack"
  value       = local.public_url != "" && local.slack_enabled ? "${local.public_url}/slack/commands" : null
}

output "webhook_secret" {
  description = "Webhook secret to set in the GitHub App's settings (generated if not provided); null when the installer creates the app"
  value       = local.enabled && !local.installer_enabled ? local.github_webhook_secret : null
  sensitive   = true
}

output "admin_token" {
  description = "Admin token for the `/server/*` and `/scheduled/*` endpoints (generated if not provided)"
  value       = local.enabled && local.admin_enabled ? local.admin_token : null
  sensitive   = true
}

# --------------------------------------------------------------------- ssm ---

output "ssm_parameter_prefix" {
  description = "SSM path under which secrets and the installer's credentials are kept"
  value       = local.enabled ? local.ssm_parameter_prefix : null
}

output "report_state_parameter_prefix" {
  description = "SSM path where the function keeps state between runs, for daily reports, member policy messages, and name grace periods; null when it keeps none"
  value       = local.enabled && local.keeps_state ? local.state_prefix : null
}

output "ssm_parameter_arns" {
  description = "ARNs of the secret parameters the module manages, by variable name"
  value       = { for name, param in aws_ssm_parameter.secret : name => param.arn }
}

# ============================================================= eventbridge ===

output "eventbridge_rule_arn" {
  description = "ARN of the Okta sync schedule rule, if enabled"
  value       = try(aws_cloudwatch_event_rule.okta_sync[0].arn, null)
}

output "eventbridge_rule_name" {
  description = "Name of the Okta sync schedule rule, if enabled"
  value       = try(aws_cloudwatch_event_rule.okta_sync[0].name, null)
}

output "eventbridge_security_alerts_rule_arn" {
  description = "ARN of the security alerts schedule rule, if enabled"
  value       = try(aws_cloudwatch_event_rule.security_alerts[0].arn, null)
}

output "eventbridge_security_alerts_rule_name" {
  description = "Name of the security alerts schedule rule, if enabled"
  value       = try(aws_cloudwatch_event_rule.security_alerts[0].name, null)
}
