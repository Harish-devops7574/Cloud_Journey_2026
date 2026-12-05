output "invoke_urls" {
  value = { for k, s in aws_api_gateway_stage.stage : k => "${s.invoke_url}/users" }
}

output "user_pool_id" {
  value = aws_cognito_user_pool.users.id
}

output "app_client_id" {
  value = aws_cognito_user_pool_client.web.id
}

output "hosted_ui_login_url" {
  value = "https://${aws_cognito_user_pool_domain.hosted_ui.domain}.auth.${var.region}.amazoncognito.com/login?client_id=${aws_cognito_user_pool_client.web.id}&response_type=code&scope=openid+email+profile&redirect_uri=${var.callback_urls[0]}"
}

output "token_endpoint" {
  value = "https://${aws_cognito_user_pool_domain.hosted_ui.domain}.auth.${var.region}.amazoncognito.com/oauth2/token"
}

output "api_key_id" {
  description = "Fetch the value: aws apigateway get-api-key --api-key <id> --include-value --query value --output text"
  value       = aws_api_gateway_api_key.test_client.id
}

output "api_key_value" {
  value     = aws_api_gateway_api_key.test_client.value
  sensitive = true
}
