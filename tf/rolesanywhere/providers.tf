# Separate root module with its own state: ../ does not currently plan.
terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }

  backend "s3" {
    bucket       = "javydekoning-iac"
    key          = "terraform/homelab-rolesanywhere/terraform.tfstate"
    region       = "eu-west-1"
    use_lockfile = true
  }
}

provider "aws" {
  region = local.region
  default_tags {
    tags = {
      Project = local.project
    }
  }
}
