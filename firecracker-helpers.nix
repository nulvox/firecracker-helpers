{ lib, stdenvNoCC, go, makeWrapper, python3, e2fsprogs, docker-client
, coreutils, curl, fetchurl
}:
let
  pins = builtins.fromJSON (builtins.readFile ./pins.json);
  kernel = fetchurl pins.kernel;
  versionTag = "v${pins.firecracker.version}-x86_64";
  release = fetchurl {
    inherit (pins.firecracker) url sha256;
    name = "firecracker-${versionTag}.tar.gz";
  };

in stdenvNoCC.mkDerivation {
  pname = "firecracker-helpers";
  version = "2.0.0-dev";
  src = lib.cleanSource ./.;
  nativeBuildInputs = [ go makeWrapper python3 ];
  dontStrip = true; # Keep the verified upstream static binaries byte-for-byte.
  buildPhase = ''
    export HOME="$TMPDIR" GOCACHE="$TMPDIR/go-cache" CGO_ENABLED=0
    go build -trimpath -buildvcs=false -o fc-init guest/init.go
  '';
  installPhase = ''
    install -Dm755 fcvm "$out/bin/fcvm"
    install -Dm755 fc-init "$out/libexec/fc-init"
    tar -xzf "${release}"
    install -Dm755 release-${versionTag}/firecracker-${versionTag} "$out/libexec/firecracker"
    install -Dm755 release-${versionTag}/jailer-${versionTag} "$out/libexec/jailer"
    install -Dm644 release-${versionTag}/LICENSE "$out/share/firecracker/LICENSE"
    install -Dm644 release-${versionTag}/NOTICE "$out/share/firecracker/NOTICE"
    install -Dm644 release-${versionTag}/THIRD-PARTY "$out/share/firecracker/THIRD-PARTY"
    install -Dm644 pins.json "$out/share/firecracker/pins.json"
    patchShebangs "$out/bin/fcvm"
    wrapProgram "$out/bin/fcvm" \
      --prefix PATH : ${lib.makeBinPath [ coreutils curl e2fsprogs docker-client ]} \
      --set-default FC_PINS "$out/share/firecracker/pins.json" \
      --set-default FC_INIT "$out/libexec/fc-init" \
      --set-default FC_KERNEL "${kernel}" \
      --set-default FC_FIRECRACKER "$out/libexec/firecracker" \
      --set-default FC_JAILER "$out/libexec/jailer"
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    "$out/bin/fcvm" --help
    "$out/bin/fcvm" run --help
  '';
  meta = {
    description = "Build and run disposable Firecracker microVMs from local Docker images";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "fcvm";
  };
}
