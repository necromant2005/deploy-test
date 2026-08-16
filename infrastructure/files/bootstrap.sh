#!/usr/bin/env bash
set -Eeuo pipefail

readonly bootstrap_env=/run/production-runner-bootstrap.env
readonly deploy_user=deploy
readonly runner_dir=/opt/actions-runner
readonly app_dir=/srv/app
readonly data_dir=/srv/app-data

if [[ ! -r "$bootstrap_env" ]]; then
  echo "Bootstrap environment is missing" >&2
  exit 1
fi

# This file contains only an expiring registration token and public bootstrap
# values. Remove it as soon as runner registration has completed.
# shellcheck disable=SC1090
source "$bootstrap_env"

: "${RUNNER_REPOSITORY:?}"
: "${RUNNER_TOKEN:?}"
: "${RUNNER_NAME:?}"
: "${RUNNER_VERSION:?}"
: "${RUNNER_SHA256_X64:?}"
: "${RUNNER_SHA256_ARM64:?}"
: "${VOLUME_ID:?}"
: "${TAILSCALE_AUTH_KEY:=}"

if ! id "$deploy_user" >/dev/null 2>&1; then
  useradd --create-home --shell /bin/bash "$deploy_user"
fi
usermod --append --groups docker "$deploy_user"

volume_device="/dev/disk/by-id/scsi-0HC_Volume_${VOLUME_ID}"
for _ in {1..60}; do
  [[ -b "$volume_device" ]] && break
  sleep 2
done
if [[ ! -b "$volume_device" ]]; then
  echo "Hetzner Volume did not appear at ${volume_device}" >&2
  exit 1
fi

if ! blkid "$volume_device" >/dev/null 2>&1; then
  mkfs.ext4 -F "$volume_device"
fi
volume_uuid="$(blkid -s UUID -o value "$volume_device")"
mkdir -p "$data_dir"
if ! grep -qF "UUID=${volume_uuid} " /etc/fstab; then
  printf 'UUID=%s %s ext4 defaults,nofail 0 2\n' "$volume_uuid" "$data_dir" >>/etc/fstab
fi
mountpoint -q "$data_dir" || mount "$data_dir"

install -d -o "$deploy_user" -g "$deploy_user" -m 0750 \
  "$app_dir" "$data_dir/app" "$data_dir/caddy-data" "$data_dir/caddy-config"

machine_arch="$(uname -m)"
case "$machine_arch" in
  x86_64)
    runner_arch=x64
    runner_sha256="$RUNNER_SHA256_X64"
    ;;
  aarch64|arm64)
    runner_arch=arm64
    runner_sha256="$RUNNER_SHA256_ARM64"
    ;;
  *)
    echo "Unsupported runner architecture: ${machine_arch}" >&2
    exit 1
    ;;
esac

archive="/tmp/actions-runner-linux-${runner_arch}-${RUNNER_VERSION}.tar.gz"
runner_url="https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-${runner_arch}-${RUNNER_VERSION}.tar.gz"

if [[ ! -x "$runner_dir/run.sh" ]]; then
  install -d -o "$deploy_user" -g "$deploy_user" -m 0755 "$runner_dir"
  curl --fail --location --proto '=https' --tlsv1.2 "$runner_url" --output "$archive"
  printf '%s  %s\n' "$runner_sha256" "$archive" | sha256sum --check --strict
  tar --extract --gzip --file "$archive" --directory "$runner_dir"
  rm -f "$archive"
  "$runner_dir/bin/installdependencies.sh"
  chown -R "$deploy_user:$deploy_user" "$runner_dir"
fi

if [[ ! -f "$runner_dir/.runner" ]]; then
  runuser -u "$deploy_user" -- "$runner_dir/config.sh" \
    --unattended \
    --replace \
    --url "$RUNNER_REPOSITORY" \
    --token "$RUNNER_TOKEN" \
    --name "$RUNNER_NAME" \
    --labels production \
    --work _work
fi

if ! compgen -G '/etc/systemd/system/actions.runner.*.service' >/dev/null; then
  "$runner_dir/svc.sh" install "$deploy_user"
fi
"$runner_dir/svc.sh" start

if [[ -n "$TAILSCALE_AUTH_KEY" ]]; then
  install -d -m 0755 /usr/share/keyrings
  curl --fail --location --proto '=https' --tlsv1.2 \
    https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg \
    --output /usr/share/keyrings/tailscale-archive-keyring.gpg
  curl --fail --location --proto '=https' --tlsv1.2 \
    https://pkgs.tailscale.com/stable/ubuntu/noble.tailscale-keyring.list \
    --output /etc/apt/sources.list.d/tailscale.list
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install --yes tailscale
  systemctl enable --now tailscaled
  tailscale up \
    --auth-key="$TAILSCALE_AUTH_KEY" \
    --hostname="$RUNNER_NAME" \
    --ssh
fi

shred --remove "$bootstrap_env" 2>/dev/null || rm -f "$bootstrap_env"
while IFS= read -r cached_user_data; do
  shred --remove "$cached_user_data" 2>/dev/null || rm -f "$cached_user_data"
done < <(find /var/lib/cloud/instances -maxdepth 2 -type f \
  \( -name user-data.txt -o -name user-data.txt.i \) -print 2>/dev/null)
