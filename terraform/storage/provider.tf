terraform {
  required_version = ">= 1.11.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
  # S3 Remote State（terraform/state で作成したバケットを使用）
  backend "s3" {
    bucket       = "flashbuy-terraform-state-299985378716"
    key          = "storage/terraform.tfstate"
    region       = "ap-southeast-2"
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region = "ap-southeast-2"

  default_tags {
    tags = {
      Project     = "FlashBuy"
      Environment = "Storage"
      ManagedBy   = "Terraform"
    }
  }
}
