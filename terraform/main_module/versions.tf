terraform {
  required_version = ">= 1.11"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.66"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    github = {
      source  = "integrations/github"
      version = "~> 6.13"
    }
    gitlab = {
      source  = "gitlabhq/gitlab"
      version = "~> 18.1.1"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    # An additional instance (instance_id set) also gets the Instance tag; the tags of the
    # primary instance stay as they are.
    tags = merge(
      {
        Project     = var.vcs_repo_name
        Environment = var.environment
        Team        = var.team
        DeployedBy  = var.deployed_by
        OwnerEmail  = var.owner_mail
      },
      local.instance_tags
    )
  }
}
