---
type: guide
title: "Qualify post-quantum TLS by hop"
description: "Measure hybrid TLS 1.3 preference and classical client compatibility at each deployed connection hop."
---
# Qualify post-quantum TLS by hop

Honua's AWS ECS application load balancer uses the AWS recommended compatible policy
`ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09` on the managed HTTPS listener.
The policy permits hybrid TLS 1.3 key exchange with compatible clients as well
as classical clients. A certificate signature alone does not identify the
negotiated key exchange group. [ALB TLS policies](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/describe-ssl-policies.html)

| Hop | Configuration and evidence required |
| --- | --- |
| Client → ECS ALB, including a direct origin connection | TLS when configured with ACM. Run the probe against the listener using its certificate name. Match the connection log's TLS version and final key exchange group when logging is enabled. |
| Client → AWS CloudFront | AWS terminates viewer TLS. Test the distribution hostname and each published custom hostname that has a separate viewer policy. |
| CloudFront → AWS ECS ALB | The HTTPS custom origin sets `OriginSslProtocols` to `TLSv1.2`. AWS lists classical key exchange groups for this connection. Inspect ALB origin connection logs to establish the actual protocol and group. A direct probe from an operator to ALB measures only that operator's connection. |
| CloudFront → S3 console origin | The optional console uses S3 Origin Access Control. AWS manages this origin connection separately from the viewer and the ALB origin. Record the configured origin and obtain platform evidence for any negotiated-group claim. |
| ECS ALB → server, canary or console | Default target groups use HTTP. Record the target group protocol and each routed target. A custom TLS target is independently qualified from the initiating proxy. |
| Client → AWS Lambda Function URL or API Gateway | AWS terminates TLS. Probe the public endpoint independently. Record AWS-managed TLS beyond the public endpoint as external to Honua. |
| Client → EKS Service or custom Kubernetes ingress | The Kubernetes platform owns the TLS terminator and cipher policies. The EKS ACM Service handoff specifies an HTTP backend and leaves the listener policy to the controller. For an AWS Load Balancer Controller–managed NLB, use the Helm values contract to set an explicit hybrid policy and a TCP backend carrying HTTP to Honua. For re-encrypted upstreams, record the actual policy and verify the negotiated group on each TLS hop. |
| Client → Azure Container Apps or Functions | Azure terminates the managed ingress TLS. Probe the published hostname. For ACA, record the app's configured backend protocol. Remaining platform hops require Azure evidence. |
| Client → directly exposed Kestrel or operator proxy | The deployment's proxy or .NET/OS TLS stack owns the handshake. Record the actual process, image and TLS settings, and probe the listener. |
| Honua runtime → PostgreSQL, Redis, KMS, STS, Vault, identity provider, storage or model provider | TLS depends on each connection configuration and client runtime. Inspect effective settings and record the negotiated group from the real initiator or controlled peer telemetry. A generic client probe can establish peer support. |
| Self-hosted Compose or private workers | Inventory the proxy, forwarded route, data plane and worker listeners separately. An HTTP service reports HTTP for that hop. |

AWS documents the independent TLS policies and the ALB log field
`tls_keyexchange`. Keep the configured policy, client evidence and observed
origin evidence together for each deployment.
[CloudFront viewer TLS](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/secure-connections-supported-viewer-protocols-ciphers.html)
[CloudFront origin TLS](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/secure-connections-supported-ciphers-cloudfront-to-origin.html)
[CloudFront custom origin configuration](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-properties-cloudfront-distribution-customoriginconfig.html)
[ALB connection logs](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/load-balancer-connection-logs.html)
[Helm ingress TLS configuration](https://github.com/honua-io/honua-helm/blob/trunk/docs/values-contract.md#qualify-ingress-tls)

Run from an authorized host with OpenSSL 3.5 or newer and the deployment's
trusted CA configured. Run the probe from the network of the initiator for
private listeners. `--starttls postgres` sends PostgreSQL's TLS upgrade first.

```bash
python3 scripts/probe-tls-hybrid.py \
  --hop viewer-to-alb \
  --endpoint honua.example.com:443 \
  --server-name honua.example.com > viewer-to-alb.json
```

The receipt records three independently certificate-verified TLS 1.3 handshakes.

| Receipt entry | Initial key shares in offer order | Required negotiated group |
| --- | --- | --- |
| `hybrid` | `X25519MLKEM768` | `X25519MLKEM768` |
| `hybrid_preference` | `X25519MLKEM768`, `X25519` | `X25519MLKEM768` |
| `classical_compatibility` | `X25519` | `X25519` |

The mixed offer measures the endpoint's selection for this client offer.
Each entry records the protocol and the group OpenSSL reports. The probe
exits nonzero if any check fails, including when the mixed offer negotiates
`X25519` despite successful hybrid-only and classical-only handshakes.
Save the timestamp, deploy revision, DNS/SNI, initiator, listener policy
and a redacted sample of connection logs with the receipt. Origin logs
should be tied to the initiating service and test window before claiming an
upstream hop. Record unknown hops as unverified.
