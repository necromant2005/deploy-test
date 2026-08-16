locals {
  bootstrap_environment = <<-EOT
    RUNNER_REPOSITORY=${jsonencode(var.github_repository_url)}
    RUNNER_TOKEN=${jsonencode(var.runner_registration_token)}
    RUNNER_NAME=${jsonencode(var.server_name)}
    RUNNER_VERSION=${jsonencode(var.runner_version)}
    RUNNER_SHA256_X64=${jsonencode(var.runner_sha256_x64)}
    RUNNER_SHA256_ARM64=${jsonencode(var.runner_sha256_arm64)}
    VOLUME_ID=${jsonencode(tostring(hcloud_volume.app.id))}
    TAILSCALE_AUTH_KEY=${jsonencode(var.tailscale_auth_key)}
  EOT

  cloud_init = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    bootstrap_script_b64 = base64encode(file("${path.module}/files/bootstrap.sh"))
    bootstrap_env_b64    = base64encode(local.bootstrap_environment)
  })
}

resource "hcloud_primary_ip" "app" {
  name        = "${var.server_name}-ipv4"
  type        = "ipv4"
  location    = var.location
  auto_delete = false

  lifecycle {
    prevent_destroy = true
  }
}

resource "hcloud_volume" "app" {
  name              = "${var.server_name}-data"
  location          = var.location
  size              = var.volume_size_gb
  format            = "ext4"
  delete_protection = true

  lifecycle {
    prevent_destroy = true
  }
}

resource "hcloud_firewall" "app" {
  name = "${var.server_name}-public-web"

  rule {
    direction  = "in"
    protocol   = "tcp"
    port       = "80"
    source_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction  = "in"
    protocol   = "tcp"
    port       = "443"
    source_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction  = "in"
    protocol   = "icmp"
    source_ips = ["0.0.0.0/0", "::/0"]
  }
}

resource "hcloud_server" "app" {
  name        = var.server_name
  server_type = var.server_type
  location    = var.location
  image       = var.server_image
  firewall_ids = [
    hcloud_firewall.app.id,
  ]

  public_net {
    ipv4_enabled = true
    ipv4         = hcloud_primary_ip.app.id
    ipv6_enabled = false
  }

  user_data = local.cloud_init

  lifecycle {
    # Registration tokens are deliberately short lived. Refreshing one must not
    # replace an otherwise healthy production host.
    ignore_changes = [user_data]
  }
}

resource "hcloud_volume_attachment" "app" {
  volume_id = hcloud_volume.app.id
  server_id = hcloud_server.app.id
  automount = false
}
