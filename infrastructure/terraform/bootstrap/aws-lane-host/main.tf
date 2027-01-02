provider "aws" { region = "eu-north-1" }

locals {
  name = "honua-lane-host"
  tags = {
    Environment = "it"
    Lifecycle   = "on-demand"
    Owner       = "lane-agents"
    ManagedBy   = "terraform"
  }
}

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lanes" {
  name_prefix        = "${local.name}-"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
  tags               = local.tags
}
