# Microshop — Docker, Kubernetes, CI/CD and Security

This document explains how Microshop is containerized, deployed, secured and
released. The application code and behaviour were not changed; the work is in
Dockerfiles, Compose, Kubernetes manifests, secrets handling, the registry and
the GitHub Actions pipeline.

## 1. Architecture

| Component | Port | Responsibility | Data |
|---|---:|---|---|
| gateway | 8080 | Single entry point, JWT auth, serves the frontend | Redis |
| user-service | 3001 | Users, login, admin seed | `users_db`, Redis |
| product-service | 3002 | Product catalogue and stock | `products_db`, Redis |
| order-service | 3003 | Orders; calls product-service to reserve stock | `orders_db`, Redis |
| notification-service | 3004 | Consumes Redis Streams events, stores notifications | `notifications_db`, Redis |
| PostgreSQL | 5432 | One instance, one database per service | PVC / Docker volume |
| Redis | 6379 | Cache, rate limiting, token blacklist, event stream | PVC / Docker volume |

```mermaid
flowchart LR
  Browser -->|only public entry| Gateway[gateway :8080]
  Gateway --> User[user-service :3001]
  Gateway --> Product[product-service :3002]
  Gateway --> Order[order-service :3003]
  Gateway --> Notification[notification-service :3004]
  Order --> Product
  User --> PG[(PostgreSQL)]
  Product --> PG
  Order --> PG
  Notification --> PG
  Gateway --> Redis[(Redis)]
  User --> Redis
  Product --> Redis
  Order --> Redis
  Notification --> Redis
```

Design decisions:

- Only the gateway is reachable from outside. Services, PostgreSQL and Redis
  are internal in both Compose and Kubernetes.
- Each service keeps its own database. One PostgreSQL instance is used for
  local simplicity, with `users_db`, `products_db`, `orders_db` and
  `notifications_db` created by the init SQL.
- The same images and the same secret-file entrypoint are used in Compose and
  Kubernetes, so local and cluster behaviour stay close.
- Images are tagged with the full git commit SHA, never only `latest`, so a
  deployment can always be traced back to exact code.
- Stateless services run 2 replicas in Kubernetes. PostgreSQL and Redis run
  1 replica with persistent volumes in this local setup.

## 2. Run with Docker Compose

Prerequisites: Docker with Compose v2, git, Node.js for the test script.

```bash
git clone https://github.com/moahmedzaghloula/Micro-service-project-route.git
cd Micro-service-project-route
./scripts/generate-secrets.sh
docker compose up -d --build
curl http://localhost:8080/api/health
```

Open http://localhost:8080. Admin email is `admin@shop.local`; the generated
admin password is in `secrets/admin_password.txt` on your machine. It is not
printed in this document and must not be committed.

Useful commands:

```bash
docker compose ps
docker compose logs -f gateway
docker compose down        # stop, keep data volumes
docker compose down -v     # stop and delete data volumes (resets admin seed)
```

### Tests

The integration tests also check PostgreSQL, Redis and direct
product-service access, so they use a test override that publishes those ports
on loopback only:

```bash
docker compose -f docker-compose.yml -f docker-compose.test.yml up -d --build
./scripts/test.sh
docker compose -f docker-compose.yml -f docker-compose.test.yml down
```

The normal stack does not load the test override. In the normal stack only
gateway port 8080 is published.

### Compose hardening

- Multi-stage Dockerfiles on `node:22-alpine`; production dependencies only.
- Runtime images remove npm, npx, corepack and yarn. The app only needs
  `node`, and removing package managers also removed the vulnerable bundled
  npm packages that Trivy reported in the base image.
- `apk upgrade` in the runtime stage so Alpine fixes are included.
- Read-only root filesystem, `/tmp` tmpfs, `no-new-privileges`, all Linux
  capabilities dropped except `DAC_OVERRIDE`, `SETUID` and `SETGID`, which the
  entrypoint needs to read host-owned secret files and then drop to the
  non-root `node` user with `su-exec`. The application process runs as `node`.
- Healthchecks on every container, `restart: unless-stopped`, CPU/memory
  limits and log rotation.
