# k3s cluster on home-server

Everything in this folder is part of the NixOS configuration deployed by comin on
`home-server`. The cluster used to run in an aarch64 NixOS guest VM on
`Aarons-Mac-Mini`; it now runs natively on the host.

## Layout

- `nixos.nix` — NixOS module (`services.k3sCluster`). It enables `services.k3s`
  as a server, moves the packaged Traefik Service (and its ServiceLB hostPort)
  to loopback-side ports, and defines `k3s-cluster-sync`, the unit that applies
  the manifests, creates the secrets and runs every project's deploy script.
- `manifests/` — namespaces, Traefik routes/middlewares, the root portal, and
  the `build` namespace PostgreSQL.

Each project repo owns its `deploy/helm/` chart and its nix2container `image`
Flake output (`nix run .#image.copyToK3s` builds x86_64-linux images on this
host and imports them into k3s containerd).

## Networking

The host runs k3s directly, so Traefik publishes through ServiceLB on host
ports instead of through a VM's vsock forwards:

| Host port | Purpose |
| --- | --- |
| `127.0.0.1:18080` | Traefik `web` entrypoint (k3s Service port, moved by the `traefik-ports` HelmChartConfig) |
| `127.0.0.1:18443` | Traefik `websecure` entrypoint |

Caddy (`services.tailnetGateway`, see `hosts/home-server/media.nix`) owns
`:80`/`:443` and proxies the project paths to Traefik unchanged via
`services.tailnetGateway.pathRoutes`, so Traefik sees the original prefixes and
routes them to the project namespaces:

| Path | Namespace | Service |
| --- | --- | --- |
| `/tutor` | `tutor` | `tutor:80` (prefix stripped) |
| `/garment-lab` | `garment-lab` | `garment-lab:80` (prefix stripped) |
| `/mirage` | `mirage` | `mirage:80` (prefix stripped) |
| `/datum` | `datumcad` | `datumcad:80` (prefix stripped) |
| `/kiln` | `kiln` | `kiln:80` (prefix stripped) |
| `/mediarium` | `mediarium` | `mediarium:80` (`URL_BASE=/mediarium`) |
| `/yomifin/ocr` | `yomifin` | `yomifin-ocr:80` (prefix stripped) |
| `/yomifin/upscale` | `yomifin` | `yomifin-upscale:80` (prefix stripped) |
| `/` | `default` | `portal:80` (inside Traefik only; Caddy serves its own landing page at `/`) |

The paths are served on `https://home-server.tail7c1ddb.ts.net` and on
`https://home.home.arpa`.

## Comin sync

`nixos.nix` sets `services.comin.postDeploymentCommand` to `k3s-cluster-sync`,
and the same unit runs at boot (`multi-user.target`). The script waits for
`/etc/rancher/k3s/k3s.yaml`, copies it to the user's `~/.kube/k3s.yaml`, waits
for the API, seeds empty hostPath volumes from `services.k3sCluster.migrationSource`
(if set), applies the manifests and secrets, then runs each project's
`deploy/deploy.sh` as `dispe`.

Each deploy script:

1. `nix run .#image.copyToK3s` builds the x86_64-linux nix2container image and
   imports it into containerd. On this host there is no guest to ssh into, so
   the app talks to the local k3s containerd instead (the sync exports
   `K3S_LOCAL=1` and `K3S_IMPORT_CMD`, and `dispe` has a passwordless sudo rule
   for that single `k3s-image-import` wrapper) — no registry is involved.
2. `helm upgrade --install` rolls the project namespace to the imported image.

## Secrets

The sync script creates:

- `build/postgres-credentials` — generated once at
  `/var/lib/k3s/secrets/postgres-password` (`POSTGRES_USER=build`,
  `POSTGRES_DB=build`).
- `<project>/postgres-credentials` — for `tutor`, `mirage` and `kiln`:
  `DATABASE_URL` pointing at the per-project database in the shared `build`
  PostgreSQL instance (`postgres.build.svc.cluster.local:5432/<project>`).
  The sync script also creates those databases if they do not exist.
- `yomifin/yomifin-token` — from `~/.config/yomifin-ocr/token`.

`tutor/tutor-env` is created from `~/.config/tutor/env` when that file exists.

## PostgreSQL databases

Each app that needs a database gets its own database named after the project
(`tutor`, `mirage`, `kiln`) in the `build` PostgreSQL deployment.
Apps read their connection settings from `DATABASE_URL` (or an app-specific
override such as `TUTOR_DATABASE_URL`, `MIRAGE_DATABASE_URL`,
`KILN_DATABASE_URL`) and apply their own SQL migrations at startup. Running the
same schema against another cluster only requires setting that variable to the
cluster's PostgreSQL URL.

## Persistent volumes

Every volume is a static hostPath PV under `/var/lib/k3s-volumes`:

| Path | Used by |
| --- | --- |
| `/var/lib/k3s-volumes/tutor-data` | `tutor` chart |
| `/var/lib/k3s-volumes/mirage-data` | `mirage` chart |
| `/var/lib/k3s-volumes/kiln-data` | `kiln` chart |
| `/var/lib/k3s-volumes/mediarium-data` | `mediarium` chart |
| `/var/lib/k3s-volumes/build-postgres` | `manifests/10-postgres.yaml` |

## GPU workloads (hybrid with native macOS services)

Linux containers cannot use the Mac's Metal GPU, so the MLX/MPS workloads stay
native on macOS (`hosts/Aarons-Mac-Mini`) while their pods route to them. The
sync passes the Mac's LAN address as `K3S_HOST_GATEWAY`, which the charts use
for `host.k3s.internal`:

- `tutor` — the MLX speech gateway runs natively as `org.nixos.tutor-speech` on
  `0.0.0.0:4319`; the pod reaches it at `http://host.k3s.internal:4319`.
- `yomifin` — the OCR (`:8646`) and upscale (`:8643`) sidecars stay native
  launchd services; the `yomifin` release creates Services + Endpoints pointing
  at the host gateway, exposed at `/yomifin/ocr` and `/yomifin/upscale`.

## Migration history

The cluster was moved from the Mac mini in one cutover (commit that introduced
this file). The old guest's volumes were exported from
`/nix/var/lib/k3s-volumes` in the VM, extracted to
`/home/dispe/k3s-migration` on home-server and seeded into
`/var/lib/k3s-volumes` by the first sync (`services.k3sCluster.migrationSource`).
The VM's data image is still on the Mac at `/var/lib/k3s-vm/k3s-data.img` for
rollback; the k3s guest configuration itself was removed from this repo.

Istio (`istio-base`/`istiod`/`istio-ingress` 1.32.2) had been installed by hand
on the old cluster and was not part of the declarative setup, so it was not
migrated.
