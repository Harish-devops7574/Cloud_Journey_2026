data "aws_caller_identity" "current" {}

locals {
  # Domain prefixes are global per region, so the account ID keeps it unique.
  domain_prefix = coalesce(var.cognito_domain_prefix, "${var.name}-${data.aws_caller_identity.current.account_id}")
}

resource "aws_cognito_user_pool" "users" {
  name = "${var.name}-pool"

  username_attributes      = ["email"]
  auto_verified_attributes = ["email"] # Cognito emails a verification code on sign-up

  password_policy {
    minimum_length                   = 12
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = true
    temporary_password_validity_days = 7
  }

  # Optional TOTP only: SMS MFA needs SNS and a spending limit.
  mfa_configuration = var.mfa_configuration

  software_token_mfa_configuration {
    enabled = true
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  email_configuration {
    email_sending_account = "COGNITO_DEFAULT" # about 50 emails a day, fine for testing
  }

  admin_create_user_config {
    allow_admin_create_user_only = false # self-registration enabled
  }

  deletion_protection = var.cognito_deletion_protection
}

resource "aws_cognito_user_pool_client" "web" {
  name         = "${var.name}-web-client"
  user_pool_id = aws_cognito_user_pool.users.id

  generate_secret = false # browser/SPA client cannot keep a secret

  explicit_auth_flows = [
    "ALLOW_USER_SRP_AUTH",
    "ALLOW_USER_PASSWORD_AUTH", # for CLI testing, remove for production
    "ALLOW_REFRESH_TOKEN_AUTH",
  ]

  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "email", "profile"]
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = var.callback_urls
  logout_urls                          = var.callback_urls

  prevent_user_existence_errors = "ENABLED"

  access_token_validity  = 1
  id_token_validity      = 1
  refresh_token_validity = 30
  token_validity_units {
    access_token  = "hours"
    id_token      = "hours"
    refresh_token = "days"
  }
}

resource "aws_cognito_user_pool_domain" "hosted_ui" {
  domain       = local.domain_prefix
  user_pool_id = aws_cognito_user_pool.users.id
}

resource "aws_api_gateway_authorizer" "cognito" {
  name            = "users-cognito"
  rest_api_id     = aws_api_gateway_rest_api.users.id
  type            = "COGNITO_USER_POOLS"
  provider_arns   = [aws_cognito_user_pool.users.arn]
  identity_source = "method.request.header.Authorization"
}
