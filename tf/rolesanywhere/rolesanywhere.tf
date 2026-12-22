# IAM Roles Anywhere: pods log in to AWS with a client certificate from the
# in-cluster CA (k8s/cluster-critical/cert-manager/private-ca.yaml) instead of an
# access key.
#
# homelab-ca.pem is the PUBLIC certificate of that CA. A rebuilt cluster has a new
# CA, so export it again and apply:
#   kubectl -n cert-manager get secret homelab-ca \
#     -o jsonpath='{.data.tls\.crt}' | base64 -d > tf/rolesanywhere/homelab-ca.pem

data "aws_caller_identity" "current" {}

locals {
  project = "homelab"
  region  = "eu-west-1"

  # key = workload name = client certificate CN
  ra_policies = {
    "external-secrets" = data.aws_iam_policy_document.external_secrets.json
  }
}

resource "aws_rolesanywhere_trust_anchor" "homelab" {
  name    = "${local.project}-k8s"
  enabled = true
  source {
    source_type = "CERTIFICATE_BUNDLE"
    source_data {
      x509_certificate_data = file("${path.module}/homelab-ca.pem")
    }
  }
}

data "aws_iam_policy_document" "external_secrets" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["arn:aws:secretsmanager:${local.region}:${data.aws_caller_identity.current.account_id}:secret:k8s*"]
  }
  statement {
    actions   = ["secretsmanager:ListSecrets"]
    resources = ["*"]
  }
}

data "aws_iam_policy_document" "ra_trust" {
  for_each = local.ra_policies

  statement {
    actions = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
    principals {
      type        = "Service"
      identifiers = ["rolesanywhere.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_rolesanywhere_trust_anchor.homelab.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Subject/CN"
      values   = [each.key]
    }
  }
}

resource "aws_iam_role" "ra" {
  for_each           = local.ra_policies
  name               = "${local.project}-ra-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.ra_trust[each.key].json
}

resource "aws_iam_role_policy" "ra" {
  for_each = local.ra_policies
  name     = each.key
  role     = aws_iam_role.ra[each.key].id
  policy   = each.value
}

resource "aws_rolesanywhere_profile" "ra" {
  for_each  = local.ra_policies
  name      = "${local.project}-ra-${each.key}"
  enabled   = true
  role_arns = [aws_iam_role.ra[each.key].arn]
}

output "rolesanywhere_trust_anchor_arn" {
  value = aws_rolesanywhere_trust_anchor.homelab.arn
}

output "rolesanywhere_profile_arns" {
  value = { for name, profile in aws_rolesanywhere_profile.ra : name => profile.arn }
}

output "rolesanywhere_role_arns" {
  value = { for name, role in aws_iam_role.ra : name => role.arn }
}
