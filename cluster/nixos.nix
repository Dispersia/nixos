# NixOS side of the cluster folder: single-node k3s on the host itself.
#
# k3s used to run inside an aarch64 NixOS guest VM on the Mac mini. It now runs
# as a plain systemd service on home-server, so the node is the host: images are
# built locally for x86_64-linux by each project's `image.copyToK3s` app and
# imported straight into containerd.
#
# Caddy (services.tailnetGateway) already owns :80/:443, so the k3s Traefik
# entrypoints are moved to :18080/:18443 and the gateway proxies the project
# paths (/tutor, /mirage, ...) to them. Everything else is applied by the sync
# service below after every comin deployment (and at boot).
{
  config,
  lib,
  pkgs,
  username,
  ...
}:
let
  cfg = config.services.k3sCluster;
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;

  home = config.users.users.${username}.home;
  dataRoot = "/var/lib/k3s-volumes";
  secretsDir = "/var/lib/k3s/secrets";
  kubeconfigRoot = "/etc/rancher/k3s/k3s.yaml";
  kubeconfigUser = "${home}/.kube/k3s.yaml";

  # A named store path keeps the manifest directory as an explicit closure
  # dependency of the sync script (plain ./manifests inside the flake source
  # path is not tracked and can be collected by GC).
  manifests = builtins.path {
    path = ./manifests;
    name = "k3s-cluster-manifests";
  };

  # Project checkouts on this host. Each one owns its `deploy/helm` chart and
  # its `image.copyToK3s` flake output.
  projectDirs = {
    yomifin = "${home}/development/yomifin";
    garment-lab = "${home}/development/garment_lab";
    tutor = "${home}/development/tutor";
    mirage = "${home}/development/mirage";
    mediarium = "${home}/development/mediarium";
    datumcad = "${home}/development/DatumCAD";
    kiln = "${home}/development/kiln";
  };

  # Projects that keep their application state in PostgreSQL. Each one gets a
  # database named after the project in the shared `build` PostgreSQL instance
  # and a `postgres-credentials` secret (DATABASE_URL) in its own namespace.
  postgresProjects = [
    "tutor"
    "mirage"
    "kiln"
  ];

  # Importing an image needs containerd's socket, which is root-only. Instead of
  # running the project deploy scripts as root, the user gets one narrow
  # passwordless sudo rule for this wrapper.
  imageImport = pkgs.writeShellScriptBin "k3s-image-import" ''
    set -euo pipefail
    exec ${config.services.k3s.package}/bin/k3s ctr -n k8s.io images import -
  '';

  sync = pkgs.writeShellApplication {
    name = "k3s-cluster-sync";
    runtimeInputs = [
      pkgs.kubectl
      pkgs.kubernetes-helm
      pkgs.coreutils
      pkgs.gnused
      pkgs.gnugrep
      pkgs.openssl
      pkgs.findutils
      pkgs.util-linux
    ];
    text = ''
      set -euo pipefail

      DATA_ROOT=${lib.escapeShellArg dataRoot}
      SECRETS_DIR=${lib.escapeShellArg secretsDir}
      KUBECONFIG_ROOT=${lib.escapeShellArg kubeconfigRoot}
      KUBECONFIG_USER=${lib.escapeShellArg kubeconfigUser}
      K3S_USER=${lib.escapeShellArg cfg.user}
      HOME_USER=${lib.escapeShellArg home}
      MANIFESTS=${lib.escapeShellArg (toString manifests)}
      STAGING=${lib.escapeShellArg (if cfg.migrationSource == null then "" else cfg.migrationSource)}
      GPU_HOST=${lib.escapeShellArg cfg.gpuSidecarHost}
      IMPORT_CMD=${lib.escapeShellArg "${imageImport}/bin/k3s-image-import"}
      # /run/current-system/sw/bin/sudo is the unwrapped store copy; the setuid
      # wrapper lives in the security wrapper directory.
      K3S_SUDO=${lib.escapeShellArg "${config.security.wrapperDir}/sudo"}
      USER_PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${cfg.user}/bin:/nix/var/nix/profiles/default/bin"

      LOCK_DIR=/run/k3s-cluster-sync.lock
      while ! mkdir "$LOCK_DIR" 2>/dev/null; do
        if [ -n "$(find "$LOCK_DIR" -maxdepth 0 -mmin +30 2>/dev/null || true)" ]; then
          rm -rf "$LOCK_DIR"
          continue
        fi
        sleep 2
      done
      trap 'rm -rf "$LOCK_DIR"' EXIT

      echo "==> waiting for the k3s kubeconfig"
      for _ in $(seq 1 300); do
        if [ -s "$KUBECONFIG_ROOT" ]; then break; fi
        sleep 2
      done
      if [ ! -s "$KUBECONFIG_ROOT" ]; then
        echo "k3s-cluster: $KUBECONFIG_ROOT did not appear (is k3s.service running?)" >&2
        exit 1
      fi

      mkdir -p "$(dirname "$KUBECONFIG_USER")"
      install -m 600 "$KUBECONFIG_ROOT" "$KUBECONFIG_USER.tmp"
      chown "$K3S_USER" "$KUBECONFIG_USER.tmp"
      mv "$KUBECONFIG_USER.tmp" "$KUBECONFIG_USER"
      export KUBECONFIG="$KUBECONFIG_ROOT"

      echo "==> waiting for the k3s API"
      api_ready=0
      for _ in $(seq 1 150); do
        if kubectl get nodes >/dev/null 2>&1; then api_ready=1; break; fi
        sleep 2
      done
      if [ "$api_ready" -ne 1 ]; then
        echo "k3s-cluster: API did not become ready" >&2
        exit 1
      fi

      mkdir -p "$SECRETS_DIR"
      chmod 700 "$SECRETS_DIR"
      PG_PASSWORD_FILE="$SECRETS_DIR/postgres-password"
      if [ ! -s "$PG_PASSWORD_FILE" ]; then
        umask 077
        openssl rand -hex 24 > "$PG_PASSWORD_FILE"
      fi
      PG_PASSWORD="$(cat "$PG_PASSWORD_FILE")"

      # Seed the hostPath volumes that helm and the manifests attach, before
      # any pod starts. The staging directory is a one-shot copy of the old
      # Mac cluster volumes; existing non-empty volumes are never overwritten.
      mkdir -p "$DATA_ROOT"
      if [ -d "$STAGING" ]; then
        for volume in tutor-data mirage-data kiln-data mediarium-data build-postgres; do
          if [ -d "$STAGING/$volume" ] && [ -z "$(ls -A "$DATA_ROOT/$volume" 2>/dev/null || true)" ]; then
            echo "==> seeding $volume from $STAGING"
            mkdir -p "$DATA_ROOT/$volume"
            cp -a "$STAGING/$volume/." "$DATA_ROOT/$volume/"
          fi
        done
      fi

      kubectl apply -f "$MANIFESTS/00-namespaces.yaml"

      echo "==> syncing secrets"
      kubectl create secret generic postgres-credentials \
        --namespace build \
        --from-literal=POSTGRES_USER=build \
        --from-literal=POSTGRES_DB=build \
        --from-literal=POSTGRES_PASSWORD="$PG_PASSWORD" \
        --dry-run=client -o yaml | kubectl apply -f -

      for project in ${lib.concatStringsSep " " postgresProjects}; do
        kubectl create secret generic postgres-credentials \
          --namespace "$project" \
          --from-literal=DATABASE_URL="postgres://build:''${PG_PASSWORD}@postgres.build.svc.cluster.local:5432/''${project}?sslmode=disable" \
          --dry-run=client -o yaml | kubectl apply -f -
      done

      TUTOR_ENV="$HOME_USER/.config/tutor/env"
      if [ -f "$TUTOR_ENV" ]; then
        kubectl create secret generic tutor-env \
          --namespace tutor \
          --from-env-file="$TUTOR_ENV" \
          --dry-run=client -o yaml | kubectl apply -f -
      else
        echo "k3s-cluster: no $TUTOR_ENV; tutor will start without its env secret" >&2
      fi

      YOMIFIN_TOKEN="$HOME_USER/.config/yomifin-ocr/token"
      if [ -f "$YOMIFIN_TOKEN" ]; then
        kubectl create secret generic yomifin-token \
          --namespace yomifin \
          --from-file=token="$YOMIFIN_TOKEN" \
          --dry-run=client -o yaml | kubectl apply -f -
      else
        echo "k3s-cluster: no $YOMIFIN_TOKEN; yomifin sidecars will have no auth token" >&2
      fi

      echo "==> applying cluster manifests"
      kubectl apply -f "$MANIFESTS/10-postgres.yaml"

      echo "==> ensuring project postgres databases"
      if ! kubectl -n build rollout status deployment/postgres --timeout=5m; then
        echo "k3s-cluster: postgres deployment did not become ready" >&2
        exit 1
      fi
      printf "ALTER ROLE build WITH PASSWORD '%s';\n" "$PG_PASSWORD" | kubectl -n build exec -i deploy/postgres -c postgres -- psql -U build -d postgres -v ON_ERROR_STOP=1
      for project in ${lib.concatStringsSep " " postgresProjects}; do
        kubectl -n build exec deploy/postgres -c postgres -- sh -c "psql -U build -d postgres -tAc \"SELECT 1 FROM pg_database WHERE datname='$project'\" | grep -q 1 || createdb -U build '$project'"
      done

      crds_ready=0
      for _ in $(seq 1 150); do
        if kubectl get crd ingressroutes.traefik.io >/dev/null 2>&1 \
          && kubectl get crd middlewares.traefik.io >/dev/null 2>&1; then
          crds_ready=1
          break
        fi
        sleep 2
      done
      if [ "$crds_ready" -ne 1 ]; then
        echo "k3s-cluster: Traefik CRDs did not appear" >&2
        exit 1
      fi
      kubectl apply -f "$MANIFESTS/20-portal.yaml"
      kubectl apply -f "$MANIFESTS/30-traefik-routes.yaml"

      echo "==> syncing project deployments"
      export KUBECONFIG="$KUBECONFIG_USER"
      export K3S_LOCAL=1
      export K3S_DATA_ROOT="$DATA_ROOT"
      export K3S_HOST_GATEWAY="$GPU_HOST"
      export K3S_IMPORT_CMD="$IMPORT_CMD"
      export K3S_SUDO="$K3S_SUDO"
      export PATH="$USER_PATH"

      failed=()
      deploy_project() {
        local name="$1"
        local dir="$2"
        if [ ! -f "$dir/deploy/deploy.sh" ]; then
          echo "==> skipping $name: $dir/deploy/deploy.sh not found"
          return 0
        fi
        echo "==> deploying $name from $dir"
        if ! runuser -u "$K3S_USER" -- env \
            HOME="$HOME_USER" \
            USER="$K3S_USER" \
            PATH="$PATH" \
            KUBECONFIG="$KUBECONFIG" \
            K3S_LOCAL="$K3S_LOCAL" \
            K3S_DATA_ROOT="$K3S_DATA_ROOT" \
            K3S_HOST_GATEWAY="$K3S_HOST_GATEWAY" \
            K3S_IMPORT_CMD="$K3S_IMPORT_CMD" \
            K3S_SUDO="$K3S_SUDO" \
            bash "$dir/deploy/deploy.sh"; then
          failed+=("$name")
        fi
      }

      deploy_project yomifin ${lib.escapeShellArg projectDirs.yomifin}
      deploy_project garment-lab ${lib.escapeShellArg projectDirs.garment-lab}
      deploy_project tutor ${lib.escapeShellArg projectDirs.tutor}
      deploy_project mirage ${lib.escapeShellArg projectDirs.mirage}
      deploy_project mediarium ${lib.escapeShellArg projectDirs.mediarium}
      deploy_project datumcad ${lib.escapeShellArg projectDirs.datumcad}
      deploy_project kiln ${lib.escapeShellArg projectDirs.kiln}

      if [ "''${#failed[@]}" -ne 0 ]; then
        echo "k3s-cluster: failed projects: ''${failed[*]}" >&2
        exit 1
      fi
      echo "==> k3s cluster in sync"
    '';
  };
