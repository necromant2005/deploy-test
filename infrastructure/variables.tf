variable "server_name" {
  description = "Stable name used for the server and related resources."
  type        = string
  default     = "production-app"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.server_name))
    error_message = "server_name must be a lowercase RFC 1123-style name."
  }
}

variable "server_type" {
  description = "Hetzner server type. Both amd64 and arm64 types are supported."
  type        = string
  default     = "cx23"
}

variable "location" {
  description = "Hetzner location for the server, Primary IP, and Volume."
  type        = string
  default     = "fsn1"
}

variable "server_image" {
  description = "Hetzner system image with cloud-init support."
  type        = string
  default     = "ubuntu-24.04"
}

variable "volume_size_gb" {
  description = "Persistent application Volume size. Hetzner Volumes cannot be shrunk."
  type        = number
  default     = 20

  validation {
    condition     = var.volume_size_gb >= 10
    error_message = "volume_size_gb must be at least 10."
  }
}

variable "github_repository_url" {
  description = "Private GitHub repository URL, for example https://github.com/acme/app."
  type        = string

  validation {
    condition     = can(regex("^https://github\\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository_url))
    error_message = "github_repository_url must be a canonical https://github.com/OWNER/REPO URL."
  }
}

variable "runner_registration_token" {
  description = "One-hour repository runner registration token. It is consumed only at host bootstrap."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.runner_registration_token) >= 10
    error_message = "runner_registration_token is missing or unexpectedly short."
  }
}

variable "runner_version" {
  description = "Pinned GitHub Actions runner version."
  type        = string
  default     = "2.336.0"
}

variable "runner_sha256_x64" {
  description = "SHA-256 published for the pinned Linux x64 runner archive."
  type        = string
  default     = "04cf0be1aff4c3ec3554466c39124ca250e3effd8873bb7e8d68535aa9505d5d"
}

variable "runner_sha256_arm64" {
  description = "SHA-256 published for the pinned Linux arm64 runner archive."
  type        = string
  default     = "58b758e420b87093fbd4bfddd368074960053e2f1388f01848c82624b90f27d1"
}

variable "tailscale_auth_key" {
  description = "Optional one-off, pre-approved, tagged Tailscale auth key. Empty disables Tailscale."
  type        = string
  sensitive   = true
  default     = ""

  validation {
    condition     = var.tailscale_auth_key == "" || startswith(var.tailscale_auth_key, "tskey-")
    error_message = "tailscale_auth_key must be empty or a Tailscale auth key."
  }
}
