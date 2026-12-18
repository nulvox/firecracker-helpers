# Firecracker helpers

Build a guest disk from a local Docker image and run it on Firecracker. The
guest has its own kernel and PID 1. You do not need to maintain a second
Dockerfile or start a real Docker container just to boot it.

## Quick start on x86-64 Linux

Requirements: Docker for builds, KVM read/write access for local runs, and
Nix for the packaged tooling. The command is `fcvm` so it does not shadow
the shell’s `fc` history builtin. Use a non-root host account in the KVM group.

```sh
nix build
fcvm=./result/bin/fcvm

# Use an existing local image or build it from a Dockerfile.
docker pull alpine@sha256:4bcff63911fcb4448bd4fdacec207030997caf25e9bea4045fa6c8c44de311d1
"$fcvm" build alpine@sha256:4bcff63911fcb4448bd4fdacec207030997caf25e9bea4045fa6c8c44de311d1 ./alpine-guest --size-mib 96
"$fcvm" run ./alpine-guest --timeout 15 -- /bin/sh -c 'echo hello from the guest'
```

For the headless Chromium example:

```sh
"$fcvm" build --context ./examples/chromium fc-chromium:local ./chromium-guest
"$fcvm" run ./chromium-guest --memory-mib 1024 --timeout 30
```

Chromium renders a local data URL with its sandbox on. APK contents can change
on rebuild; the guest artifact records the immutable local Docker image ID.
For your own reproducible builds, pin the base image and dependency sources.

## What the OCI import supports

- Metadata comes from the same image ID as the exported filesystem.
  `ENTRYPOINT` + `CMD` is the default. Arguments after `--` replace `CMD`;
  no implicit host shell is involved.
- Image `Env`, `WorkingDir` and `User[:Group]` go to the guest, including
  supplementary image groups when no explicit group was selected. Unknown
  named users or groups fail rather than falling back to root. The app's
  stdout/stderr appear on the host console; its exit status is returned.
- Local runs copy the base disk into a temporary directory. Each invocation
  starts fresh. Ctrl-C requests graceful shutdown and escalates if needed;
  `--timeout` returns 124 and VM setup failures return 125.
- There is no network interface, host mount, SSH key generation, interactive
  terminal, Docker socket in the guest, Compose, or OCI volume semantics.
  Build only trusted Dockerfiles/images; Docker builds themselves run on the
  host's Docker daemon, outside the microVM. Do not bake secrets into images.

## Optional local vsock

`fcvm run --vsock-dir DIRECTORY` adds a virtio-vsock device without
adding a network interface. Create a fresh owner-only directory per
launch. Firecracker exposes `guest.vsock` there with guest CID 3.
Guest connections to host CID 2, port N, go to a host Unix listener
named `guest.vsock_N`. For host-initiated connections, Firecracker uses
its [Unix socket handshake](https://github.com/firecracker-microvm/firecracker/blob/v1.15.1/docs/vsock.md).

This option is for the non-root local runner. The application owns any
port listeners and the parent directory; `fcvm` cleans up its own main
socket and serializes launches in that directory. The guest kernel
needs virtio-vsock support. Keep the default (no vsock) unless a guest
needs an explicit host communication channel.

## NixOS service mode

This is separate from unprivileged `fcvm run`. Import
`nixosModules.default` from a pinned checkout of this project and configure
an explicit artifact, built before deployment:

```nix
services.firecrackerHelpers.guests.example = {
  artifact = myGuestArtifact; # Nix store derivation/path containing image.json and root.ext4
  cpus = 2;
  memoryMiB = 512;
  # autoStart = true;          # optional; default is manual
};
```

To stage an existing **non-secret** build for a local deployment,
`nix store add-path ./alpine-guest` prints a store path that can be assigned
to `artifact`. Store contents are locally readable by other users and are
not secret storage. Do not deploy an arbitrary user-writable artifact in
a privileged service.

Use `systemctl start firecracker-helper-example` and
`journalctl -u firecracker-helper-example`. The managed unit owns a
root-only scratch directory on disk; the pinned static upstream jailer runs the VMM
as a dedicated non-root account in a private network namespace. The VM stays
disconnected and the unit does not restart on failures. Scratch disks are
cleaned up on stop and before restart; use this for disposable small guests, not persistent data.

The old `fc-kernel.sh`, `fc-rootfs.sh` and `fc-nethelper` flows are superseded.
They have no role in the new setup, and this repo does not switch an existing
NixOS unit in another repo. Before replacing one, check its jobs, config and
rollback path. Design networked guests separately: per-guest TAP in the
correct namespace, deny LAN/VPN by default, explicit egress, and cleanup
tests before enabling forwarding.

## Tests

- `FC_COMMAND=$PWD/result/bin/fcvm ./tests/smoke.sh`
  builds and boots a real guest twice, checks UID/GID, environment, working
  directory, command overrides, exit status, shutdown and disk isolation.
- `nix build .#checks.x86_64-linux.managed --no-link -L` exercises the managed
  jailer and systemd unit in nested KVM. If your Nix build users cannot
  access KVM, build `#checks.x86_64-linux.managed.driver` with
  `--no-link --print-out-paths` and run its `bin/nixos-test-driver` from a
  scratch directory as your normal KVM-enabled user. Use a fresh private
  `XDG_RUNTIME_DIR` if you run multiple test drivers concurrently.

The x86-64 kernel and static Firecracker release are SHA-256-pinned in
`pins.json`. An unpackaged run can download the same kernel with `./fcvm kernel
./vmlinux` and use `FC_KERNEL=./vmlinux`. Build the static guest init with
`CGO_ENABLED=0 go build -trimpath -o fc-init guest/init.go`. Direct image-to-tar
import uses e2fsprogs 1.47.4 with libarchive support; no host rootfs extraction.
