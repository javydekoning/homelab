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

# External Secrets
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

# cert-manager
data "aws_route53_zone" "javydekoning_com" {
  name = "javydekoning.com"
}

resource "aws_iam_role" "cert_manager" {
  name = "${local.project}-ra-cert-manager"

  # Only a certificate from our trust anchor with this commonName can assume it
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "rolesanywhere.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
      Condition = {
        ArnEquals    = { "aws:SourceArn" = aws_rolesanywhere_trust_anchor.homelab.arn }
        StringEquals = { "aws:PrincipalTag/x509Subject/CN" = "cert-manager" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "cert_manager" {
  name = "cert-manager"
  role = aws_iam_role.cert_manager.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "route53:ListHostedZonesByName"
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = "route53:GetChange"
        Resource = "arn:aws:route53:::change/*"
      },
      # DNS-01 challenges only: TXT records named _acme-challenge.*
      {
        Effect   = "Allow"
        Action   = "route53:ChangeResourceRecordSets"
        Resource = data.aws_route53_zone.javydekoning_com.arn
        Condition = {
          "ForAllValues:StringEquals" = { "route53:ChangeResourceRecordSetsRecordTypes" = ["TXT"] }
          "ForAllValues:StringLike"   = { "route53:ChangeResourceRecordSetsNormalizedRecordNames" = ["_acme-challenge.*"] }
        }
      },
    ]
  })
}

resource "aws_rolesanywhere_profile" "cert_manager" {
  name      = "${local.project}-ra-cert-manager"
  enabled   = true
  role_arns = [aws_iam_role.cert_manager.arn]
}

# ddns-route53
resource "aws_iam_role" "ddns_route53" {
  name = "${local.project}-ra-ddns-route53"

  # Only a certificate from our trust anchor with this commonName can assume it
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "rolesanywhere.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
      Condition = {
        ArnEquals    = { "aws:SourceArn" = aws_rolesanywhere_trust_anchor.homelab.arn }
        StringEquals = { "aws:PrincipalTag/x509Subject/CN" = "ddns-route53" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "ddns_route53" {
  name = "ddns-route53"
  role = aws_iam_role.ddns_route53.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "route53:ListResourceRecordSets"
        Resource = data.aws_route53_zone.javydekoning_com.arn
      },
      # Only the records listed in the ddns-route53 config
      {
        Effect   = "Allow"
        Action   = "route53:ChangeResourceRecordSets"
        Resource = data.aws_route53_zone.javydekoning_com.arn
        Condition = {
          "ForAllValues:StringEquals" = {
            "route53:ChangeResourceRecordSetsActions"     = ["UPSERT"]
            "route53:ChangeResourceRecordSetsRecordTypes" = ["A"]
            "route53:ChangeResourceRecordSetsNormalizedRecordNames" = [
              "wg.javydekoning.com",
              "lab.javydekoning.com",
              "\\052.lab.javydekoning.com", # *.lab
            ]
          }
        }
      },
    ]
  })
}

resource "aws_rolesanywhere_profile" "ddns_route53" {
  name      = "${local.project}-ra-ddns-route53"
  enabled   = true
  role_arns = [aws_iam_role.ddns_route53.arn]
}

# Karakeep
resource "aws_iam_role" "karakeep" {
  name = "${local.project}-ra-karakeep"

  # Only a certificate from our trust anchor with this commonName can assume it
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "rolesanywhere.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
      Condition = {
        ArnEquals    = { "aws:SourceArn" = aws_rolesanywhere_trust_anchor.homelab.arn }
        StringEquals = { "aws:PrincipalTag/x509Subject/CN" = "karakeep" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "karakeep" {
  name = "karakeep"
  role = aws_iam_role.karakeep.id

  # The asset bucket only
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = "arn:aws:s3:::javydekoning-karakeep"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "arn:aws:s3:::javydekoning-karakeep/*"
      },
    ]
  })
}

resource "aws_rolesanywhere_profile" "karakeep" {
  name      = "${local.project}-ra-karakeep"
  enabled   = true
  role_arns = [aws_iam_role.karakeep.arn]
}

# Backrest (restic backups)
resource "aws_iam_role" "backrest" {
  name = "${local.project}-ra-backrest"

  # Only a certificate from our trust anchor with this commonName can assume it
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "rolesanywhere.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
      Condition = {
        ArnEquals    = { "aws:SourceArn" = aws_rolesanywhere_trust_anchor.homelab.arn }
        StringEquals = { "aws:PrincipalTag/x509Subject/CN" = "backrest" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "backrest" {
  name = "backrest"
  role = aws_iam_role.backrest.id

  # Objects under restic/ only: the Kopia repository in the same bucket is off limits
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = "arn:aws:s3:::javydekoning-homelab-backup"
      },
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:AbortMultipartUpload",
          "s3:ListMultipartUploadParts",
        ]
        Resource = "arn:aws:s3:::javydekoning-homelab-backup/restic/*"
      },
    ]
  })
}

resource "aws_rolesanywhere_profile" "backrest" {
  name      = "${local.project}-ra-backrest"
  enabled   = true
  role_arns = [aws_iam_role.backrest.arn]
}

# Kopia
resource "aws_iam_role" "kopia" {
  name = "${local.project}-ra-kopia"

  # Only a certificate from our trust anchor with this commonName can assume it
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "rolesanywhere.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
      Condition = {
        ArnEquals    = { "aws:SourceArn" = aws_rolesanywhere_trust_anchor.homelab.arn }
        StringEquals = { "aws:PrincipalTag/x509Subject/CN" = "kopia" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "kopia" {
  name = "kopia"
  role = aws_iam_role.kopia.id

  # The Kopia repository under kopia/ only
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = "arn:aws:s3:::javydekoning-homelab-backup"
      },
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:AbortMultipartUpload",
          "s3:ListMultipartUploadParts",
        ]
        Resource = "arn:aws:s3:::javydekoning-homelab-backup/kopia/*"
      },
    ]
  })
}

resource "aws_rolesanywhere_profile" "kopia" {
  name      = "${local.project}-ra-kopia"
  enabled   = true
  role_arns = [aws_iam_role.kopia.arn]
}

# Outputs, needed for the rolesanywhere ConfigMap at bootstrap
output "rolesanywhere_trust_anchor_arn" {
  value = aws_rolesanywhere_trust_anchor.homelab.arn
}

output "rolesanywhere_profile_arns" {
  value = {
    "external-secrets" = aws_rolesanywhere_profile.external_secrets.arn
    "cert-manager"     = aws_rolesanywhere_profile.cert_manager.arn
    "ddns-route53"     = aws_rolesanywhere_profile.ddns_route53.arn
    "karakeep"         = aws_rolesanywhere_profile.karakeep.arn
    "backrest"         = aws_rolesanywhere_profile.backrest.arn
    "kopia"            = aws_rolesanywhere_profile.kopia.arn
  }
}

output "rolesanywhere_role_arns" {
  value = {
    "external-secrets" = aws_iam_role.external_secrets.arn
    "cert-manager"     = aws_iam_role.cert_manager.arn
    "ddns-route53"     = aws_iam_role.ddns_route53.arn
    "karakeep"         = aws_iam_role.karakeep.arn
    "backrest"         = aws_iam_role.backrest.arn
    "kopia"            = aws_iam_role.kopia.arn
  }
}
