#!/usr/bin/env bash
set -Eeuo pipefail

readonly target_dir=/srv/app
readonly compose_file="$target_dir/compose.yaml"
readonly deployment_env="$target_dir/deployment.env"
readonly runtime_env="$target_dir/runtime.env"
readonly metadata_file="$target_dir/deployments/current.json"

required=(
  APP_IMAGE
  EXPECTED_IMAGE_REPOSITORY
  APP_DOMAIN
  APP_PORT
  APP_HEALTH_PATH
  APP_DATA_PATH
  ACME_EMAIL
  PRODUCTION_ENV_FILE
  RELEASE_TAG
  RELEASE_COMMIT
  WORKFLOW_URL
)
for name in "${required[@]}"; do
  if [[ -z "${!name:-}" ]]; then
    echo "Required deployment input ${name} is empty" >&2
    exit 1
  fi
done

if [[ ! "$EXPECTED_IMAGE_REPOSITORY" =~ ^ghcr\.io/[a-z0-9._-]+/[a-z0-9._/-]+$ ]]; then
  echo "EXPECTED_IMAGE_REPOSITORY is not a valid lowercase GHCR repository" >&2
  exit 1
fi
image_digest="${APP_IMAGE#"${EXPECTED_IMAGE_REPOSITORY}@"}"
if [[ "$APP_IMAGE" == "$image_digest" ]] || [[ ! "$image_digest" =~ ^sha256:[a-f0-9]{64}$ ]]; then
  echo "APP_IMAGE must be a digest in ${EXPECTED_IMAGE_REPOSITORY}" >&2
  exit 1
fi
if [[ ! "$APP_DOMAIN" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; then
  echo "APP_DOMAIN is invalid" >&2
  exit 1
fi
if [[ ! "$APP_PORT" =~ ^[0-9]{1,5}$ ]] || (( APP_PORT < 1 || APP_PORT > 65535 )); then
  echo "APP_PORT must be between 1 and 65535" >&2
  exit 1
fi
if [[ ! "$APP_HEALTH_PATH" =~ ^/[A-Za-z0-9._~/%:@+,-]*$ ]] || [[ "$APP_HEALTH_PATH" == *".."* ]]; then
  echo "APP_HEALTH_PATH must be a safe absolute URL path" >&2
  exit 1
fi
if [[ ! "$APP_DATA_PATH" =~ ^/[A-Za-z0-9._/-]+$ ]] || [[ "$APP_DATA_PATH" == *".."* ]]; then
  echo "APP_DATA_PATH must be a safe absolute container path" >&2
  exit 1
fi
if [[ ! "$RELEASE_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "RELEASE_TAG must use vMAJOR.MINOR.PATCH" >&2
  exit 1
fi
if [[ ! "$RELEASE_COMMIT" =~ ^[a-f0-9]{40}$ ]]; then
  echo "RELEASE_COMMIT must be a full Git commit SHA" >&2
  exit 1
fi

install -d -m 0750 "$target_dir/deployments"
exec 9>"$target_dir/.deploy.lock"
if ! flock --nonblock 9; then
  echo "Another deployment is already running" >&2
  exit 1
fi

install -m 0644 "$(dirname "$0")/compose.yaml" "$compose_file"
install -m 0644 "$(dirname "$0")/Caddyfile" "$target_dir/Caddyfile"

umask 077
printf '%s' "$PRODUCTION_ENV_FILE" >"${runtime_env}.tmp"
printf '\n' >>"${runtime_env}.tmp"
mv "${runtime_env}.tmp" "$runtime_env"
chmod 0600 "$runtime_env"

cat >"${deployment_env}.tmp" <<EOF
APP_IMAGE=${APP_IMAGE}
APP_DOMAIN=${APP_DOMAIN}
APP_PORT=${APP_PORT}
APP_HEALTH_PATH=${APP_HEALTH_PATH}
APP_DATA_PATH=${APP_DATA_PATH}
APP_DATA_ROOT=/srv/app-data/app
ACME_EMAIL=${ACME_EMAIL}
CADDY_IMAGE=caddy:2.10.2-alpine@sha256:4c6e91c6ed0e2fa03efd5b44747b625fec79bc9cd06ac5235a779726618e530d
EOF
mv "${deployment_env}.tmp" "$deployment_env"
chmod 0600 "$deployment_env"

compose=(docker compose --project-directory "$target_dir" --env-file "$deployment_env" --file "$compose_file")
"${compose[@]}" config --quiet
"${compose[@]}" pull
"${compose[@]}" up --detach --remove-orphans

healthy=false
for _ in {1..24}; do
  if docker run --rm --network production-app \
    curlimages/curl:8.16.0@sha256:463eaf6072688fe96ac64fa623fe73e1dbe25d8ad6c34404a669ad3ce1f104b6 \
    --fail --silent --show-error --max-time 5 \
    "http://app:${APP_PORT}${APP_HEALTH_PATH}" >/dev/null; then
    healthy=true
    break
  fi
  sleep 5
done

if [[ "$healthy" != true ]]; then
  echo "Application did not become ready within 120 seconds" >&2
  "${compose[@]}" ps >&2
  exit 1
fi

deployed_at="$(date --utc +%Y-%m-%dT%H:%M:%SZ)"
jq --null-input \
  --arg release "$RELEASE_TAG" \
  --arg commit "$RELEASE_COMMIT" \
  --arg image "$APP_IMAGE" \
  --arg deployed_at "$deployed_at" \
  --arg workflow_url "$WORKFLOW_URL" \
  '{release: $release, commit: $commit, image: $image, deployed_at: $deployed_at, workflow_url: $workflow_url}' \
  >"${metadata_file}.tmp"
mv "${metadata_file}.tmp" "$metadata_file"
chmod 0640 "$metadata_file"

echo "Deployed ${RELEASE_TAG} (${APP_IMAGE}) at ${deployed_at}"
