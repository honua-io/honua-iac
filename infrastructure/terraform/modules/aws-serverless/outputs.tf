output "environment" {
  value = var.environment
}

output "aws_region" {
  value = data.aws_region.current.name
}

output "api_endpoint" {
  value = aws_apigatewayv2_api.this.api_endpoint
}

output "lambda_function_name" {
  value = aws_lambda_function.this.function_name
}

output "lambda_function_arn" {
  value = aws_lambda_function.this.arn
}

output "lambda_function_version" {
  value = aws_lambda_function.this.version
}

output "lambda_alias_name" {
  value = aws_lambda_alias.live.name
}

output "lambda_alias_arn" {
  value = aws_lambda_alias.live.arn
}

output "lambda_alias_invoke_arn" {
  value = aws_lambda_alias.live.invoke_arn
}

output "lambda_alias_function_version" {
  value = aws_lambda_alias.live.function_version
}

output "runtime_settings_retention_entry" {
  description = "Credential-free canonical settings document to copy into retained_runtime_settings_documents before a subsequent changed deployment. Retain while any published Lambda version references it."
  value = {
    hash      = local.runtime_settings_hash
    document  = local.runtime_settings_json
    secretArn = aws_secretsmanager_secret.runtime_settings[local.runtime_settings_hash].arn
    versionId = aws_secretsmanager_secret_version.runtime_settings[local.runtime_settings_hash].version_id
  }
}

output "control_plane_target_kind" {
  value = "AwsLambda"
}

output "control_plane_backend_name" {
  value = "honua-gitops-aws-lambda"
}

output "control_plane_target_id" {
  value = local.lambda_target_id
}

output "control_plane_target_name" {
  value = aws_lambda_function.this.function_name
}

output "control_plane_target_resource_id" {
  value = aws_lambda_alias.live.arn
}

output "control_plane_telemetry_policy" {
  value = "honua-http"
}

output "control_plane_current_revision" {
  value = aws_lambda_alias.live.function_version
}

output "control_plane_desired_revision" {
  value = aws_lambda_function.this.version
}

# --- Network outputs (additive) -------------------------------------------
# Exposed so example roots can attach VPC endpoints (e.g. Secrets Manager
# interface endpoint, S3 gateway endpoint) and in-VPC helper resources without
# re-deriving the module's network layout.

output "vpc_id" {
  description = "ID of the VPC the stack runs in (created or existing)."
  value       = local.vpc_id
}

output "vpc_cidr_block" {
  description = "CIDR block of the VPC the stack runs in."
  value       = local.vpc_cidr_block
}

output "private_subnet_ids" {
  description = "Private subnet IDs used by the Lambda function (and RDS unless db_publicly_accessible)."
  value       = local.private_subnets
}

output "public_subnet_ids" {
  description = "Public subnet IDs of the module-managed VPC. Empty when reusing an existing VPC."
  value       = local.use_existing_vpc ? [] : module.vpc[0].public_subnets
}

output "private_route_table_ids" {
  description = "Private route table IDs of the module-managed VPC. Empty when reusing an existing VPC (attach gateway endpoints to your own route tables in that case)."
  value       = local.use_existing_vpc ? [] : module.vpc[0].private_route_table_ids
}

output "db_connection_secret_arn" {
  description = "ARN of the Secrets Manager secret holding the database connection string."
  value       = aws_secretsmanager_secret.connection_string.arn
}

output "admin_password_secret_arn" {
  description = "Secrets Manager ARN for the admin password."
  value       = aws_secretsmanager_secret.admin_password.arn
}

output "master_key_secret_arn" {
  description = "Secrets Manager ARN for the connection-encryption master key (resolved by the Lambda at startup)."
  value       = aws_secretsmanager_secret.master_key.arn
}

output "lambda_security_group_id" {
  description = "Security group ID attached to the Honua Lambda function."
  value       = aws_security_group.lambda.id
}

output "db_endpoint" {
  value     = local.db_endpoint
  sensitive = true
}