- Networks: `edge` (gateway only), `app` (internal: gateway, services,
  Redis), `data` (internal: services, PostgreSQL). The gateway cannot reach
  PostgreSQL directly.

## 3. Run on Kubernetes

The manifests in `k8s/` use Kustomize. They include namespace, ServiceAccount,
PostgreSQL, Redis, the 5 app services, Ingress, NetworkPolicies, HPAs and
PodDisruptionBudgets.

### Local cluster with kind and local images

```bash
kind create cluster --name microshop --image kindest/node:v1.31.0
for s in gateway user-service product-service order-service notification-service; do
  docker build -f "services/$s/Dockerfile" -t "microshop/$s:local" .
  kind load docker-image "microshop/$s:local" --name microshop
done
./scripts/generate-secrets.sh
./scripts/create-k8s-secret.sh
kubectl apply -k k8s/
kubectl -n microshop get deployments,pods,svc,ingress
kubectl -n microshop port-forward svc/gateway 8080:8080
curl http://localhost:8080/api/health
```

The Ingress is for host `microshop.local` with the nginx ingress class. On a
local kind cluster without an ingress controller, use port-forward as above.
On a real cluster with ingress-nginx installed, point `microshop.local` (or
your real domain) at the ingress address.

### Deploy the private GHCR images

`deploy/ghcr/` is a Kustomize overlay that replaces the local images with the
private GHCR images, adds `imagePullSecrets` to the ServiceAccount and sets
`imagePullPolicy: Always`. It lives outside `k8s/` because an overlay inside
the base directory causes a Kustomize cycle error.

```bash
docker login ghcr.io -u moahmedzaghloula
kubectl -n microshop create secret generic ghcr-pull-secret \
  --type=kubernetes.io/dockerconfigjson \
  --from-file=.dockerconfigjson="$HOME/.docker/config.json" \
  --dry-run=client -o yaml | kubectl apply -f -
./scripts/create-k8s-secret.sh
kubectl apply -k deploy/ghcr/
kubectl -n microshop rollout status deployment/gateway
kubectl -n microshop get pods
```

### Kubernetes hardening

- Namespace Pod Security labels: enforce `baseline`, warn/audit `restricted`.
- App pods run as uid 1000, `runAsNonRoot`, seccomp `RuntimeDefault`,
  `allowPrivilegeEscalation: false`, read-only root filesystem, drop `ALL`
  capabilities, no automounted service-account token.
- PostgreSQL runs as uid 70 and Redis as uid 999, also non-root with
  read-only root filesystems and only the writable paths they need.
- Readiness and liveness probes on every workload, resource requests and
  limits on every container.
- 2 replicas for gateway and each service, HPA 2–5 replicas at 70% CPU
  (needs metrics-server to scale), PodDisruptionBudget `minAvailable: 1`.
- NetworkPolicies: default deny ingress and egress, then allow only DNS and
  the exact service-to-service traffic in the architecture diagram.
  PostgreSQL accepts traffic only from the 4 database services; Redis only
  from gateway and the 4 services; services accept traffic only from the
  gateway (product-service also from order-service).
- Secrets are mounted as files under `/run/secrets` with mode `0440`; each
  pod receives only the secret keys it needs.

## 4. Secrets

Secrets are: PostgreSQL password, Redis password, JWT secret, internal
service token and admin password.

- `./scripts/generate-secrets.sh` creates strong random values with
  `openssl rand -hex` in the git-ignored `secrets/` folder, mode `600`.
  Existing secrets are kept on rerun; `FORCE=1` rotates them, after which the
  database volume/PVC and admin seed must be recreated.
- No secret is in git, in image layers, or as a plain-text value in Compose or
  Kubernetes YAML. Compose uses Docker secrets; Kubernetes uses a Secret
  created by `scripts/create-k8s-secret.sh` from the local files.
- The shared `docker/entrypoint.sh` reads `*_FILE` variables at container
  start and exports what the app expects, including building `DATABASE_URL`
  and `REDIS_URL` from the password files. Hex secrets avoid URL-encoding
  problems in those URLs.
