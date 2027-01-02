# nix-darwin side of the cluster folder.
#
# Enables the Linux builder (needed to build aarch64-linux images and the k3s
# guest closure), starts the k3s guest VM under Apple's Virtualization.framework,
# and syncs Kubernetes manifests / project Helm releases after every comin
# deployment (and at boot). This is what makes `git push` to nixos update the
# cluster together with the Darwin configuration.
{
  config,
  lib,
  pkgs,
  self,
  inputs,
  username,
  ...
}:
let
  cfg = config.services.k3sCluster;
  shutdown = import ./shuttle.nix { inherit lib; };
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;

  home = config.users.users.${username}.home;
  stateDir = "/var/lib/k3s-vm";
  shareDir = "${stateDir}/share";
  keyFile = "${stateDir}/id_ed25519";
  kubeconfigRoot = "${stateDir}/kubeconfig";
  kubeconfigUser = "${home}/.kube/k3s.yaml";
  secretsDir = "${stateDir}/secrets";

  # A named store path keeps the manifest directory as an explicit closure
  # dependency of the sync script (plain ./manifests inside the flake source
  # path is not tracked and can be collected by GC).
  manifests = builtins.path {
    path = ./manifests;
    name = "k3s-cluster-manifests";
  };

  projectDirs = {
    yomifin = "${home}/development/yomifin";
    garment-lab = "${home}/development/garment_lab";
    tutor = "${home}/development/tutor";
    mirage = "${home}/development/chroni";
    mediarium = "${home}/development/mediarium";
    datumcad = "${home}/development/DatumCAD";
    kiln = "${home}/development/kiln";
  };

  # The k3s guest closure is aarch64-linux and must be built by the Linux
  # builder, which is only started by the same activation that installs this
  # host config. Referencing the VM derivation directly here would make the
  # Darwin system depend on the guest closure before the builder can exist
  # (chicken-and-egg on the very first deploy). Keep just the small flake
  # source in the Darwin closure; the launchd service builds the exact guest
  # pinned by this commit once the Linux builder daemon is up.
  clusterSource = pkgs.runCommand "k3s-cluster-flake" { } ''
    mkdir -p "$out/cluster"
    cp ${../flake.nix} "$out/flake.nix"
    cp ${../flake.lock} "$out/flake.lock"
    cp -r ${./.}/. "$out/cluster/"
  '';

  vmLauncher = pkgs.writeShellApplication {
    name = "k3s-vm-launch";
    runtimeInputs = [
      config.nix.package
      pkgs.coreutils
    ];
    text = ''
      set -euo pipefail
      flake_source=${lib.escapeShellArg (toString clusterSource)}
      log=/var/log/k3s-vm-build.log
      while true; do
        echo "==> building k3s VM runner from $flake_source" >&2
        if vm="$(nix build --option min-free 0 --no-link --print-out-paths "path:$flake_source#nixosConfigurations.k3s.config.system.build.vm" 2>>"$log")"; then
          break
        fi
        echo "k3s VM build failed (linux builder still starting?), retrying in 10s" >&2
        sleep 10
      done
      exec "$vm/bin/run-k3s-vm"
    '';
  };

  postDeploy = pkgs.writeShellApplication {
    name = "k3s-cluster-post-deploy";
    text = ''
      set -euo pipefail
      # Restart the Linux builder when its remote Nix daemon stopped answering
      # (for example after the host disk filled while it was building images).
      if ! ${config.nix.package}/bin/nix store ping --store ssh-ng://builder@linux-builder >/dev/null 2>&1; then
        echo "Linux builder unresponsive; restarting" >&2
        /bin/launchctl kickstart -k system/org.nixos.linux-builder 2>/dev/null || true
      fi
      /bin/launchctl kickstart -k system/org.nixos.k3s-cluster-sync 2>/dev/null \
        || /bin/launchctl bootstrap system /Library/LaunchDaemons/org.nixos.k3s-cluster-sync.plist 2>/dev/null \
        || true
    '';
  };

  sync = pkgs.writeShellApplication {
    name = "k3s-cluster-sync";
    # ssh_guest intentionally forwards host-expanded command strings.
    excludeShellChecks = [ "SC2029" ];
    runtimeInputs = [
      pkgs.kubectl
      pkgs.kubernetes-helm
      pkgs.coreutils
      pkgs.gnused
      pkgs.gnugrep
      pkgs.openssh
      pkgs.openssl
      pkgs.curl
      pkgs.findutils
      pkgs.gawk
      pkgs.rsync
      pkgs.sqlite
    ];
    text = ''
      set -euo pipefail

      STATE_DIR=${lib.escapeShellArg stateDir}
      SHARE_DIR=${lib.escapeShellArg shareDir}
      KUBECONFIG_ROOT=${lib.escapeShellArg kubeconfigRoot}
      KUBECONFIG_USER=${lib.escapeShellArg kubeconfigUser}
      KEY_FILE=${lib.escapeShellArg keyFile}
      SECRETS_DIR=${lib.escapeShellArg secretsDir}
      K3S_USER=${lib.escapeShellArg username}
      HOME_USER=${lib.escapeShellArg home}
      MANIFESTS=${lib.escapeShellArg (toString manifests)}
      USER_PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${username}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin"

      LOCK_DIR="$STATE_DIR/sync.lock"
      while ! mkdir "$LOCK_DIR" 2>/dev/null; do
        if [ -n "$(find "$LOCK_DIR" -maxdepth 0 -mmin +30 2>/dev/null || true)" ]; then
          rm -rf "$LOCK_DIR"
          continue
        fi
        sleep 2
      done
      trap 'rm -rf "$LOCK_DIR"' EXIT

      echo "==> waiting for k3s VM kubeconfig"
      for _ in $(seq 1 180); do
        if [ -s "$SHARE_DIR/kubeconfig" ]; then break; fi
        sleep 2
      done
      if [ ! -s "$SHARE_DIR/kubeconfig" ]; then
        echo "k3s-cluster: $SHARE_DIR/kubeconfig did not appear (is the k3s-vm daemon running?)" >&2
        exit 1
      fi

      mkdir -p "$STATE_DIR"
      sed -e 's#https://127.0.0.1:6443#https://127.0.0.1:${toString shutdown.apiHostPort}#g' \
        "$SHARE_DIR/kubeconfig" > "$KUBECONFIG_ROOT.tmp"
      chmod 600 "$KUBECONFIG_ROOT.tmp"
      mv "$KUBECONFIG_ROOT.tmp" "$KUBECONFIG_ROOT"

      mkdir -p "$(dirname "$KUBECONFIG_USER")"
      cp "$KUBECONFIG_ROOT" "$KUBECONFIG_USER.tmp"
      chown "$K3S_USER":staff "$KUBECONFIG_USER.tmp"
      chmod 600 "$KUBECONFIG_USER.tmp"
      mv "$KUBECONFIG_USER.tmp" "$KUBECONFIG_USER"
      export KUBECONFIG="$KUBECONFIG_ROOT"

      echo "==> waiting for k3s API"
      api_ready=0
      for _ in $(seq 1 150); do
        if kubectl get nodes >/dev/null 2>&1; then api_ready=1; break; fi
        sleep 2
      done
      if [ "$api_ready" -ne 1 ]; then
        echo "k3s-cluster: API did not become ready" >&2
        exit 1
      fi

      SSH_OPTS=(
        -i "$KEY_FILE"
        -p 12222
        -o StrictHostKeyChecking=no
        -o UserKnownHostsFile=/dev/null
        -o LogLevel=ERROR
      )
      ssh_guest() {
        ssh "''${SSH_OPTS[@]}" root@127.0.0.1 "$@"
      }
      SSH_RSYNC="ssh ''${SSH_OPTS[*]}"

      HOST_GATEWAY=""
      for _ in $(seq 1 60); do
        if ssh_guest true 2>/dev/null; then
          HOST_GATEWAY="$(ssh_guest "ip -4 route show default" 2>/dev/null | awk '/default/ { print $3; exit }')"
          [ -n "$HOST_GATEWAY" ] && break
        fi
        sleep 2
      done
      if [ -z "$HOST_GATEWAY" ]; then
        echo "k3s-cluster: could not detect the guest gateway; falling back to 192.168.64.1" >&2
        HOST_GATEWAY="192.168.64.1"
      fi
      echo "==> k3s host gateway: $HOST_GATEWAY"

      mkdir -p "$SECRETS_DIR"
      PG_PASSWORD_FILE="$SECRETS_DIR/postgres-password"
      if [ ! -s "$PG_PASSWORD_FILE" ]; then
        umask 077
        openssl rand -hex 24 > "$PG_PASSWORD_FILE"
      fi
      PG_PASSWORD="$(cat "$PG_PASSWORD_FILE")"

      kubectl apply -f "$MANIFESTS/00-namespaces.yaml"

      echo "==> syncing secrets"
      kubectl create secret generic postgres-credentials \
        --namespace build \
        --from-literal=POSTGRES_USER=build \
        --from-literal=POSTGRES_DB=build \
        --from-literal=POSTGRES_PASSWORD="$PG_PASSWORD" \
        --dry-run=client -o yaml | kubectl apply -f -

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

      # Seed persistent app state from the old native services once, before the
      # pods start, so existing users keep their decks, accounts and login
      # sessions. Existing non-empty volumes are never overwritten.
      SEED_DIR="$STATE_DIR/seed"
      rm -rf "$SEED_DIR"
      mkdir -p "$SEED_DIR"

      if ssh_guest "test ! -s /nix/var/lib/k3s-volumes/tutor-data/tutor.db"; then
        TUTOR_DATA="$HOME_USER/.local/share/tutor"
        if [ -f "$TUTOR_DATA/tutor.db" ]; then
          echo "==> seeding tutor data volume"
          sqlite3 "$TUTOR_DATA/tutor.db" ".backup $SEED_DIR/tutor.db"
          ssh_guest "mkdir -p /nix/var/lib/k3s-volumes/tutor-data"
          rsync -a --no-owner --no-group -e "$SSH_RSYNC" \
            "$SEED_DIR/tutor.db" root@127.0.0.1:/nix/var/lib/k3s-volumes/tutor-data/
          for dir in audio lexicon; do
            if [ -d "$TUTOR_DATA/$dir" ]; then
              ssh_guest "mkdir -p /nix/var/lib/k3s-volumes/tutor-data/$dir"
              rsync -a --no-owner --no-group -e "$SSH_RSYNC" \
                "$TUTOR_DATA/$dir/" "root@127.0.0.1:/nix/var/lib/k3s-volumes/tutor-data/$dir/"
            fi
          done
        fi
      fi

      if ssh_guest "test ! -s /nix/var/lib/k3s-volumes/mirage-data/mirage.sqlite"; then
        MIRAGE_DATA="$HOME_USER/Library/Application Support/mirage/mirage.sqlite"
        if [ -f "$MIRAGE_DATA" ]; then
          echo "==> seeding mirage data volume"
          sqlite3 "$MIRAGE_DATA" ".backup $SEED_DIR/mirage.sqlite"
          ssh_guest "mkdir -p /nix/var/lib/k3s-volumes/mirage-data"
          rsync -a --no-owner --no-group -e "$SSH_RSYNC" \
            "$SEED_DIR/mirage.sqlite" root@127.0.0.1:/nix/var/lib/k3s-volumes/mirage-data/
        fi
      fi

      if ssh_guest "test ! -s /nix/var/lib/k3s-volumes/kiln-data/kiln.json"; then
        KILN_DATA="$HOME_USER/development/kiln/server/data/kiln.json"
        if [ -f "$KILN_DATA" ]; then
          echo "==> seeding kiln data volume"
          ssh_guest "mkdir -p /nix/var/lib/k3s-volumes/kiln-data"
          rsync -a --no-owner --no-group -e "$SSH_RSYNC" \
            "$KILN_DATA" root@127.0.0.1:/nix/var/lib/k3s-volumes/kiln-data/kiln.json
        fi
      fi
      rm -rf "$SEED_DIR"

      echo "==> syncing project deployments"
      failed=()
      deploy_project() {
        local name="$1"
        local dir="$2"
        if [ ! -f "$dir/deploy/deploy.sh" ]; then
          echo "==> skipping $name: $dir/deploy/deploy.sh not found"
          return 0
        fi
        echo "==> deploying $name from $dir"
        if [ "$(id -u)" -eq 0 ]; then
          if ! /usr/bin/sudo -u "$K3S_USER" -H /usr/bin/env \
              HOME="$HOME_USER" \
              USER="$K3S_USER" \
              PATH="$USER_PATH" \
              KUBECONFIG="$KUBECONFIG_USER" \
              K3S_HOST_GATEWAY="$HOST_GATEWAY" \
              K3S_SSH_HOST="127.0.0.1" \
              K3S_SSH_PORT="${toString shutdown.sshHostPort}" \
              K3S_SSH_KEY="$KEY_FILE" \
              bash "$dir/deploy/deploy.sh"; then
            failed+=("$name")
          fi
        else
          if ! /usr/bin/env \
              HOME="$HOME_USER" \
              USER="$K3S_USER" \
              PATH="$USER_PATH" \
              KUBECONFIG="$KUBECONFIG_USER" \
              K3S_HOST_GATEWAY="$HOST_GATEWAY" \
              K3S_SSH_HOST="127.0.0.1" \
              K3S_SSH_PORT="${toString shutdown.sshHostPort}" \
              K3S_SSH_KEY="$KEY_FILE" \
              bash "$dir/deploy/deploy.sh"; then
            failed+=("$name")
          fi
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
    enable = mkEnableOption "the k3s cluster VM and its declarative sync";

    user = mkOption {
      type = types.str;
      default = username;
      description = "User that owns the project checkouts and runs deploy scripts.";
    };

    apiPort = mkOption {
      type = types.port;
      default = shutdown.apiHostPort;
      defaultText = lib.literalExpression "shuttle.apiHostPort";
      description = "Host loopback port forwarded to the k3s API server.";
    };

    sshPort = mkOption {
      type = types.port;
      default = shutdown.sshHostPort;
      defaultText = lib.literalExpression "shuttle.sshHostPort";
      description = "Host loopback port forwarded to the k3s guest's SSH server.";
    };

    httpPort = mkOption {
      type = types.port;
      default = shutdown.httpHostPort;
      defaultText = lib.literalExpression "shuttle.httpHostPort";
      description = "Host loopback port forwarded to Traefik inside the k3s guest.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.apiPort == shutdown.apiHostPort;
        message = "services.k3sCluster.apiPort must match cluster/shuttle.nix apiHostPort.";
      }
      {
        assertion = cfg.sshPort == shutdown.sshHostPort;
        message = "services.k3sCluster.sshPort must match cluster/shuttle.nix sshHostPort.";
      }
      {
        assertion = cfg.httpPort == shutdown.httpHostPort;
        message = "services.k3sCluster.httpPort must match cluster/shuttle.nix httpHostPort.";
      }
    ];

    # Build aarch64-linux closures (project images and the k3s guest) on this
    # Mac. Keep the packaged default configuration: custom guest modules change
    # the guest system derivation and force building the builder with the
    # builder that is not running yet on the first deploy.
    nix.linux-builder.enable = true;

    # The 15 GiB default floor is above this mini's free space, so the daemon
    # ran an auto-GC after every remote-builder output and reclaimed
    # intermediate build results before their dependents could use them.
    nix.settings.min-free = lib.mkForce "2G";

    environment.systemPackages = [
      pkgs.kubectl
      pkgs.kubernetes-helm
    ];

    system.activationScripts.preActivation.text = lib.mkAfter ''
      echo "preparing k3s VM state directory..." >&2
      ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArg stateDir} ${lib.escapeShellArg shareDir} ${lib.escapeShellArg secretsDir}
      ${pkgs.coreutils}/bin/chmod 755 ${lib.escapeShellArg stateDir} ${lib.escapeShellArg shareDir}
      ${pkgs.coreutils}/bin/chmod 700 ${lib.escapeShellArg secretsDir}
      if [ ! -f ${lib.escapeShellArg keyFile} ]; then
        ${pkgs.openssh}/bin/ssh-keygen -q -t ed25519 -N "" -C k3s-cluster -f ${lib.escapeShellArg keyFile}
      fi
      ${pkgs.coreutils}/bin/chown ${lib.escapeShellArg cfg.user}:staff ${lib.escapeShellArg keyFile}
      ${pkgs.coreutils}/bin/chmod 600 ${lib.escapeShellArg keyFile}
      ${pkgs.coreutils}/bin/install -m 644 ${lib.escapeShellArg "${keyFile}.pub"} ${lib.escapeShellArg "${shareDir}/authorized_keys"}
      ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArg "${home}/.kube"}
      ${pkgs.coreutils}/bin/chown ${lib.escapeShellArg cfg.user}:staff ${lib.escapeShellArg "${home}/.kube"}

      # Retire the per-user launchd agents the project deploy scripts used to
      # install. Their services now run as pods behind Traefik.
      uid="$(${pkgs.coreutils}/bin/id -u ${lib.escapeShellArg cfg.user} 2>/dev/null || true)"
      for label in dev.tutor.serve dev.garmentlab.serve dev.mirage.serve dev.mirage.watch dev.datumcad.serve dev.kiln.serve; do
        ${pkgs.coreutils}/bin/rm -f ${lib.escapeShellArg home}/Library/LaunchAgents/"$label".plist
        if [ -n "$uid" ]; then
          /bin/launchctl bootout "user/$uid/$label" 2>/dev/null || true
          /bin/launchctl bootout "gui/$uid/$label" 2>/dev/null || true
        fi
      done
    '';

    launchd.daemons.k3s-vm = {
      command = lib.getExe vmLauncher;
      serviceConfig = {
        WorkingDirectory = stateDir;
        RunAtLoad = true;
        KeepAlive = true;
        EnvironmentVariables = {
          VZVM_STATE_DIR = stateDir;
          NIX_SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
        };
        StandardOutPath = "/var/log/k3s-vm.log";
        StandardErrorPath = "/var/log/k3s-vm.err.log";
      };
    };

    launchd.daemons.k3s-cluster-sync = {
      command = "${sync}/bin/k3s-cluster-sync";
      serviceConfig = {
        RunAtLoad = true;
        KeepAlive.SuccessfulExit = false;
        ThrottleInterval = 30;
        WorkingDirectory = "/";
        StandardOutPath = "/var/log/k3s-cluster-sync.log";
        StandardErrorPath = "/var/log/k3s-cluster-sync.err.log";
      };
    };

    environment.etc."ssh/ssh_config.d/100-k3s-vm.conf".text = ''
      Host k3s-vm
        HostName 127.0.0.1
        Port ${toString shutdown.sshHostPort}
        User root
        IdentityFile /var/lib/k3s-vm/id_ed25519
        StrictHostKeyChecking no
        UserKnownHostsFile /dev/null
        LogLevel ERROR
    '';

    # comin finishes the Darwin activation, then asks launchd to run the
    # cluster sync. The sync daemon retries on failure until the Linux builder
    # and k3s guest are ready.
    services.comin.postDeploymentCommand = lib.mkIf config.services.comin.enable (
      "${postDeploy}/bin/k3s-cluster-post-deploy"
    );
  };
}
