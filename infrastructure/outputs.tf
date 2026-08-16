output "server_ipv4" {
  description = "Create the application's DNS A record with this stable address."
  value       = hcloud_primary_ip.app.ip_address
}

output "server_id" {
  value = hcloud_server.app.id
}

output "volume_id" {
  value = hcloud_volume.app.id
}

