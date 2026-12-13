variable "environment" {
  type = string
  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be staging or production."
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

variable "image_repository" {
  type    = string
  default = "ghcr.io/bassma-98/devops"
}

variable "image_tag" {
  type        = string
  default     = "1.0.0"
  description = "Tag started on first boot. Later releases are deployed by the pipeline."
}

variable "app_port" {
  type    = number
  default = 8080
}

variable "allowed_cidrs" {
  type        = list(string)
  description = "CIDRs allowed to reach the app port"
}

variable "log_retention_days" {
  type    = number
  default = 14
}

variable "github_oidc_subject_prefix" {
  type        = string
  description = "repo:OWNER/REPO, or repo:OWNER@ID/REPO@ID for repos using immutable subject claims"
}
