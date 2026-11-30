terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
      # aws.replica: the second region for the locked replica
      configuration_aliases = [aws.replica]
    }
  }
}