- In Compose the entrypoint starts as root only to read host-owned secret
  files, then drops to `node`. In Kubernetes the pod already starts as uid
  1000 and the entrypoint execs the app directly.
- GitHub Actions receives credentials only from GitHub Secrets. The manual
  deploy job needs `KUBE_CONFIG` (base64 kubeconfig), `GHCR_TOKEN`,
  `POSTGRES_PASSWORD`, `REDIS_PASSWORD`, `JWT_SECRET`, `INTERNAL_TOKEN` and
  `ADMIN_PASSWORD`. CI generates throwaway secrets for its own test stack.
- Production: do not create the Kubernetes Secret from local files. Use
  Sealed Secrets, External Secrets Operator with a cloud secret manager, or
  HashiCorp Vault, with rotation and audit. Keep the same `/run/secrets`
  file contract so the images do not change.

Note on admin seeding: the admin user is inserted with
`ON CONFLICT (email) DO NOTHING`. Changing `ADMIN_PASSWORD` after the
database volume/PVC exists does not change the existing admin password; use a
fresh volume/PVC or update the user in the database.

## 5. Private registry

Images are published to GitHub Container Registry as private packages:

```text
ghcr.io/moahmedzaghloula/microshop-gateway:<git-sha>
ghcr.io/moahmedzaghloula/microshop-user-service:<git-sha>
ghcr.io/moahmedzaghloula/microshop-product-service:<git-sha>
ghcr.io/moahmedzaghloula/microshop-order-service:<git-sha>
ghcr.io/moahmedzaghloula/microshop-notification-service:<git-sha>
```

- Docker pulls after `docker login ghcr.io`.
- Kubernetes pulls with the `ghcr-pull-secret` imagePullSecret.
- CI pushes with the workflow `GITHUB_TOKEN` (`packages: write`). Each package
  must allow this repository under Package settings → Manage Actions access
  with Write role, and visibility must stay Private.
- Images are signed with cosign keyless signing in CI, and an SPDX SBOM is
  generated per image and uploaded with the security reports artifact.

## 6. CI/CD pipeline

`.github/workflows/ci-cd.yml` runs on push to `main`, on pull requests, and
manually with an optional deploy input.

1. **Secret scan** — gitleaks over the full history.
2. **Dockerfile and Kubernetes validation** — hadolint on all Dockerfiles;
   kubeconform strict validation of `k8s/` and `deploy/ghcr/` output.
3. **Build, test, scan and push**
   - generate ephemeral CI secrets;
   - start the Compose test stack and wait for `/api/health`;
   - run `scripts/test.sh` (21 integration tests);
   - build the 5 SHA-tagged images;
   - Trivy filesystem/dependency scan;
   - Trivy image scans, failing on fixable HIGH/CRITICAL findings;
   - generate SBOMs and upload security reports as an artifact;
   - on non-PR events only: log in to GHCR, push the 5 images, sign with
     cosign. Push happens only after tests and scans pass.
4. **Deploy to Kubernetes** — manual trigger only (`workflow_dispatch` with
   `deploy: true`), environment `production`. It reads kubeconfig and app
   secrets from GitHub Secrets, creates the namespace, app Secret and GHCR
   pull secret, rewrites the overlay tag to the current commit SHA, applies
   `deploy/ghcr/` and waits for rollouts.

`.github/workflows/codeql.yml` runs CodeQL JavaScript/TypeScript analysis with
the `security-extended` query suite on push, pull request and weekly.
`.github/dependabot.yml` opens weekly update PRs for GitHub Actions, npm and
Docker base images.

## 7. Security tooling

| Tool | Where | Gate |
|---|---|---|
| gitleaks | CI secret-scan job | Fails if a secret is committed |
| hadolint | CI validation job | Fails on Dockerfile warnings or worse |
| kubeconform | CI validation job | Strict schema validation, Kubernetes 1.31 |
| CodeQL | Separate workflow | `security-extended` queries |
| Trivy filesystem | CI build job | Fixable HIGH/CRITICAL fails |
| Trivy images | CI build job | Fixable HIGH/CRITICAL fails, blocks push |
| Syft SBOM | CI build job | SPDX JSON per image, artifact |
| cosign | CI build job | Keyless signature per pushed image |
| Dependabot | GitHub | Weekly Actions/npm/Docker updates |

