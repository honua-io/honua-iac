mock_provider "aws" {}

override_data {
  target = data.aws_iam_policy_document.ec2_assume
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
}

run "retained_role_keeps_the_name_other_roots_trust" {
  command = plan
  assert {
    condition     = aws_iam_role.lanes.name_prefix == "honua-lane-host-"
    error_message = "A changed name prefix would replace the role that aws-gate-runtime names in a trust policy."
  }
}