output "db_connection_string" {
  value     = local.db_connection_string
  sensitive = true
}

output "redis_connection_string" {
  value     = local.redis_connection
  sensitive = true
}

output "audit_chain_key_secret_arn" {
  description = "Operator-owned audit hash-chain key secret the functions and GP jobs reference; null when unset."
  value       = var.audit_chain_key_secret_arn != "" ? var.audit_chain_key_secret_arn : null
}

locals {
  # The Redis connection value is sensitive; its presence and the secret ARN
  # may be included in an operator contract.
  operation_key_ring_certificate_secret_arn = nonsensitive(local.redis_enabled) && var.operation_key_ring_certificate_secret_arn != "" ? var.operation_key_ring_certificate_secret_arn : null
  redis_connection_secret_arn               = local.redis_connection != "" ? aws_secretsmanager_secret.redis_connection[0].arn : null
}

output "operation_key_ring_certificate_secret_arn" {
  description = "Operator-owned key-ring certificate secret the Lambda references while Redis is configured; null when Redis is off."
  value       = local.operation_key_ring_certificate_secret_arn
}

output "redis_connection_secret_arn" {
  value     = local.redis_connection_secret_arn
  sensitive = true
}

output "licensing_mode" {
  description = "The licensing deployment mode declared to the server as Licensing__Mode. \"Disabled\" is the 2026.1 contract (no license, no metering, all entitlements active); \"Enabled\" loads and validates a license."
  value       = local.licensing_mode
}

output "pro_license_enabled" {
  description = "Whether the server is configured to load a signed Pro license from Secrets Manager."
  value       = local.pro_license_enabled
}

output "pro_license_secret_arn" {
  description = "ARN of the Secrets Manager secret holding the signed Pro license envelope (null when enable_pro_license is false). This is the secret the Lambda resolves at startup, whether the module created it or adopted it via pro_license_secret_arn."
  value       = local.pro_license_effective_secret_arn
}

output "pro_license_trusted_keys_secret_arn" {
  description = "The operator-managed license trust map secret ARN, or null if inline trust is used or licensing is disabled."
  value       = local.pro_license_trusted_keys_secret_arn
}

# nonsensitive() is required and provably safe here. The value derives from
# var.pro_license_content (sensitive), so Terraform conservatively taints it — but
# the only operation applied is `!= ""`, so this carries exactly one bit: whether an
# envelope was supplied to Terraform at all. It reveals nothing about the envelope
# itself. Marking the output sensitive instead would redact a plain boolean and make
# it useless to callers, which is the opposite of the point: this output exists so an
# operator can assert at a glance that Terraform is NOT touching the license value.
output "pro_license_secret_managed_by_terraform" {
  description = "Whether Terraform manages the license secret's VALUE. False when the envelope is staged out-of-band (pro_license_secret_arn set, or pro_license_content empty) — in that mode an apply never reads or rewrites the envelope."
  value       = nonsensitive(local.pro_license_manage_version)
}

# --- Serverless observability outputs --------------------------------------

output "dashboard_name" {
  description = "Name of the CloudWatch serverless dashboard (null when enable_dashboard is false)."
  value       = var.enable_dashboard ? aws_cloudwatch_dashboard.serverless[0].dashboard_name : null
}

output "dashboard_url" {
  description = "Console URL for the CloudWatch serverless dashboard (null when enable_dashboard is false)."
  value       = var.enable_dashboard ? "https://${data.aws_region.current.name}.console.aws.amazon.com/cloudwatch/home?region=${data.aws_region.current.name}#dashboards:name=${aws_cloudwatch_dashboard.serverless[0].dashboard_name}" : null
}

output "xray_tracing_enabled" {
  description = "Whether X-Ray active tracing is enabled on the Lambda function."
  value       = var.enable_xray_tracing
}

# --- Amazon Location geocoding outputs (honua-server#2948) -----------------

output "amazon_location_geocoding_enabled" {
  description = "Whether the Amazon Location place index and Lambda IAM grant were provisioned."
  value       = local.amazon_location_geocoding_enabled
}

