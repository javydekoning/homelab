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
}

# One trust anchor for the whole cluster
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

################################################################################
# External Secrets
################################################################################

resource "aws_iam_role" "external_secrets" {
  name = "${local.project}-ra-external-secrets"

  # Only a certificate from our trust anchor with this commonName can assume it
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "rolesanywhere.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
      Condition = {
        ArnEquals    = { "aws:SourceArn" = aws_rolesanywhere_trust_anchor.homelab.arn }
        StringEquals = { "aws:PrincipalTag/x509Subject/CN" = "external-secrets" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "external_secrets" {
  name = "external-secrets"
  role = aws_iam_role.external_secrets.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = "arn:aws:secretsmanager:${local.region}:${data.aws_caller_identity.current.account_id}:secret:k8s*"
      },
      {
        Effect   = "Allow"
        Action   = "secretsmanager:ListSecrets"
        Resource = "*"
      },
    ]
  })
}

resource "aws_rolesanywhere_profile" "external_secrets" {
  name      = "${local.project}-ra-external-secrets"
  enabled   = true
  role_arns = [aws_iam_role.external_secrets.arn]
}

################################################################################
# Outputs, needed for the rolesanywhere ConfigMap at bootstrap
################################################################################

output "rolesanywhere_trust_anchor_arn" {
  value = aws_rolesanywhere_trust_anchor.homelab.arn
}

output "rolesanywhere_profile_arns" {
  value = { "external-secrets" = aws_rolesanywhere_profile.external_secrets.arn }
}

output "rolesanywhere_role_arns" {
  value = { "external-secrets" = aws_iam_role.external_secrets.arn }
}
