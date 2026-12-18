{ pkgs }:
let
  package = pkgs.callPackage ../firecracker-helpers.nix { };
  artifact = pkgs.runCommand "firecracker-test-artifact" {
    nativeBuildInputs = [ pkgs.e2fsprogs ];
  } ''
    mkdir -p "$out" root/bin
    cp ${pkgs.pkgsStatic.busybox}/bin/busybox root/bin/busybox
    ln -s busybox root/bin/sh
    ln -s busybox root/bin/sleep
    tar --owner=0 --group=0 -C root -cf root.tar .
    truncate -s 96M "$out/root.ext4"
    mke2fs -q -t ext4 -F -d root.tar "$out/root.ext4"
    cat > "$out/image.json" <<'JSON'
    {"format":1,"entrypoint":["/bin/sh","-c"],"cmd":["echo MANAGED-READY"],"env":[],"dir":"/","user":"0"}
    JSON
  '';
in pkgs.testers.nixosTest {
  name = "firecracker-helpers-nested-kvm";
  nodes.machine = { lib, ... }: {
    imports = [ ../nixos-module.nix ];
    virtualisation.memorySize = 1536;
    virtualisation.cores = 2;
    virtualisation.qemu.options = [ "-cpu host" ];
    virtualisation.qemu.forceAccel = lib.mkForce true;
    boot.kernelModules = [ "kvm-amd" "kvm-intel" ];
    services.firecrackerHelpers = {
      inherit package;
      guests.once = { inherit artifact; };
      guests.stop = {
        inherit artifact;
        args = [ "trap 'echo MANAGED-STOPPED; exit 0' TERM; echo MANAGED-STARTED; while :; do sleep 0.2; done" ];
      };
      guests.fail = { inherit artifact; args = [ "exit 17" ]; };
    };
  };
  testScript = ''
    start_all()
    machine.wait_for_unit("multi-user.target")
    machine.succeed("test -c /dev/kvm")
    machine.fail("systemctl is-enabled firecracker-helper-once.service")
    for i in range(2):
        machine.succeed("systemctl start firecracker-helper-once.service")
        machine.wait_until_succeeds("systemctl show -P ActiveState firecracker-helper-once.service | grep -Ex 'inactive|failed'")
        machine.succeed("test \"$(systemctl show -P ActiveState firecracker-helper-once.service)\" = inactive")
        machine.fail("ls -A /var/lib/firecracker-helper-once | grep -q .")
    machine.succeed("journalctl -u firecracker-helper-once.service | grep -q MANAGED-READY")
    machine.succeed("systemctl start firecracker-helper-stop.service")
    machine.wait_until_succeeds("journalctl -u firecracker-helper-stop.service | grep -q MANAGED-STARTED")
    machine.succeed("pid=$(pgrep -xo firecracker); test $(readlink /proc/$pid/ns/net) != $(readlink /proc/1/ns/net)")
    machine.succeed("grep -F firecracker-helper-stop.service /proc/$(pgrep -xo firecracker)/cgroup")
    machine.succeed("systemctl stop firecracker-helper-stop.service")
    machine.succeed("journalctl -u firecracker-helper-stop.service | grep -q MANAGED-STOPPED")
    machine.fail("ls -A /var/lib/firecracker-helper-stop | grep -q .")
    machine.succeed("systemctl start firecracker-helper-fail.service")
    machine.wait_until_succeeds("systemctl is-failed firecracker-helper-fail.service")
    machine.succeed("test \"$(systemctl show -P ExecMainStatus firecracker-helper-fail.service)\" = 17")
    machine.fail("ls -A /var/lib/firecracker-helper-fail | grep -q .")
  '';
}