output "amazon_location_place_index_name" {
  description = "Name of the Amazon Location place index (null when disabled). The caller uses this to name/tag a matching VPC interface endpoint for com.amazonaws.<region>.geo if the Lambda has no general internet egress."
  value       = local.amazon_location_geocoding_enabled ? local.amazon_location_place_index_name : null
}

output "amazon_location_place_index_arn" {
  description = "ARN of the Amazon Location place index (null when disabled)."
  value       = local.amazon_location_place_index_arn
}

# --- GP on AWS Batch (Fargate Spot) outputs --------------------------------
# The durable GP substrate's runtime contract (v1). Consumers (the honua-devops
# agent / the server) read these ARNs as OPAQUE runtime config — they couple to
# the exported ARNs, NOT to terraform variable names. Null when enable_gp_batch
# is false.

output "gp_batch_enabled" {
  description = "Whether the GP-on-Batch backend was provisioned."
  value       = local.gp_batch_enabled
}

output "gp_job_queue_arn" {
  description = "ARN of the GP Fargate Spot Batch job queue (batch.job_queue_arn)."
  value       = local.gp_batch_enabled ? aws_batch_job_queue.gp[0].arn : null
}

output "gp_job_definition_arns" {
  description = "Map of GP job-definition size tier => ARN ({ s, m, l, xl }); tiers differ only by ephemeral storage. The server selects a tier per job and applies vCPU/memory/timeout/retry as SubmitJob overrides."
  value       = local.gp_batch_enabled ? { for tier, jd in aws_batch_job_definition.gp : tier => jd.arn } : null
}

output "gp_compute_environment_arn" {
  description = "ARN of the GP Fargate Spot Batch compute environment."
  value       = local.gp_batch_enabled ? aws_batch_compute_environment.gp[0].arn : null
}

output "gp_batch_image" {
  description = "Effective image the GP job definitions run (gp_batch_image, or the Lambda image when that is empty); null when enable_gp_batch is false."
  value       = local.gp_batch_enabled ? local.gp_batch_image : null
}

output "gp_batch_cpu_architecture" {
  description = "Fargate CPU architecture of the GP job definitions; null when enable_gp_batch is false."
  value       = local.gp_batch_enabled ? var.gp_batch_cpu_architecture : null
}

output "gp_job_queue_name" {
  description = "Name of the GP Fargate Spot Batch job queue (null when enable_gp_batch is false)."
  value       = local.gp_batch_enabled ? aws_batch_job_queue.gp[0].name : null
}

output "gp_job_definition_names" {
  description = "Map of GP job-definition size tier => job-definition name ({ s, m, l, xl }); null when enable_gp_batch is false."
  value       = local.gp_batch_enabled ? { for tier, jd in aws_batch_job_definition.gp : tier => jd.name } : null
}

output "gp_compute_environment_name" {
  description = "Name of the GP Fargate Spot Batch compute environment (null when enable_gp_batch is false)."
  value       = local.gp_batch_enabled ? aws_batch_compute_environment.gp[0].name : null
}

output "gp_job_role_arn" {
  description = "ARN of the IAM role the running GP container assumes (task/job role)."
  value       = local.gp_batch_enabled ? aws_iam_role.batch_job[0].arn : null
}

output "gp_execution_role_arn" {
  description = "ARN of the Fargate task execution role the GP job definitions use (ECR pull + log writes)."
  value       = local.gp_batch_enabled ? aws_iam_role.batch_execution[0].arn : null
}

output "gp_worker_gdal_repository_url" {
  description = "Push/pull URL of the dedicated worker-gdal ECR repository (null unless create_worker_gdal_repo)."
  value       = var.create_worker_gdal_repo ? aws_ecr_repository.worker_gdal[0].repository_url : null
}

output "gp_batch_workload_id" {
  description = "ControlPlane:ExecutionWorkloads WorkloadId the server uses to select the Batch backend."
  value       = local.gp_batch_enabled ? var.gp_batch_workload_id : null
}

