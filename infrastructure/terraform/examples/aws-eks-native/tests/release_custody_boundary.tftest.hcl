# Offline provider mocks cover the native Terraform object graph and input
# refusals. Hosted CI runs `terraform test` after provider init.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_eks_cluster" {
    defaults = {
      arn                   = "arn:aws:eks:us-east-1:123456789012:cluster/honua-it"
      endpoint              = "https://example.eks.amazonaws.com"
      certificate_authority = [{ data = "Y2VydA==" }]
    }
  }
}

mock_provider "kubernetes" {}
mock_provider "external" {
  mock_data "external" {
    defaults = { result = { sha256 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" } }
  }
}

# A mocked Kubernetes Service has an empty computed status unless its observed
# LoadBalancer hostname is supplied. The root intentionally joins this value to
# the exact AWS load balancer lookup and configured runtime binding.
override_resource {
  target = kubernetes_service_v1.public
  values = { status = [{ load_balancer = [{ ingress = [{
    hostname = "honua-it.elb.us-east-1.amazonaws.com"
  }] }] }] }
}

override_data {
  target = data.external.public_certificate
  values = { result = {
    certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
    hostname        = "gis.example.com"
  } }
}

override_data {
  target = data.external.pod_identity_agent
  values = { result = {
    status    = "ACTIVE"
    addon_arn = "arn:aws:eks:us-east-1:123456789012:addon/honua-it/eks-pod-identity-agent/synthetic"
  } }
}

override_data {
  target = data.external.server_association
  values = { result = {
    association_id  = "a-serversynthetic"
    association_arn = "arn:aws:eks:us-east-1:123456789012:podidentityassociation/honua-it/a-serversynthetic"
    namespace       = "honua"
    service_account = "honua"
    role_arn        = "arn:aws:iam::123456789012:role/honua-it-server"
  } }
}

override_data {
  target = data.external.gp_job_association
  values = { result = {
    association_id  = "a-gpsynthetic"
    association_arn = "arn:aws:eks:us-east-1:123456789012:podidentityassociation/honua-it/a-gpsynthetic"
    namespace       = "honua"
    service_account = "honua-gp-job"
    role_arn        = "arn:aws:iam::123456789012:role/honua-it-gp-job"
  } }
}

override_data {
  target          = data.external.public_load_balancer
  override_during = plan
  values = { result = {
    arn                      = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/honua-it/aaaaaaaaaaaaaaaa"
    dns_name                 = "honua-it.elb.us-east-1.amazonaws.com"
    canonical_hosted_zone_id = "ZELBEXAMPLE"
  } }
}

override_data {
  target = data.external.public_zone[0]
  values = { result = {
    name    = "example.com."
    zone_id = "ZEXAMPLE"
  } }
}

variables {
  region                 = "us-east-1"
  cluster_name           = "honua-it"
  environment            = "it"
  target_id              = "honua-it"
  tenant_id              = "tenant-a"
  image_reference        = "ghcr.io/honua-io/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  gp_job_image_reference = "ghcr.io/honua-io/honua-server@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  artifact_capabilities = {
    server_image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    gp_job_image_digest           = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    supported_workload_identities = ["pod_identity", "irsa"]
  }
  server_role_arn                    = "arn:aws:iam::123456789012:role/honua-it-server"
  gp_job_role_arn                    = "arn:aws:iam::123456789012:role/honua-it-gp-job"
  server_pod_identity_association_id = "a-serversynthetic"
  gp_job_pod_identity_association_id = "a-gpsynthetic"
  db_connection_secret_arn           = "arn:aws:secretsmanager:us-east-1:123456789012:secret:db-123"
  admin_password_secret_arn          = "arn:aws:secretsmanager:us-east-1:123456789012:secret:admin-123"
  master_key_secret_arn              = "arn:aws:secretsmanager:us-east-1:123456789012:secret:master-123"
  redis_connection_secret_arn        = "arn:aws:secretsmanager:us-east-1:123456789012:secret:redis-123"
  public_hostname                    = "gis.example.com"
  certificate_arn                    = "arn:aws:acm:us-east-1:123456789012:certificate/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
  route53_zone_id                    = "ZEXAMPLE"
  load_balancer_controller           = "legacy-service-controller"
  operations_policy_rules = [
    { operation_id = "service.publish", role = "publisher", decision = "Allow" },
    { decision = "RequireApproval", approval_lane = "ops-review" },
  ]
  cors_allowed_origins = ["https://console.example.com"]
}

run "unqualified_runtime_is_refused_at_plan" {
  command         = plan
  expect_failures = [kubernetes_deployment_v1.honua]
}
