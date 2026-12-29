mock_provider "aws" {}

override_data {
  target = data.aws_iam_policy_document.ec2_assume
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
}

# Plan only: the data volume's prevent_destroy forbids the test teardown an apply would need.
run "retained_volume_matches_the_deployed_one" {
  command = plan
  assert {
    condition     = aws_ebs_volume.lanes.size == 500 && aws_ebs_volume.lanes.availability_zone == "eu-north-1a" && aws_ebs_volume.lanes.encrypted
    error_message = "A changed size, zone or encryption setting would modify or replace the retained data volume."
  }
}
