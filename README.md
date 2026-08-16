# SSH-free Docker deployment on Hetzner

This repository is a production deployment scaffold for one private GitHub
repository and one Docker application. GitHub-hosted runners build a
multi-platform image and publish it to GHCR. A repository-scoped runner on the
Hetzner server then pulls the exact manifest digest and restarts the Compose
stack. Routine deployment does not require inbound SSH.

## Architecture

```ansi
┌──────────────────────┐
│   GitHub Release     │
│   vMAJOR.MINOR.PATCH │
└──────────┬───────────┘
           │
           ▼
┌──────────────────────┐      push multi-arch        ┌──────────────────┐
│ GitHub-hosted runner ├────────────────────────────►│       GHCR       │
│ build amd64 + arm64  │                             │ image + SBOM     │
└──────────┬───────────┘                             └────────┬─────────┘
           │ production approval                              │ exact digest
           ▼                                                  ▼
┌──────────────────────┐      Docker Compose         ┌──────────────────┐
│ Self-hosted runner   ├────────────────────────────►│ Caddy + app      │
│ outbound HTTPS only  │                             │ ports 80 / 443   │
└──────────────────────┘                             └────────┬─────────┘
                                                              │ bind mount
                                                              ▼
                                                     ┌──────────────────┐
                                                     │ Hetzner Volume   │
                                                     │ persistent data  │
                                                     └──────────────────┘

Optional break-glass path:

  Admin device ── encrypted tailnet ──► Tailscale SSH ──► production host
                                        (no public :22)
```

OpenTofu creates a stable Primary IPv4, a server, a firewall, and a protected
Volume. Hetzner cloud-init installs Docker and the GitHub runner on first boot.
Only ports 80 and 443 are open. The GitHub runner connects outbound over HTTPS.

## Application contract

Add the application source and a root `Dockerfile`. The resulting image must:

- support both `linux/amd64` and `linux/arm64`;
- listen on `0.0.0.0` at the configured `APP_PORT`;
- return HTTP 2xx from `APP_HEALTH_PATH` only when ready; and
- store durable files under the configured `APP_DATA_PATH`.

The workflow defaults to build context `.` and `./Dockerfile`. Override these
with repository variables `DOCKER_BUILD_CONTEXT` and `DOCKERFILE_PATH`.

## Required GitHub configuration

Keep the repository private. Create two protected GitHub Environments with
required reviewers:

### `infrastructure`

Secrets:

| Name | Purpose |
| --- | --- |
| `HCLOUD_TOKEN` | Hetzner Cloud API token with read/write access to the project |
| `GITHUB_RUNNER_ADMIN_TOKEN` | Fine-grained GitHub token scoped to this repository with Administration: write; used only to mint a one-hour runner token |
| `TOFU_STATE_ACCESS_KEY` | S3-compatible state bucket access key |
| `TOFU_STATE_SECRET_KEY` | S3-compatible state bucket secret key |
| `TAILSCALE_AUTH_KEY` | Optional one-off, pre-approved, tagged auth key that enrolls the host and enables Tailscale SSH |

Variables:

| Name | Example/default | Purpose |
| --- | --- | --- |
| `TOFU_STATE_BUCKET` | required | Pre-created versioned and encrypted state bucket |
| `TOFU_STATE_ENDPOINT` | required | S3 API endpoint, including `https://` |
| `TOFU_STATE_REGION` | `fsn1` | S3 signing region |
| `HCLOUD_SERVER_NAME` | `production-app` | Server, runner, and resource prefix |
| `HCLOUD_SERVER_TYPE` | `cx23` | Hetzner server type; amd64 and arm64 are supported |
| `HCLOUD_LOCATION` | `fsn1` | Hetzner location |
| `HCLOUD_VOLUME_SIZE_GB` | `20` | Persistent Volume size; it cannot be reduced |

The state bucket must support conditional S3 writes because OpenTofu's native
lock file is enabled. The state contains an expired runner registration token
inside historical cloud-init data, so access and version retention still need
to be restricted.

### `production`

Secret:

| Name | Purpose |
| --- | --- |
| `PRODUCTION_ENV_FILE` | Complete multiline environment file passed to the application and stored mode `0600` on the host |

Variables:

| Name | Example | Purpose |
| --- | --- | --- |
| `APP_DOMAIN` | `app.example.com` | Public hostname served by Caddy |
| `APP_PORT` | `8080` | Internal application HTTP port |
| `APP_HEALTH_PATH` | `/health` | Readiness endpoint; defaults to `/health` |
| `APP_DATA_PATH` | `/var/lib/app` | Persistent path inside the app container |
| `ACME_EMAIL` | `ops@example.com` | ACME account address used by Caddy |