output "gp_batch_control_plane_backend_name" {
  description = "Backend name the reconciler matches to dispatch to the AWS Batch adapter."
  value       = local.gp_batch_enabled ? "honua-aws-batch" : null
}

output "worker_gdal_repository_arn" {
  description = "ARN of the dedicated worker-gdal ECR repository (null unless create_worker_gdal_repo)."
  value       = var.create_worker_gdal_repo ? aws_ecr_repository.worker_gdal[0].arn : null
}

# --- Custom-code egress isolation (two-phase) ---------------------------------
# Null unless enable_customcode_egress_isolation. The orchestrator routes the
# restore job to the provisioning queue/job-def and the user-code job to the
# execution queue (under the locked-down SG).

output "customcode_egress_isolation_enabled" {
  description = "True when the two-phase custom-code GP egress-isolation model is provisioned."
  value       = local.egress_isolation_enabled
}

output "customcode_provisioning_job_queue_arn" {
  description = "Batch job queue ARN for the PROVISIONING (dependency-restore) phase (null unless egress isolation enabled)."
  value       = local.egress_isolation_enabled ? aws_batch_job_queue.gp_provisioning[0].arn : null
}

output "customcode_execution_job_queue_arn" {
  description = "Batch job queue ARN for the EXECUTION (locked-down user-code) phase (null unless egress isolation enabled)."
  value       = local.egress_isolation_enabled ? aws_batch_job_queue.gp_execution[0].arn : null
}

output "customcode_provisioning_job_definition_arns" {
  description = "Per-tier PROVISIONING job-definition ARNs (null unless egress isolation enabled)."
  value       = local.egress_isolation_enabled ? { for tier, jd in aws_batch_job_definition.gp_provisioning : tier => jd.arn } : null
}

output "customcode_codeartifact_domain_arn" {
  description = "CodeArtifact domain ARN backing the custom-code pull-through cache (null unless egress isolation enabled)."
  value       = local.egress_isolation_enabled ? aws_codeartifact_domain.customcode[0].arn : null
}

output "customcode_codeartifact_pypi_repository_arn" {
  description = "CodeArtifact PyPI pull-through repository ARN (null unless egress isolation enabled)."
  value       = local.egress_isolation_enabled ? aws_codeartifact_repository.pypi[0].arn : null
}

output "customcode_codeartifact_nuget_repository_arn" {
  description = "CodeArtifact NuGet pull-through repository ARN (null unless egress isolation enabled)."
  value       = local.egress_isolation_enabled ? aws_codeartifact_repository.nuget[0].arn : null
}

# --- Custom-code (untrusted) AWS Batch outputs -----------------------------
# The cross-repo contract the server consumes for custom-code jobs. The server
# reads the Batch substrate as opaque ARNs via batch.job_queue_arn /
# batch.job_definition_arn (AwsBatchComputeBackend). The runtime selector
# (customcode.runtime = python | dotnet — honua-server CustomCodeJobContract,
# #2196) chooses ONLY the image, which is baked into the per-runtime job-def
# family here; the server resolves {runtime}.{tier} to a single job-def ARN from
# the keyed map below and submits against it with the scoped runtime env
# (HONUA_JOB_TOKEN, customcode.output_prefix, ...) as overrides. Both runtime
# families share the SAME queue, credential-free posture, and hardening. Null when
# enable_customcode_batch is false.

output "customcode_batch_enabled" {
  description = "Whether the hardened custom-code Batch substrate was provisioned."
  value       = local.customcode_batch_enabled
}

output "customcode_job_queue_arn" {
  description = "ARN of the custom-code Fargate Spot Batch job queue (separate from the GP queue; batch.job_queue_arn for custom-code jobs)."
  value       = local.customcode_batch_enabled ? aws_batch_job_queue.customcode[0].arn : null
}