in
{
  options.services.k3sCluster = {
    enable = mkEnableOption "the single-node k3s cluster and its declarative sync";

    user = mkOption {
      type = types.str;
      default = username;
      description = "User that owns the project checkouts and runs deploy scripts.";
    };

    httpPort = mkOption {
      type = types.port;
      default = 18080;
      description = ''
        Loopback port Traefik serves on. The k3s Traefik service is moved here
        because Caddy owns :80/:443 for the tailnet gateway.
      '';
    };

    httpsPort = mkOption {
      type = types.port;
      default = 18443;
      description = "Loopback port for Traefik's HTTPS entrypoint.";
    };

    gpuSidecarHost = mkOption {
      type = types.str;
      default = "192.168.4.45";
      description = ''
        Address the pods use for the Mac mini's native MLX/Metal sidecars
        (tutor speech, yomifin OCR/upscale). It is passed to the deploy scripts
        as K3S_HOST_GATEWAY, which the charts use for `host.k3s.internal`.
      '';
    };

    migrationSource = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/var/lib/k3s-migration";
      description = ''
        Optional directory holding a one-shot copy of the previous cluster's
        hostPath volumes (tutor-data, mirage-data, kiln-data, mediarium-data,
        build-postgres). Empty target volumes are seeded from it on sync.
        This is a runtime path, not a store path: it is read by root at sync
        time and may hold several gigabytes.
      '';
    };
  };

  config = mkIf cfg.enable {
    services.k3s = {
      enable = true;
      role = "server";
      extraFlags = [
        "--write-kubeconfig-mode=0600"
        "--tls-san=127.0.0.1"
      ];

      # Move the packaged Traefik Service (and therefore the ServiceLB hostPort)
      # off :80/:443 so Caddy keeps them. Only the exposed port changes: Traefik
      # keeps listening on its own container port and the web/websecure
      # entrypoint names stay as the IngressRoutes expect.
      manifests.traefik-ports.content = {
        apiVersion = "helm.cattle.io/v1";
        kind = "HelmChartConfig";
        metadata = {
          name = "traefik";
          namespace = "kube-system";
        };
        spec.valuesContent = ''
          ports:
            web:
              exposedPort: ${toString cfg.httpPort}
            websecure:
              exposedPort: ${toString cfg.httpsPort}
        '';
      };
    };

    environment.systemPackages = [
      pkgs.kubectl
      pkgs.kubernetes-helm
      imageImport
    ];

    # Pods reach the API through the `kubernetes` Service, whose endpoints are
    # the node address (:6443), so that port has to be open on the host. The CNI
    # bridge and the vxlan device are trusted so pod -> host traffic is not
    # filtered. (Reverse-path filtering is already off in nordvpn-netns.nix.)
    networking.firewall = {
      allowedTCPPorts = [
        6443
        10250
      ];
      allowedUDPPorts = [ 8472 ];
      trustedInterfaces = [
        "cni0"
        "flannel.1"
      ];
    };

    security.sudo.extraRules = [
      {
        users = [ cfg.user ];
        commands = [
          {
            command = "${imageImport}/bin/k3s-image-import";
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];

    systemd.tmpfiles.rules = [
      "d ${dataRoot} 0755 root root -"
      "d ${secretsDir} 0700 root root -"
    ];

    # comin finishes the activation, then kicks the sync unit. Starting it with
    # --no-block keeps the (slow, image-building) sync independent of comin's
    # own run, which restarts itself as part of the deployment.
    services.comin.postDeploymentCommand = lib.mkIf config.services.comin.enable (
      "${lib.getExe' pkgs.systemd "systemctl"} start --no-block k3s-cluster-sync.service"
    );

    systemd.services.k3s-cluster-sync = {
      description = "Apply cluster manifests and project Helm releases to k3s";
      wantedBy = [ "multi-user.target" ];
      after = [
        "k3s.service"
        "network-online.target"
        "tailscaled.service"
      ];
      wants = [ "network-online.target" ];
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = false;
        TimeoutStartSec = "30min";
        ExecStart = "${sync}/bin/k3s-cluster-sync";
        Restart = "on-failure";
        RestartSec = 30;
      };
    };
  };
}
