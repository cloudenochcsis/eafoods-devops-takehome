terraform {
  required_version = ">= 1.11" # write-only arguments (password_wo) need 1.11

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }

  # Bucket and key are passed at init, so staging and prod keep separate state files.
  backend "s3" {
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "eafoods"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