output "customcode_job_definition_arns" {
  description = "Map of custom-code job-definition '{runtime}.{tier}' => ARN (python.s, python.m, ..., dotnet.s, ..., dotnet.xl). Tiers differ only by ephemeral storage; runtimes differ only by image (same hardened role/SG/queue). The server resolves customcode.runtime + the selected size tier to one ARN and applies vCPU/memory/timeout/retry + scoped runtime env as SubmitJob overrides."
  value       = local.customcode_batch_enabled ? { for key, jd in aws_batch_job_definition.customcode : key => jd.arn } : null
}

output "customcode_runtimes" {
  description = "The custom-code runtimes a job-def family was provisioned for ({runtime} keys in customcode_job_definition_arns). Matches the server's CustomCodeJobContract.SupportedRuntimes."
  value       = local.customcode_batch_enabled ? local.customcode_runtimes : null
}

output "customcode_compute_environment_arn" {
  description = "ARN of the custom-code Fargate Spot Batch compute environment."
  value       = local.customcode_batch_enabled ? aws_batch_compute_environment.customcode[0].arn : null
}

output "customcode_task_role_arn" {
  description = "Deprecated compatibility output; always null. Custom-code tasks have no IAM role and use the job-scoped artifact broker."
  value       = null
}

output "customcode_execution_role_arn" {
  description = "ARN of the custom-code Fargate task execution role (ECR pull + log writes only)."
  value       = local.customcode_batch_enabled ? aws_iam_role.customcode_execution[0].arn : null
}

output "customcode_python_repository_url" {
  description = "Push/pull URL of the dedicated worker-customcode-python ECR repository (null unless create_worker_customcode_repo)."
  value       = var.create_worker_customcode_repo ? aws_ecr_repository.worker_customcode[0].repository_url : null
}

output "customcode_python_repository_arn" {
  description = "ARN of the dedicated worker-customcode-python ECR repository (null unless create_worker_customcode_repo)."
  value       = var.create_worker_customcode_repo ? aws_ecr_repository.worker_customcode[0].arn : null
}

# --- Control-plane event triggers (TriggerMode=Event) outputs --------------
# Null when enable_control_plane_events is false.

output "control_plane_events_enabled" {
  description = "Whether the event-driven control-plane reconcile path was provisioned."
  value       = local.control_plane_events_enabled
}

output "control_plane_reconcile_function_name" {
  description = "Name of the reconcile Lambda (EventBridge Batch-state-change target, HONUA_CONTROL_PLANE_LAMBDA_HANDLER=batch-event)."
  value       = local.control_plane_events_enabled ? aws_lambda_function.control_plane_reconcile[0].function_name : null
}

output "control_plane_reconcile_function_arn" {
  description = "ARN of the reconcile Lambda."
  value       = local.control_plane_events_enabled ? aws_lambda_function.control_plane_reconcile[0].arn : null
}

output "control_plane_backstop_function_name" {
  description = "Name of the backstop Lambda (EventBridge Scheduler rate(2 minutes) target, HONUA_CONTROL_PLANE_LAMBDA_HANDLER=backstop)."
  value       = local.control_plane_events_enabled ? aws_lambda_function.control_plane_backstop[0].function_name : null
}

output "control_plane_backstop_function_arn" {
  description = "ARN of the backstop Lambda."
  value       = local.control_plane_events_enabled ? aws_lambda_function.control_plane_backstop[0].arn : null
}

output "control_plane_batch_event_rule_arn" {
  description = "ARN of the EventBridge rule matching Batch job state changes (drives the reconcile Lambda)."
  value       = local.control_plane_events_enabled ? aws_cloudwatch_event_rule.control_plane_batch_state_change[0].arn : null
}

output "worker_etl_repository_url" {
  description = "Push/pull URL of the dedicated honua-worker-etl ECR repository (null unless create_worker_etl_repo)."
  value       = var.create_worker_etl_repo ? aws_ecr_repository.worker_etl[0].repository_url : null
}

output "worker_etl_repository_arn" {
  description = "ARN of the dedicated honua-worker-etl ECR repository (null unless create_worker_etl_repo)."
  value       = var.create_worker_etl_repo ? aws_ecr_repository.worker_etl[0].arn : null
}