Set environment deployment branches/tags to protected tags only. Protect
`.github/workflows/**`, `deploy/**`, and `infrastructure/**` with CODEOWNERS or
equivalent branch rules, because a workflow change can control the production
host.

## Provisioning

1. Create the S3-compatible state bucket, enable versioning and encryption, and
   configure the `infrastructure` environment values above.
2. Run **Infrastructure** with operation `plan` and review its output.
3. Run it again with operation `apply` and approve the environment gate.
4. Copy `server_ipv4` from the job summary and create an A record for
   `APP_DOMAIN`.
5. Wait until the new `production-app` runner is online in repository settings.

For disaster recovery, select `replace_server` on an Infrastructure plan,
review the forced replacement, then run the approved apply with the same
selection. Infrastructure and application deployments share one concurrency
lock, so a release cannot start while the host is being replaced. The protected
Primary IP and Volume are retained. If Tailscale is enabled, supply a fresh
one-off key before applying the replacement.

### Optional Tailscale SSH

To enable private emergency access, create a one-off, pre-approved Tailscale
auth key carrying a restricted server tag and save it as `TAILSCALE_AUTH_KEY`
before the infrastructure apply. Cloud-init installs Tailscale, enrolls the
server, and enables Tailscale SSH. The public Hetzner firewall still does not
open port 22.

Define a tailnet access policy that grants only the intended administrators SSH
access to this server tag, preferably with check mode for privileged access.
Tailscale SSH does not grant access merely because it is enabled on the host;
the tailnet network and SSH policy must both allow it.

The auth key is removed from the host after bootstrap and a one-off key revokes
itself after use. Like the GitHub runner token, it remains in historical
OpenTofu state/cloud-init values, so protect state access. Generate a fresh key
before a server replacement. Leaving `TAILSCALE_AUTH_KEY` unset skips Tailscale
entirely.

The infrastructure workflow runs on GitHub-hosted infrastructure. It therefore
can create or replace the production server even when the production runner is
offline. A replacement reuses the protected Primary IP and Volume and registers
the same runner name with `--replace`.

`prevent_destroy` and Hetzner deletion protection intentionally stop OpenTofu
from deleting the Primary IP or Volume. Removing either requires a separate,
explicitly reviewed change and disabling provider-side protection.

## Releasing and rollback

Create and publish a stable GitHub Release whose tag is exactly
`vMAJOR.MINOR.PATCH`. The tag's commit must belong to the protected default
branch. Drafts and prereleases do not deploy.

The release workflow builds and pushes these tags:

- `ghcr.io/OWNER/REPOSITORY:vMAJOR.MINOR.PATCH`
- `ghcr.io/OWNER/REPOSITORY:sha-FULL_COMMIT`

Production receives the manifest digest (`@sha256:...`), not either mutable
tag. After approval, the local runner recreates the stack and waits up to 120
seconds for the internal health endpoint. Failure leaves the unhealthy version
in place and marks the workflow failed; there is no automatic rollback.

To roll back, run **Redeploy release**, enter a previously published stable tag,
and approve the production gate. The workflow resolves that tag to its digest
before it reaches the production runner.

Current deployment metadata is written to:

```text
/srv/app/deployments/current.json
```

## Security and recovery boundaries

- No pull-request or build job runs on the production runner.
- The runner's membership in the Docker group is effectively host-level access;
  only trusted maintainers may approve or modify production workflows.
- GHCR login uses the job token and a temporary Docker configuration that is
  removed after each deploy.
- There is deliberately no arbitrary-command operations workflow.
- Host recovery uses optional Tailscale SSH or Hetzner Console/Rescue. There is
  no public inbound SSH rule.
- The Hetzner Volume is persistence, not backup. Server backups do not include
  attached Volumes. Off-host backup and restore automation is outside v1.
- Database migration coordination, blue-green deployment, replicas, staging,
  external monitoring, and automatic rollback are outside v1.

## Local checks

Install OpenTofu, ShellCheck, Docker, and Docker Compose, then run:

```sh
tofu -chdir=infrastructure fmt -check -recursive
tofu -chdir=infrastructure init -backend=false
tofu -chdir=infrastructure validate
shellcheck deploy/deploy.sh infrastructure/files/bootstrap.sh
APP_IMAGE='ghcr.io/example/example@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' \
  APP_DOMAIN=example.com APP_PORT=8080 APP_DATA_PATH=/data \
  docker compose -f deploy/compose.yaml config --quiet
```
