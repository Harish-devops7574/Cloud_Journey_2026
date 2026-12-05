# Architecture Brief: Users API with Cognito Authentication

**Last Updated:** 2026-12-05
**Validation:** Complete ✅
**Source of truth:** `versions.tf`, `variables.tf`, `dynamodb.tf`, `lambda.tf`, `cognito.tf`, `api.tf`, `outputs.tf` and `src/lambda_function.py` in this folder.

## Table of Contents

1. [Overview](#1-overview)
2. [Problem Definitions and Business Context](#2-problem-definitions-and-business-context)
3. [C4 System Context Diagram](#3-c4-system-context-diagram)
4. [System Overview](#4-system-overview)
5. [Authentication and Authorization Layer](#5-authentication-and-authorization-layer)
6. [Technology Stack](#6-technology-stack)
7. [System Data Models](#7-system-data-models)
8. [API Endpoints](#8-api-endpoints)
9. [Deployment Architecture](#9-deployment-architecture)
10. [Round 1 Validation Findings](#10-round-1-validation-findings)
11. [Round 2 Validation Findings](#11-round-2-validation-findings)
12. [Round 3 Validation Findings](#12-round-3-validation-findings)
13. [Validation Summary](#13-validation-summary)

---

## 1. Overview

The Users API is a serverless REST service for user management: create, read, update, delete and list. Clients call Amazon API Gateway over HTTPS. Each call needs an API key, for throttling, and a JSON Web Token issued by Amazon Cognito, for user authentication. API Gateway verifies the token and then invokes a Python AWS Lambda function that stores data in Amazon DynamoDB.

There are two stages, `dev` and `prod`. Each has its own Lambda alias, DynamoDB table and throttle limits. Both stages share one Cognito user pool.

All resources are defined in Terraform. Resource names end in `-tf` so they don't collide with the earlier Console-built version.

## 2. Problem Definitions and Business Context

### Problem Statement

- Anyone with the API key could call the API. The key is a throttling identifier, not proof of who the caller is.
- Teams need sign-up, login, email verification and optional MFA without building them.
- The backend must not run for unauthenticated requests.
- Dev and prod data must stay separate.
- The setup must be reproducible as code.

### Primary Users and Use Cases

| User | Use case |
|---|---|
| End user | Signs up and logs in through the Cognito hosted UI, then uses the app |
| API client or front end | Calls the CRUD endpoints with an API key and the user's ID token |
| Developer | Deploys the stack with Terraform and tests in `dev` before `prod` |
| Operator | Reviews throttling, quotas and logs |

### Non-Functional Requirements

| Area | Requirement as implemented |
|---|---|
| Availability | Regional API Gateway, Lambda, DynamoDB and Cognito, all managed. Single region |
| Performance | Lambda 128 MB with a 10 s timeout. The account Lambda concurrency limit, about 10 on a new account, is the practical ceiling |
| Security | Cognito JWT authorizer, API key required, least-privilege Lambda role, DynamoDB encryption, password policy of 12+ characters, optional TOTP MFA |
| Scalability | Stage throttle 50 rps and 100 burst. Usage plan 20 rps, 40 burst, 1000 requests a month |
| Recoverability | DynamoDB point-in-time recovery. Deletion protection on the prod table |
| Observability | Lambda logs in CloudWatch for 14 days. Stage metrics enabled |

### Integration Points

Only integrations present in the code are listed.

| System | Protocol | Purpose |
|---|---|---|
| Amazon Cognito user pool | HTTPS, JWT verification by API Gateway | Sign-up, login, token issue and verification |
| Amazon Cognito hosted UI | HTTPS, OAuth 2.0 authorization code flow | Login and registration pages |
| Amazon DynamoDB | HTTPS, boto3 | User storage |
| Amazon CloudWatch Logs | AWS managed | Lambda logs |
| AWS IAM | AWS managed | Lambda role and invoke permissions |

No third-party identity providers or message queues are integrated.

## 3. C4 System Context Diagram

```mermaid
graph TD
    EndUser["👤 End User<br/>Signs up and logs in"]
    Client["💻 API Client<br/>Sends API key and ID token"]
    Dev["🧑‍💻 Developer<br/>terraform apply"]

    subgraph UsersSystem ["Users API System - AWS us-east-1"]
        Core["🔷 Users API<br/>API Gateway and Lambda"]
        Store[("🗄️ DynamoDB<br/>Users tables")]
    end

    subgraph AuthSystem ["Authentication"]
        Cognito["🔐 Cognito User Pool<br/>Hosted UI and JWT issue"]
    end

    subgraph AwsServices ["AWS Platform Services"]
        Logs["📜 CloudWatch Logs"]
        IAM["🛡️ IAM"]
    end

    EndUser -->|HTTPS OAuth 2.0 code flow| Cognito
    Client -->|HTTPS REST with Authorization header| Core
    Core -->|Verify JWT signature and expiry| Cognito
    Core -->|boto3 HTTPS| Store
    Core -->|Log stream| Logs
    Dev -->|Terraform AWS provider| IAM

    classDef user fill:#fff3e0,stroke:#ef6c00,stroke-width:2px
    classDef core fill:#e1f5fe,stroke:#0277bd,stroke-width:2px
    classDef external fill:#e8f5e8,stroke:#2e7d32,stroke-width:2px
    classDef database fill:#f3e5f5,stroke:#7b1fa2,stroke-width:2px

    class EndUser,Client,Dev user
    class Core core
    class Cognito,Logs,IAM external
    class Store database
```

## 4. System Overview

### Container Diagram

```mermaid
graph TD
    Caller["👤 Caller<br/>x-api-key and Authorization headers"]

    subgraph CognitoUnit ["Cognito users-api-tf-pool"]
        Pool["User Pool<br/>email sign-in and verification<br/>optional TOTP MFA"]
        AppClient["App Client users-api-tf-web-client<br/>code flow, no secret"]
        HostedUi["Hosted UI Domain<br/>users-api-tf-ACCOUNT"]
    end

    subgraph ApiGw ["API Gateway REST API users-api-tf - Regional"]
        UsageCtl["Usage Plan basic<br/>20 rps, 40 burst, 1000 per month"]
        Authz["Authorizer users-cognito<br/>COGNITO_USER_POOLS"]
        DevStage["Stage dev<br/>lambdaAlias dev<br/>tableName Users-dev-tf"]
        ProdStage["Stage prod<br/>lambdaAlias prod<br/>tableName Users-tf"]
        Res["Resources /users and /users/ID<br/>AWS_PROXY integration<br/>OPTIONS mock without auth"]
    end

    subgraph LambdaUnit ["Lambda users-api-tf - Python 3.12"]
        DevAlias["Alias dev<br/>points to LATEST"]
        ProdAlias["Alias prod<br/>points to published version"]
        Code["lambda_function.py<br/>lambda_handler"]
    end

    subgraph Data ["DynamoDB - on demand"]
        DevTable[("Users-dev-tf<br/>key userId")]
        ProdTable[("Users-tf<br/>key userId<br/>deletion protected")]
    end

    Logs["📜 CloudWatch Logs"]

    Caller -->|HTTPS REST| UsageCtl
    UsageCtl --> DevStage
    UsageCtl --> ProdStage
    DevStage --> Res
    ProdStage --> Res
    Res -->|Validate ID token| Authz
    Authz -->|Signing keys and issuer check| Pool
    HostedUi --> Pool
    AppClient --> Pool
    Res -->|Lambda proxy invoke dev alias| DevAlias
    Res -->|Lambda proxy invoke prod alias| ProdAlias
    DevAlias --> Code
    ProdAlias --> Code
    Code -->|boto3 table from stage variable| DevTable
    Code -->|boto3 table from stage variable| ProdTable
    Code --> Logs

    classDef auth fill:#ffe0e0,stroke:#c62828,stroke-width:2px
    classDef gateway fill:#e1f5fe,stroke:#0277bd,stroke-width:2px
    classDef compute fill:#fff2cc,stroke:#d6b656,stroke-width:2px
    classDef database fill:#f3e5f5,stroke:#7b1fa2,stroke-width:2px
    classDef external fill:#e8f5e8,stroke:#2e7d32,stroke-width:2px
    classDef user fill:#fff3e0,stroke:#ef6c00,stroke-width:2px

    class Pool,AppClient,HostedUi,Authz auth
    class UsageCtl,DevStage,ProdStage,Res gateway
    class DevAlias,ProdAlias,Code compute
    class DevTable,ProdTable database
    class Logs external
    class Caller user
```

### Component Descriptions

| Component | Defined in | Description |
|---|---|---|
| REST API and resources | `api.tf` | Regional API with `/users` and `/users/{id}`. Methods come from `local.methods` |
| Integration | `api.tf` | `AWS_PROXY` to the Lambda alias. The URI ends in `:${stageVariables.lambdaAlias}`, so one integration serves both stages |
| CORS | `api.tf` | `OPTIONS` mock methods with no key or token, and CORS headers on gateway 4XX and 5XX responses |
| Deployment | `api.tf` | A `triggers` hash covers methods, integrations, CORS and the authorizer, so changes redeploy. `create_before_destroy` |
| Stages | `api.tf` | One per entry in `var.stages`, with stage variables and `*/*` throttle settings |
| Usage plan and API key | `api.tf` | One plan covering both stages and one key |
| Authorizer | `cognito.tf` | `COGNITO_USER_POOLS`, reads the `Authorization` header, trusts only this user pool |
| User pool, app client, domain | `cognito.tf` | See section 5 |
| Lambda function and aliases | `lambda.tf` | Python 3.12. `dev` tracks `$LATEST`, `prod` is pinned to the published version. Invoke permission per alias |
| IAM role | `lambda.tf` | Basic execution role plus an inline policy for GetItem, PutItem, UpdateItem, DeleteItem and Scan on the stage tables |
| DynamoDB tables | `dynamodb.tf` | One per stage with point-in-time recovery and encryption |

### Request Flow Sequence

```mermaid
sequenceDiagram
    actor U as End User
    participant H as Cognito Hosted UI
    participant C as API Client
    participant G as API Gateway users-api-tf
    participant P as Cognito User Pool
    participant L as Lambda alias dev
    participant D as DynamoDB Users-dev-tf

    U->>H: Open login page and sign in
    H-->>U: Redirect to callback with code
    C->>H: POST oauth2 token with code and redirect_uri
    H-->>C: id_token, access_token, refresh_token
    C->>G: GET dev users with x-api-key and Authorization id_token
    G->>G: Check API key and throttle
    G->>P: Verify token signature, issuer and expiry
    alt Token missing
        G-->>C: 401
    else Token invalid or expired
        G-->>C: 403
    else Token valid
        G->>L: Invoke alias from stage variable, proxy event
        L->>D: Scan table from stage variable
        D-->>L: Items
        L-->>G: 200 with CORS headers
        G-->>C: 200 and JSON list
    end
```

## 5. Authentication and Authorization Layer

| Item | Configuration in `cognito.tf` |
|---|---|
| User pool | `users-api-tf-pool`. Email is the sign-in name. Self-registration is allowed. Email is auto-verified with a code |
| Password policy | 12 characters minimum with upper, lower, number and symbol. Temporary passwords valid for 7 days |
| MFA | Optional, authenticator app TOTP only. SMS is not configured |
| Account recovery | Verified email |
| Email sender | Cognito default sender, about 50 emails a day |
| App client | No client secret. Authorization code grant. Scopes `openid`, `email`, `profile`. Callback and logout URL `https://jwt.io` from `var.callback_urls` |
| Auth flows | SRP, refresh token, and `ALLOW_USER_PASSWORD_AUTH` for CLI testing |
| Token lifetime | ID and access tokens 1 hour, refresh token 30 days |
| Hosted UI | Domain `users-api-tf-<account-id>` under `auth.us-east-1.amazoncognito.com` |
| Authorizer | `users-cognito`, type `COGNITO_USER_POOLS`, identity source `Authorization` header |
| Protected methods | GET, POST, PUT and DELETE on `/users` and `/users/{id}`. `OPTIONS` is open |

**Responses:** a missing token returns 401. An invalid, tampered or expired token returns 403. The ID token is the credential, because no OAuth scopes are set on the methods.

**Order of checks:** the API key is checked together with the usage plan, and the token is checked by the authorizer. Both are required.

**Authorization limits:** the authorizer only proves the caller is a valid pool user. There are no groups, roles or per-user rules, so every authenticated user can read and change every record.

## 6. Technology Stack

| Layer | Technology | Version |
|---|---|---|
| IaC | Terraform | >= 1.5.0 |
| Providers | hashicorp/aws, hashicorp/archive | ~> 5.0, ~> 2.4 |
| Lambda runtime | Python | 3.12 |
| Lambda SDK | boto3 from the Lambda runtime | runtime provided |
| API | Amazon API Gateway REST API, Regional, `AWS_PROXY` | n/a |
| Identity | Amazon Cognito user pool and managed login hosted UI | n/a |
| Data | Amazon DynamoDB on-demand, key `userId` String | n/a |
| Monitoring | CloudWatch Logs, 14 days. Stage metrics | n/a |
| Region | us-east-1 default | `var.region` |

## 7. System Data Models

```mermaid
erDiagram
    COGNITO_USER {
        string sub PK "unique user ID in the token"
        string email "sign-in name, verified"
        boolean mfa_enabled
    }
    USER_ITEM {
        string userId PK "partition key, uuid4 if missing"
        string anyOtherAttribute "schemaless"
    }
    APP_CLIENT {
        string client_id
        string callback_url
    }
    STAGE {
        string name "dev or prod"
        string lambdaAlias
        string tableName
    }
    COGNITO_USER ||--o{ APP_CLIENT : "signs in through"
    STAGE ||--|| USER_ITEM : "reads and writes its table"
```

- **Two separate datasets:** Cognito holds login identities. DynamoDB holds application records. They are not linked, because the Lambda code doesn't read the token claims and `userId` isn't the Cognito `sub`.
- **Storage:** one DynamoDB item per record, no secondary indexes, no schema validation in the Terraform handler.
- **Tokens:** JWTs carry the claims `sub`, `email`, `iss`, `aud` and `exp`. They are not stored by this system.
- **Fallback table:** the handler falls back to a table named `Users` if the `tableName` stage variable is missing. That table doesn't exist in this stack, so the request would fail.

## 8. API Endpoints

Base URL: `https://<api-id>.execute-api.us-east-1.amazonaws.com/<stage>`. All CRUD calls need `x-api-key` and `Authorization: <id_token>`.

### Public: user management

| Method | Path | Success | Errors | Notes |
|---|---|---|---|---|
| GET | `/users` | 200, JSON array | 401, 403, 429 | Single unpaginated scan |
| POST | `/users` | 201, item | 400 invalid JSON | Generates `userId` if missing |
| GET | `/users/{id}` | 200, item | 404 | |
| PUT | `/users/{id}` | 200, item | 400 | Replaces the whole item and creates it if missing |
| DELETE | `/users/{id}` | 204, empty | | Idempotent |

### CORS preflight

| Method | Path | Result |
|---|---|---|
| OPTIONS | `/users`, `/users/{id}` | 200 with CORS headers. No key or token |

### Authentication (Cognito hosted UI)

| Endpoint | Purpose |
|---|---|
| `GET https://<domain>.auth.us-east-1.amazoncognito.com/login` | Hosted login and sign-up page |
| `POST https://<domain>.auth.us-east-1.amazoncognito.com/oauth2/token` | Exchange the code for tokens. Needs `client_id`, `code` and the exact `redirect_uri` |

These belong to Cognito, not to this API.

## 9. Deployment Architecture

- **Deployment unit:** one Lambda zip built by `archive_file`. No containers.
- **Stacks:** one Terraform stack covers the API, Lambda, DynamoDB and Cognito, because the authorizer attaches to methods that `api.tf` owns.
- **Promotion:** `dev` runs `$LATEST`. `prod` runs the version published at apply time.
- **Scaling:** API Gateway, DynamoDB on-demand and Cognito scale automatically. Lambda is capped by account concurrency.
- **Network:** public Regional endpoints over HTTPS. Lambda is not in a VPC.
- **State and secrets:** Terraform state holds the API key value in plain text and is git-ignored. No remote backend is configured. Tokens and codes are not stored.
- **Deploy:** `terraform init`, `plan`, `apply`. Destroy needs prod table deletion protection turned off first.
- **Resilience:** single region. No failover.

---

## 10. Round 1 Validation Findings

Gap analysis. Gaps found and fixed:

1. The Cognito layer had no dedicated section. Added section 5 with every setting in `cognito.tf`.
2. Token behavior was undocumented. Added 401 versus 403 and the ID-token-only rule.
3. The relationship between Cognito users and DynamoDB items was missing. Clarified in section 7.
4. Auth endpoints were missing from the API list. Added the hosted UI and token endpoints, marked as Cognito's.
5. The sequence diagram lacked the login and token exchange. Added.
6. Versions were generic. Pinned Terraform, provider and runtime versions.
7. Diagram syntax was checked against the prompt's rules: subgraph IDs in camelCase with bracketed names, no parentheses in node labels, no braces or line breaks in edge labels. Every `classDef` has a matching `class` line.

## 11. Round 2 Validation Findings

Adversarial review against the code:

1. **Is authentication equal to authorization?** No. Any valid pool user has full access to all records. Documented in section 5.
2. **Is self-registration safe?** `allow_admin_create_user_only = false` lets anyone sign up. Documented as a risk for a production API.
3. **`ALLOW_USER_PASSWORD_AUTH`:** it sends the password to Cognito directly and exists for CLI testing. Documented for removal.
4. **MFA:** it's optional, so users can skip it. Documented.
5. **Token status codes:** checked that a missing token gives 401 and a bad token 403, matching the observed test results.
6. **Callback `https://jwt.io`:** a testing value. Documented to replace it with the real app URL. The token call must match it exactly, which caused an `unauthorized_client` error during testing.
7. **Integration false positives:** checked each listed system against the code. There are no social identity providers and no SNS, so SMS is excluded.
8. **Authorizer scope:** one pool serves both stages, so a dev user can call prod. Documented in section 1.
9. **Prod promotion:** a code change moves `prod` in the same apply, with no approval gate.

## 12. Round 3 Validation Findings

- **Developers:** files map to components in section 4. The README covers the run steps and the token flow.
- **Product:** the problem statement is in plain language. Limits are stated: no per-user authorization, no pagination and no schema validation.
- **Operations:** deployment, scaling, concurrency cap and logs are covered. Gaps: no alarms, no access logs and no remote state.
- **Security:** auth model, token handling, password policy, MFA and the state-file risk are covered. Recommended next steps are per-user or group authorization, admin-only user creation or approval, a remote state backend, and removing `ALLOW_USER_PASSWORD_AUTH`.
- **Presentation:** a table of contents is included, terminology is consistent, no placeholders remain.

## 13. Validation Summary

| Round | Result |
|---|---|
| Round 1: gaps and completeness | 7 gaps found and fixed |
| Round 2: adversarial challenge | 9 challenges checked against the code, with corrections or documented limits |
| Round 3: stakeholder readiness | Reviewed for developers, product, operations and security |

All 3 rounds completed. Validation: Complete ✅

Limits of this validation: the brief was checked against the files and the observed `apply` and `curl` results, not by a Mermaid renderer. Preview the diagrams before sharing.
