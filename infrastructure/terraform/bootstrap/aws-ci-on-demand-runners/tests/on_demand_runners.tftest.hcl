mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
}

override_resource {
  target = aws_codeconnections_connection.github
  values = { arn = "arn:aws:codeconnections:eu-north-1:123456789012:connection/mock" }
}
override_resource {
  target = aws_cloudwatch_log_group.runner
  values = { arn = "arn:aws:logs:eu-north-1:123456789012:log-group:/aws/codebuild/honua-ci-trunk" }
}
override_resource {
  target = aws_iam_role.runner
  values = { arn = "arn:aws:iam::123456789012:role/mock" }
}
override_resource {
  target = aws_sns_topic.alerts
  values = { arn = "arn:aws:sns:eu-north-1:123456789012:mock" }
}

variables {
  allowed_actor_ids = ["1001", "1002"]
  alert_email       = "alerts@example.com"
}

run "nothing_exists_by_default" {
  command = plan
  assert {
    condition = alltrue([for count in [
      length(aws_codeconnections_connection.github), length(aws_codebuild_project.runner),
      length(aws_codebuild_webhook.runner), length(aws_iam_role.runner), length(aws_budgets_budget.runner),
      length(aws_sns_topic.alerts), length(aws_cloudwatch_log_group.runner),
    ] : count == 0])
    error_message = "The default stage must plan no resources."
  }
}

run "connection_stage_adds_no_runner" {
  command = plan
  variables {
    stage             = "connection"
    allowed_actor_ids = []
    alert_email       = ""
  }
  assert {
    condition     = length(aws_codeconnections_connection.github) == 1 && length(aws_codebuild_project.runner) == 0 && length(aws_iam_role.runner) == 0
    error_message = "The connection stage creates only the connection."
  }
}

run "runners_stage_is_bounded" {
  command = apply
  variables { stage = "runners" }
  assert {
    condition     = aws_codebuild_project.runner[0].concurrent_build_limit == 50 && aws_codebuild_project.runner[0].queued_timeout == 15
    error_message = "Concurrency and queueing are capped."
  }
  assert {
    condition     = length(aws_codebuild_project.runner[0].vpc_config) == 0
    error_message = "Runners get no route into a private network."
  }
  assert {
    condition     = aws_cloudwatch_log_group.runner[0].retention_in_days == 14
    error_message = "Runner logs expire."
  }
  assert {
    condition     = aws_budgets_budget.runner[0].limit_amount == "100" && !aws_budgets_budget.runner[0].cost_types[0].include_credit
    error_message = "The budget measures cost before credits."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.daily_builds[0].period == 86400 && aws_cloudwatch_metric_alarm.daily_builds[0].threshold == 450
    error_message = "A day with more starts than two full runs raises the alarm."
  }
}

run "webhook_admits_one_workflow_and_known_actors" {
  command = apply
  variables { stage = "runners" }
  assert {
    condition = {
      for filter in one(aws_codebuild_webhook.runner[0].filter_group).filter : filter.type => filter.pattern
      } == {
      EVENT            = "WORKFLOW_JOB_QUEUED"
      WORKFLOW_NAME    = "^CI$"
      ACTOR_ACCOUNT_ID = "^(1001|1002)$"
    }
    error_message = "Only queued jobs of the named workflow, started by listed accounts, get a runner."
  }
}

run "role_reaches_only_its_logs_and_connection" {
  command = apply
  variables { stage = "runners" }
  assert {
    condition = jsondecode(aws_iam_role_policy.runner[0].policy).Statement[*].Resource == [
      "arn:aws:logs:eu-north-1:123456789012:log-group:/aws/codebuild/honua-ci-trunk:*",
      "arn:aws:codeconnections:eu-north-1:123456789012:connection/mock",
    ]
    error_message = "The runner role names exactly its log group and its connection."
  }
  assert {
    condition     = jsondecode(aws_iam_role.runner[0].assume_role_policy).Statement[0].Condition.ArnLike["aws:SourceArn"] == "arn:aws:codebuild:eu-north-1:123456789012:project/honua-ci-trunk"
    error_message = "Only this project may assume the role."
  }
}

run "runners_stage_refuses_an_open_actor_filter" {
  command = plan
  variables {
    stage             = "runners"
    allowed_actor_ids = []
  }
  expect_failures = [aws_codebuild_project.runner]
}

run "unknown_stage_is_refused" {
  command = plan
  variables { stage = "on" }
  expect_failures = [var.stage]
}
