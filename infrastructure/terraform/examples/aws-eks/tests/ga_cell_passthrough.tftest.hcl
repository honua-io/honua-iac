# The aws-eks root is the release harness's EKS cell entrypoint. These runs pass
# the inputs the harness passes to the ECS/Lambda roots, by the same names, and
# assert they reach the module and come back out as the handoff outputs the
# chart and harness read. Offline: every provider is mocked.

mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["us-east-1a", "us-east-1b", "us-east-1c"]
    }
  }

  mock_data "aws_partition" {
    defaults = {
      dns_suffix         = "amazonaws.com"
      id                 = "aws"
      partition          = "aws"
      reverse_dns_prefix = "com.amazonaws"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:user/terraform-test"
      user_id    = "AIDATEST"
    }
  }

  mock_data "aws_region" {
    defaults = {
      id     = "us-east-1"
      name   = "us-east-1"
      region = "us-east-1"
    }
  }

  mock_data "aws_iam_session_context" {
    defaults = {
      issuer_arn = "arn:aws:iam::123456789012:role/honua-release-cicd"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json          = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
      minified_json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

mock_provider "tls" {}
mock_provider "time" {}
mock_provider "cloudinit" {}
mock_provider "null" {}
mock_provider "random" {}

# The harness's base inputs (e2e/targets/aws_eks.py _tf_vars).
variables {
  managed_key_custody = {
    key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000001"
    connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
  }
  region                                   = "us-east-1"
  name_prefix                              = "honuaeksr123456"
  environment                              = "it"
  cluster_endpoint_public_access           = true
  cluster_endpoint_public_access_cidrs     = ["203.0.113.10/32"]
  enable_cluster_creator_admin_permissions = true
  cluster_secret_encryption_enabled        = false

  # The harness passes it on every cell (HONUA_AWS_AUDIT_CHAIN_KEY_SECRET_ARN);
  # without it a real plan only warns, but a test run counts the check as failed.
  audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-release/cert/audit-chain-key-RLtpME"
}

run "postgresql_harness_inputs_plan" {
  command = plan

  assert {
    condition     = output.workload_identity_mode == "pod_identity" && output.database_managed
    error_message = "Release harness inputs must plan with Pod Identity and a managed PostgreSQL database."
  }
}

run "postgresql_cell_handoff" {
  command = plan

  variables {
    honua_admin_password        = "Honua-Cert-Admin-Aa1!xxxxxxxxxxxxxxxx"
    enable_postgis              = true
    db_publicly_accessible      = true
    db_additional_ingress_cidrs = ["203.0.113.10/32"]
    rds_deletion_protection     = false
    kubernetes_namespace        = "honua-cert"
    gp_job_image                = "ghcr.io/honua-io/honua-server@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    operations_policy_rules = [
      { operation_id = "*", role = "scoped-admin-key", decision = "Allow", reason = "Release cell: scoped admin keys run typed operations" },
      { operation_id = "*", role = "admin", decision = "Allow", reason = "Release cell: bootstrap and full admins run typed operations" },
    ]
    cors_allowed_origins = ["http://127.0.0.1:18099"]
    domain_name          = "run-aws-eks-postgresql.cert.demo.example.com"
    route53_zone_id      = "Z0123456789ABCDEFGHIJ"
  }

  assert {
    condition     = output.postgis_enabled && output.honua_server_environment["Operations__SecretChannel__AwsKmsKeyArn"] == var.managed_key_custody.key_ring_key_arn
    error_message = "PostGIS and the key ring must reach the module."
  }

  assert {
    condition = (
      output.honua_server_environment["Operations__SecretChannel__AwsKmsConnectionKeyArn"] == var.managed_key_custody.connection_key_arn &&
      output.honua_server_environment["AuditLog__ChainVerification__Key"] == "aws:secretsmanager:arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-release/cert/audit-chain-key-RLtpME" &&
      output.honua_server_environment["Operations__Policy__Rules__1__Role"] == "admin" &&
      output.honua_server_environment["ControlPlane__Kubernetes__DefaultNamespace"] == "honua-cert" &&
      output.honua_server_environment["ControlPlane__Kubernetes__DefaultImage"] == "ghcr.io/honua-io/honua-server@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    )
    error_message = "The server environment must carry the cell's references, rules and GP defaults."
  }

  assert {
    condition = (
      output.chart_config_env["Cors__AllowedOrigins__0"] == "http://127.0.0.1:18099" &&
      output.chart_config_env["Operations__Policy__Rules__0__Role"] == "scoped-admin-key" &&
      output.chart_config_env["ControlPlane__Kubernetes__DefaultServiceAccount"] == "honua-gp-job" &&
      output.chart_managed_keys.provider == "AwsKms" &&
      output.chart_managed_keys.aws.keyRingKeyArn == var.managed_key_custody.key_ring_key_arn &&
      output.chart_managed_keys.aws.connectionKeyArn == var.managed_key_custody.connection_key_arn &&
      !contains(keys(output.chart_config_env), "Operations__SecretChannel__KeyRingProvider") &&
      !contains(keys(output.chart_config_env), "Operations__SecretChannel__AwsKmsKeyArn") &&
      !contains(keys(output.chart_config_env), "Operations__SecretChannel__AwsKmsConnectionKeyArn") &&
      !contains(keys(output.chart_config_env), "ConnectionStrings__DefaultConnection") &&
      !contains(keys(output.chart_config_env), "HONUA_ADMIN_PASSWORD") &&
      !contains(keys(output.chart_config_env), "Security__ConnectionEncryption__MasterKey") &&
      !contains(keys(output.chart_config_env), "ConnectionStrings__redis")
    )
    error_message = "chart_config_env must carry the non-credential settings and none of the Secret's credentials."
  }

  assert {
    condition     = output.kubernetes_namespace == "honua-cert" && output.gp_job_namespace == "honua-cert" && output.gp_job_service_account_name == "honua-gp-job"
    error_message = "The GP job namespace defaults to the release namespace."
  }

  assert {
    condition     = output.domain_name == "run-aws-eks-postgresql.cert.demo.example.com" && !output.domain_record_managed && length(output.ingress_service_annotations) == 3
    error_message = "The first apply issues the certificate and hands the chart its TLS annotations."
  }
}

run "postgresql_cell_second_apply_with_load_balancer" {
  command = plan

  variables {
    enable_redis                   = false
    domain_name                    = "run-aws-eks-postgresql.cert.demo.example.com"
    route53_zone_id                = "Z0123456789ABCDEFGHIJ"
    ingress_load_balancer_hostname = "a1b2c3-123456789.us-east-1.elb.amazonaws.com"
  }

  assert {
    condition     = !contains(keys(output.honua_server_environment), "ConnectionStrings__redis")
    error_message = "An explicit retired false flag leaves the PostgreSQL environment unchanged."
  }

  assert {
    condition     = output.domain_record_managed && output.honua_url == "https://run-aws-eks-postgresql.cert.demo.example.com"
    error_message = "The second apply points the cell domain at the chart's load balancer."
  }
}

run "rejects_redis_for_fresh_example" {
  command = plan

  variables {
    enable_redis = true
  }

  expect_failures = [var.enable_redis]
}

run "rejects_retired_redis_node_type" {
  command = plan

  variables {
    redis_node_type = "cache.t3.micro"
  }

  expect_failures = [var.redis_node_type]
}

run "bedrock_opus_reaches_the_server_environment" {
  command = plan

  variables {
    enable_bedrock_ai = true
    bedrock_ai_region = "us-east-1"
    bedrock_ai_model  = "us.anthropic.claude-opus-5-5"
  }

  assert {
    condition     = output.chart_config_env["StudioAiProxy__Disclosure__Approvals__0__Model"] == "us.anthropic.claude-opus-5-5" && output.chart_config_env["StudioAiProxy__Providers__bedrock__Region"] == "us-east-1" && output.honua_server_environment["WorkflowGeneration__Providers__bedrock__Model"] == "us.anthropic.claude-opus-5-5"
    error_message = "The example root must pass Opus 5.5 and its region through to the server environment."
  }
}

run "standalone_gdal_hands_pinned_image_and_database_secret_to_chart" {
  command = plan

  variables {
    gp_job_runtime_profile = "gdal"
    gp_job_image           = "ghcr.io/honua-io/honua-worker-gdal@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    gp_job_database_secret_ref = {
      name = "gdal-database"
      key  = "connection-string"
    }
  }

  assert {
    condition = (
      output.chart_gp_job_values.workload.runtimeProfile == "native" &&
      output.chart_gp_job_values.image.repository == "ghcr.io/honua-io/honua-worker-gdal" &&
      output.chart_gp_job_values.image.digest == "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" &&
      output.chart_gp_job_values.databaseSecretRef.name == var.gp_job_database_secret_ref.name &&
      output.chart_gp_job_values.databaseSecretRef.key == var.gp_job_database_secret_ref.key &&
      output.gp_job_image == var.gp_job_image
    )
    error_message = "The EKS root must pass the native runtime, pinned image and externally populated database Secret to the chart."
  }
}

run "pqc_ingress_tls_policy_and_transcript_signing_passthrough" {
  command = plan

  variables {
    domain_name        = "run-aws-eks-pqc.cert.demo.example.com"
    route53_zone_id    = "Z0123456789ABCDEFGHIJ"
    ingress_tls_policy = "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"
    transcript_signing = {
      key_id  = "approved-model-key"
      key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000007"
    }
  }

  assert {
    condition = (
      length(output.ingress_service_annotations) == 4 &&
      output.ingress_service_annotations["service.beta.kubernetes.io/aws-load-balancer-ssl-negotiation-policy"] == "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09" &&
      output.chart_transcript_signing.keyId == "approved-model-key" &&
      output.chart_transcript_signing.keyArn == var.transcript_signing.key_arn &&
      output.transcript_signing_environment_rendered["StudioAiProxy__TranscriptSigning__KeyId"] == "approved-model-key" &&
      output.transcript_signing_environment_rendered["StudioAiProxy__TranscriptSigning__KeyArn"] == var.transcript_signing.key_arn &&
      output.honua_server_environment["StudioAiProxy__TranscriptSigning__KeyArn"] == var.transcript_signing.key_arn &&
      !contains(keys(output.chart_config_env), "StudioAiProxy__TranscriptSigning__KeyArn")
    )
    error_message = "The EKS root must pass ingress_tls_policy and transcript_signing through to module outputs without duplicating into chart_config_env."
  }
}