output "control_plane_tick_function_name" {
  description = "Name of the Phase 3 scheduled-tick Lambda (EventBridge Scheduler target for the PERIODIC ticks, HONUA_CONTROL_PLANE_LAMBDA_HANDLER=scheduled-tick). Null when control-plane events are disabled."
  value       = local.control_plane_events_enabled ? aws_lambda_function.control_plane_tick[0].function_name : null
}

output "control_plane_tick_function_arn" {
  description = "ARN of the Phase 3 scheduled-tick Lambda. Null when control-plane events are disabled."
  value       = local.control_plane_events_enabled ? aws_lambda_function.control_plane_tick[0].arn : null
}

output "control_plane_scheduler_group_name" {
  description = "Name of the EventBridge Scheduler group holding the control-plane backstop + per-kind tick schedules. Null when control-plane events are disabled."
  value       = local.control_plane_events_enabled ? aws_scheduler_schedule_group.control_plane[0].name : null
}

output "control_plane_scheduled_tick_schedule_arns" {
  description = "Map of tick kind -> EventBridge Scheduler schedule ARN for the Phase 3 PERIODIC control-plane ticks. Empty when control-plane events are disabled."
  value       = { for kind, schedule in aws_scheduler_schedule.control_plane_tick : kind => schedule.arn }
}

output "customcode_dotnet_repository_url" {
  description = "Push/pull URL of the dedicated worker-customcode-dotnet ECR repository — where the customcode.runtime=dotnet worker image (honua-server #2196) is pushed (null unless create_worker_customcode_dotnet_repo)."
  value       = var.create_worker_customcode_dotnet_repo ? aws_ecr_repository.worker_customcode_dotnet[0].repository_url : null
}

output "customcode_dotnet_repository_arn" {
  description = "ARN of the dedicated worker-customcode-dotnet ECR repository (null unless create_worker_customcode_dotnet_repo)."
  value       = var.create_worker_customcode_dotnet_repo ? aws_ecr_repository.worker_customcode_dotnet[0].arn : null
}

output "lambda_architectures" {
  description = "Instruction-set architectures of the Honua Lambda function."
  value       = aws_lambda_function.this.architectures
}

output "operations_policy_environment" {
  description = "The Operations__Policy__Rules__<n>__<Field> environment entries rendered from operations_policy_rules on every Honua server process. Empty when no rules are set."
  value       = local.operations_policy_environment
}

output "studio_end_user_authorization_enabled" {
  description = "Whether the server environment carries Studio__EndUserAuthorization__Enabled=true, admitting authenticated non-admins to the Studio authoring API."
  value       = length(local.studio_end_user_authorization_environment) > 0
}

output "import_background_job_threshold_bytes_rendered" {
  description = "Import__Limits__BackgroundJobThresholdBytes as rendered into each server process environment: api (the API Lambda), control_plane (the control-plane event functions, when enabled; always null since they serve no uploads and carry no HTTP-only settings) and gp_batch (the GP Batch job definitions, when enabled). Null where the key is not set (import_background_job_threshold_bytes null and nothing in additional_env)."
  value = {
    api           = nonsensitive(sensitive(lookup(local.lambda_environment, "Import__Limits__BackgroundJobThresholdBytes", null)))
    control_plane = local.control_plane_events_enabled ? nonsensitive(sensitive(lookup(local.control_plane_events_base_environment, "Import__Limits__BackgroundJobThresholdBytes", null))) : null
    gp_batch      = local.gp_batch_enabled ? lookup(local.db_pool_environment.gp_batch, "Import__Limits__BackgroundJobThresholdBytes", null) : null
  }
}

output "file_storage_shared" {
  description = "True when file_storage_provider is AwsS3 with a bucket: the API Lambda, the control-plane event functions and the GP Batch job definitions share that S3 bucket for FileStorage, so background imports can run on GP Batch."
  value       = local.file_storage_shared
}