The Trivy gate is proven both ways: an earlier run failed at the image scan
step on fixable HIGH/CRITICAL findings in the bundled npm of the base image
and nothing was pushed; after hardening the runtime images, all 5 image
reports show `Total: 0 (HIGH: 0, CRITICAL: 0)` and the pipeline pushed and
signed the images. See `docs/evidence/security-scan.txt` and
`docs/evidence/github-actions.txt`.

Test-only fixture passwords in `tests/e2e.test.js` are allowlisted in
`.gitleaks.toml`; they are not real credentials. Real defaults were removed
from the README, frontend hint, local run script and tests, which now read
generated secret files or environment variables.

## 8. Docker Compose vs Kubernetes

| Topic | Docker Compose | Kubernetes |
|---|---|---|
| Purpose | Local development and CI test stack | Cluster deployment, scaling, self-healing |
| Entry point | Gateway port 8080 published | Ingress `microshop.local`, or port-forward locally |
| Internal traffic | Internal Docker networks `app` and `data` | ClusterIP services + NetworkPolicies |
| Replicas | 1 container per service | 2 replicas per stateless service, HPA 2–5 |
| Health | Docker healthchecks, `depends_on` conditions | Readiness/liveness probes |
| Restarts | `restart: unless-stopped` | Deployment controller replaces failed pods |
| Secrets | Docker secrets from local files | Kubernetes Secret mounted as files |
| Storage | Named volumes | PersistentVolumeClaims |
| Images | Built locally or pulled by env override | Private GHCR images via imagePullSecret |
| Updates | Recreate containers | Rolling updates with PDB protection |
| Resource limits | `mem_limit`, `cpus` | Requests and limits per container |

## 9. Evidence

Proof logs are kept in `docs/evidence/`:

- `docker-compose-status.txt` — Compose containers healthy, health JSON,
  published ports.
- `compose-tests.txt` — 21/21 integration tests on Compose.
- `kubernetes-status.txt` — deployments, pods, GHCR images, services,
  Ingress, HPAs and NetworkPolicies on kind.
- `github-actions.txt` — successful CI/CD and CodeQL runs.
- `security-scan.txt` — Trivy reports from the CI artifact and SBOM list.
- `ghcr-images.txt` — private GHCR images pulled by SHA tag with digests.

Screenshots for submission should show the same four things: healthy stack
health response, successful pipeline run, private registry packages, and the
security scan report. Never screenshot secret values, tokens or the admin
password.

## 10. Troubleshooting notes

- **Tests cannot reach PostgreSQL/Redis:** the test override must also attach
  those services to a non-internal network; Docker cannot publish ports from
  internal-only networks. The override does this on loopback only.
- **Secret permission denied in CI:** Compose secret `uid`/`gid`/`mode` fields
  are ignored outside Swarm. The entrypoint reads secrets as root with
  `DAC_OVERRIDE`, then drops to `node`; the app process is non-root.
- **Redis `Invalid URL` in Kubernetes:** Kubernetes service-link environment
  variables inject `REDIS_PORT=tcp://...`. All deployments set
  `enableServiceLinks: false` and explicit numeric ports.
- **Service databases missing in Kubernetes:** PostgreSQL init needs its
  default Unix socket directory `/var/run/postgresql`. Do not override
  `unix_socket_directories` to `/tmp`; the entrypoint init scripts then fail
  and the databases are never created.
- **Kustomize cycle error:** keep overlays outside the base directory
  (`deploy/ghcr/`, not `k8s/overlays/ghcr/`).
- **GHCR push 403 from Actions:** the package was created by a personal
  token. Add the repository with Write role under each package's Manage
  Actions access, and keep visibility Private.
- **Admin password change has no effect:** the admin is seeded once per
  database volume/PVC; reset the volume/PVC or update the database row.
