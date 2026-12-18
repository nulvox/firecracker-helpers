{ config, lib, pkgs, ... }:
let
  inherit (lib) mkOption types;
  cfg = config.services.firecrackerHelpers;
  validName = name: builtins.match "[a-z][a-z0-9-]{0,23}" name != null;
  user = name: "fcj-${name}";
  unit = name: "firecracker-helper-${name}";
  scratch = name: "/var/lib/${unit name}";
  cleanup = name: ''
    ${pkgs.findutils}/bin/find ${lib.escapeShellArg (scratch name)} -xdev \
      -mindepth 1 -maxdepth 1 -type d -name 'fc-run-*' \
      -exec ${pkgs.coreutils}/bin/rm -rf --one-file-system -- {} +
  '';
  args = vm: lib.optional (vm.args != [ ]) "--" ++ vm.args;
in {
  options.services.firecrackerHelpers = {
    package = mkOption {
      type = types.package;
      default = pkgs.callPackage ./firecracker-helpers.nix { };
    };
    guests = mkOption {
      default = { };
      description = "Jailed, disconnected guests with scratch disks copied on every start.";
      type = types.attrsOf (types.submodule {
        options = {
          artifact = mkOption {
            type = types.pathInStore;
            description = "Trusted Nix-store directory containing root.ext4 and image.json.";
          };
          autoStart = mkOption { type = types.bool; default = false; };
          cpus = mkOption { type = types.ints.between 1 32; default = 2; };
          memoryMiB = mkOption { type = types.ints.between 128 32768; default = 512; };
          args = mkOption {
            type = types.listOf types.str;
            default = [ ];
            description = "Replace OCI CMD, leaving ENTRYPOINT intact.";
          };
        };
      });
    };
  };
  config = lib.mkIf (cfg.guests != { }) {
    boot.kernelModules = [ "tun" ]; # Jailer creates /dev/net/tun even without a NIC.
    assertions = lib.mapAttrsToList (name: _: {
      assertion = validName name;
      message = "Firecracker guest name must match [a-z][a-z0-9-]{0,23}: ${name}";
    }) cfg.guests;
    users.groups = lib.mapAttrs' (name: _: lib.nameValuePair (user name) { }) cfg.guests;
    users.users = lib.mapAttrs' (name: _: lib.nameValuePair (user name) {
      isSystemUser = true;
      group = user name;
    }) cfg.guests;
    systemd.services = lib.mapAttrs' (name: vm: lib.nameValuePair (unit name) {
      description = "Firecracker guest ${name} (no network)";
      wantedBy = lib.optional vm.autoStart "multi-user.target";
      unitConfig.ConditionPathExists = "/dev/kvm";
      serviceConfig = {
        Type = "exec";
        # /run is normally nodev. KVM nodes created by jailer cannot be
        # opened there even with the correct UID and device cgroup rules.
        StateDirectory = unit name;
        StateDirectoryMode = "0700";
        PrivateNetwork = true;
        Restart = "no";
        KillMode = "mixed";
        TimeoutStopSec = "12s";
        UMask = "0077";
        TasksMax = 128;
        MemoryMax = "${toString (vm.memoryMiB + 256)}M";
        DevicePolicy = "closed";
        DeviceAllow = [ "/dev/kvm rwm" "/dev/net/tun m" "/dev/userfaultfd m" ];
      };
      preStart = cleanup name;
      postStop = cleanup name;
      script = ''
        exec ${cfg.package}/bin/fcvm run \
          --jail-user ${lib.escapeShellArg (user name)} \
          --jail-base ${lib.escapeShellArg (scratch name)} \
          --cpus ${toString vm.cpus} --memory-mib ${toString vm.memoryMiB} \
          ${lib.escapeShellArg vm.artifact} ${lib.escapeShellArgs (args vm)}
      '';
    }) cfg.guests;
  };
}