output "file_storage_environment_rendered" {
  description = "The FileStorage__* settings rendered into each server process environment: api (the API Lambda), control_plane (the control-plane event functions, when enabled) and gp_batch (the GP Batch job definitions, when enabled). Empty maps with file_storage_provider = Local; null for a process that is not deployed."
  value = {
    api           = nonsensitive(sensitive({ for k, v in local.lambda_environment : k => v if startswith(k, "FileStorage__") }))
    control_plane = local.control_plane_events_enabled ? nonsensitive(sensitive({ for k, v in local.control_plane_events_base_environment : k => v if startswith(k, "FileStorage__") })) : null
    gp_batch      = local.gp_batch_enabled ? local.file_storage_environment : null
  }
}

output "file_storage_s3_resources" {
  description = "The S3 resources the file-storage grant covers (bucket ARN for bucket-level actions, object ARN pattern under the key prefix); null when file storage is Local."
  value = local.file_storage_shared ? {
    bucket_arn = local.file_storage_bucket_arn
    object_arn = local.file_storage_object_arn
  } : null
}

output "rds_proxy_endpoint" {
  description = "RDS Proxy endpoint the server processes connect to when enable_rds_proxy is true; null otherwise."
  value       = one(aws_db_proxy.this[*].endpoint)
}

output "rds_proxy_arn" {
  description = "ARN of the RDS Proxy when enable_rds_proxy is true; null otherwise."
  value       = one(aws_db_proxy.this[*].arn)
}

output "rds_proxy_connection_pool" {
  description = "Connection-pool settings of the RDS Proxy default target group (max_connections_percent, max_idle_connections_percent, connection_borrow_timeout seconds) and the proxy's idle_client_timeout seconds when enable_rds_proxy is true; null otherwise."
  value = local.rds_proxy_enabled ? {
    max_connections_percent      = var.rds_proxy_max_connections_percent
    max_idle_connections_percent = var.rds_proxy_max_idle_connections_percent
    connection_borrow_timeout    = var.rds_proxy_connection_borrow_timeout_seconds
    idle_client_timeout          = aws_db_proxy.this[0].idle_client_timeout
  } : null
}

output "runtime_db_connection_secret_arn" {
  description = "ARN of the connection-string secret the Lambda functions and GP Batch jobs read: the RDS Proxy string when enable_rds_proxy is true, else the same secret as db_connection_secret_arn (which always holds the direct instance endpoint, for migrations)."
  value       = local.runtime_connection_secret.arn
}

output "rds_proxy_role_session_defaults_sql" {
  description = "With enable_rds_proxy: the ALTER ROLE statements that give the database role the session timeouts honua-server expects in Database__SessionSettings__Mode=role-defaults. The module runs them itself when enable_postgis or rds_proxy_set_role_session_defaults is true (rds_proxy_role_session_defaults_applied); otherwise run them as the master user. Null when the proxy is off."
  value       = local.rds_proxy_enabled ? local.db_role_session_settings_sql : null
}

output "rds_proxy_role_session_defaults_applied" {
  description = "True when the module runs rds_proxy_role_session_defaults_sql against the instance during apply (enable_rds_proxy with enable_postgis or rds_proxy_set_role_session_defaults); false otherwise."
  value       = length(null_resource.db_role_session_defaults) > 0
}

output "gp_batch_prior_definitions_retained" {
  description = "Whether prior Batch revisions remain ACTIVE for a governed rollback window. Prior retained revisions require explicit cleanup after all jobs and the rollback window finish."
  value       = local.gp_batch_enabled && var.gp_batch_retain_prior_definitions
}

output "serving_reserved_concurrency" {
  description = "Reserved concurrency applied to the API function (null = unreserved) and the control-plane event functions (null when they are disabled). All 0 while serving_closed is true."
  value = {
    closed        = var.serving_closed
    api           = local.serving_reserved_concurrency.api
    control_plane = local.control_plane_events_enabled ? local.serving_reserved_concurrency.control_plane : null
  }
}
