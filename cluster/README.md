# k3s cluster on the Mac mini

Everything in this folder is part of the nix-darwin configuration deployed by
comin on `Aarons-Mac-Mini`.

## Layout

- `k3s-system.nix`, `k3s-vm.nix`, `shuttle.nix` — NixOS guest for the k3s node.
  The guest runs on Apple's Virtualization.framework (`virtualisation.vz` /
  vzvm), boots from an uncompressed NixOS kernel, and persists state on a raw
  virtio disk mounted at `/nix` (configured as `/var/lib/k3s-vm/k3s-data.img`).
  k3s' data dir is `/nix/var/lib/rancher/k3s`; all app volumes and the build
  PostgreSQL data live under `/nix/var/lib/k3s-volumes/`.
- `darwin.nix` — nix-darwin module (`services.k3sCluster`). It enables the
  `nix.linux-builder`, starts the k3s guest with launchd, exposes loopback ports
  to it, and defines `k3s-cluster-sync`.
- `manifests/` — namespaces, Traefik routes/middlewares, the root portal, and
  the `build` namespace PostgreSQL.
- Each project repo owns its `deploy/helm/` chart and its nix2container `image`
  Flake output (`nix run .#image.copyToK3s`).

## Networking

vzvm forwards host loopback TCP to guest vsock ports, and
`systemd-socket-proxyd` inside the guest forwards those to k3s:

| Host loopback | Guest vsock | Guest TCP | Purpose |
| --- | --- | --- | --- |
| `127.0.0.1:16443` | `vsock:16443` | `127.0.0.1:6443` | k3s API (kubeconfig rewritten to 16443) |
| `127.0.0.1:12222` | `vsock:22` | sshd-vsock | image import SSH (`root` with `/var/lib/k3s-vm/id_ed25519`) |
| `127.0.0.1:18080` | `vsock:18080` | `127.0.0.1:80` | Traefik `web` entrypoint |

`services.tailnetGateway` proxies the whole tailnet root to `127.0.0.1:18080`,
so Traefik sees the unchanged paths and routes them to the project namespaces:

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
| `/` | `default` | `portal:80` |

## Comin sync

`darwin.nix` sets `services.comin.postDeploymentCommand` to kickstart
`org.nixos.k3s-cluster-sync` (also `RunAtLoad`, restart-on-failure). The sync
script waits for the guest kubeconfig on `/var/lib/k3s-vm/share/kubeconfig`,
writes root and user kubeconfigs, applies the manifests and secrets, then runs
each project's `deploy/deploy.sh` as `dispe`.

Each deploy script:

1. `nix run .#image.copyToK3s` builds the aarch64-linux nix2container image with
   the Nix Linux builder, exports it to a docker archive, and imports it into
   the guest's containerd namespace over SSH — no registry is involved.
2. `helm upgrade --install` rolls the project namespace to the imported image.

The k3s guest itself is built lazily by the `k3s-vm` launchd service from the
flavoured `clusterSource` copy in the store, because the guest closure is
aarch64-linux and can only be built after the Linux builder has started.

## Secrets

The sync script creates:

- `build/postgres-credentials` — generated once at
  `/var/lib/k3s-vm/secrets/postgres-password` (`POSTGRES_USER=build`,
  `POSTGRES_DB=build`).
- `tutor/tutor-env` — from `/Users/dispe/.config/tutor/env`.
- `yomifin/yomifin-token` — from `/Users/dispe/.config/yomifin-ocr/token`.

## Build namespace PostgreSQL

PostgreSQL runs in the `build` namespace with a hostPath PV at
`/nix/var/lib/k3s-volumes/build-postgres` on the VM's persistent disk:

```sh
kubectl -n build get pods
kubectl -n build exec deploy/postgres -- psql -U build -d build
```

## Notes and limitations

- The tutor speech gateway is macOS/MLX-only; the Linux container runs with
  `TUTOR_SPEECH_AUTOSTART=false` and no Python venv, so `/api/health` and the
  deck/LLM features work while local speech exercises are unavailable.
- YomiFin OCR uses the Linux/Arm64 `yomitoku` engine and upscale uses CPU
  PyTorch. Their `uv` virtualenvs and model weights are created inside the
  `yomifin-ocr-data` / `yomifin-upscale-data` PVs on first start (slow first
  boot, needs outbound network). Update the Jellyfin plugin sidecar URLs to
  `https://aarons-mac-mini.tail7c1ddb.ts.net/yomifin/ocr` and
  `https://aarons-mac-mini.tail7c1ddb.ts.net/yomifin/upscale`.
- App volumes start empty (fresh hostPath directories). Existing SQLite/JSON
  data from the old launchd services was not migrated automatically; copy it
  into the matching `/nix/var/lib/k3s-volumes/<app>-data` directory inside the
  VM if needed.
- The old per-user launchd agents (`dev.tutor.serve`, etc.) are removed by the
  activation script on the next deploy.
