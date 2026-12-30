# On-demand CI runners

One CodeBuild build per queued GitHub Actions job. Each build is an ephemeral runner that takes one job
and ends. Used for full trunk runs of honua-server. **Off by default:** `stage = "off"` plans no resources.

```text
workflow_job queued ──webhook──> CodeBuild project ──> one runner per job (8 vCPU, 16 GiB, Docker)
                                 one workflow, listed accounts, capped
```

- No inbound access, no private network, no stored key. The role can write its own log group and use
  its own GitHub connection.
- Cost: $0.02 a minute per runner in eu-north-1
  ([pricing](https://aws.amazon.com/codebuild/pricing/)), billed from submission and rounded up.
  There is no charge while no job runs.

## Settings

| Variable | Default | Meaning |
|---|---|---|
| `stage` | `off` | `off`, `connection`, `runners` |
| `max_concurrent_builds` | 50 | Must be above the workflow's parallel limit and below the account quota (60 for this size) |
| `allowed_actor_ids` | none | Numeric GitHub account ids whose runs may start a runner. Required for `runners` |
| `alert_email` | none | Budget and alarm address. Required for `runners` |
| `monthly_budget_usd` | 100 | Email at 50% and 100% of CodeBuild cost, before credits |
| `daily_build_alarm` | 450 | Email when more runners than this start in a day |

The cap and the timeouts are the only hard limits. The budget and the alarm only send email. With every
runner busy, 50 runners cost $60 an hour.

## Turn on

An administrator does this from a reviewed plan. Keep the values in an untracked `terraform.tfvars`.

1. Copy `backend.tf.example` to `backend.tf` and set the state bucket.
2. Set `stage = "connection"`, plan and apply. The connection starts as `PENDING`.
3. As an owner of the GitHub organisation, open Developer Tools, Settings, Connections in the AWS console
   in the same region. Choose the connection, then **Update pending connection**.
   - Under **GitHub Apps**, choose an app installation or **Install a new app**. A connection without an
     installation uses a personal token, which GitHub revokes when builds run in parallel.
   - Give the app access to honua-server only.
   - Accept the permissions it asks for. It needs repository administration, webhooks, actions and deployments.
4. Set `stage = "runners"`, `allowed_actor_ids` and `alert_email`, plan and apply. This also adds a
   `workflow_job` webhook to the repository.
5. Confirm the alarm subscription from the email.
6. In honua-server, once the workflow change has merged, set the repository variables
   `HONUA_TRUNK_ONDEMAND_PARALLEL` to 40 and `HONUA_TRUNK_ONDEMAND_PROJECT` to the `project_name` output.

After the first run, check that the budget shows a cost. AWS names the service in its cost data, and a
filter that matches nothing never alerts.

## Turn off

Delete the repository variable `HONUA_TRUNK_ONDEMAND_PROJECT`. The next full run uses the earlier runners.
To remove everything, set `stage = "off"` and apply. Then remove the app from the repository in GitHub.

## Trust boundary

Job code runs with the runner role, so it can fetch the connection's GitHub token. That token can
administer the repository. Use this project only for code already merged to trunk.

- The webhook cannot filter by branch for queued jobs. It filters by workflow name and by account.
- Someone with write access and a listed account could still name this project from another branch.
- Do not route pull requests, or any job that uses a protected environment, to this project.

## When a job does not start

A wrong project name, a refused webhook or a job above the cap leaves the job queued. GitHub cancels it
only after 24 hours. The honua-server watchdog cancels such a run after 20 minutes without progress
and restarts it on the earlier runners. For the cause, read the webhook's recent deliveries in the repository settings.
