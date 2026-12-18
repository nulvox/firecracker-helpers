#!/usr/bin/env bash
# Requires Docker and KVM; use FC_COMMAND to select the packaged CLI.
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
fcvm=${FC_COMMAND:-$here/fcvm}
d=$(mktemp -d)
tag=fc-smoke:${d##*.}
cleanup() {
  docker image rm "$tag" >/dev/null 2>&1 || :
  rm -rf -- "$d"
}
trap cleanup EXIT
cat > "$d/Dockerfile" <<'DOCKER'
FROM alpine@sha256:4bcff63911fcb4448bd4fdacec207030997caf25e9bea4045fa6c8c44de311d1
RUN addgroup -g 1234 tester && adduser -D -u 1234 -G tester tester && \
    mkdir /work && chown tester:tester /work
COPY --chmod=0755 workload /usr/local/bin/workload
WORKDIR /work
ENV FC_DEMO=from-image
USER tester
ENTRYPOINT ["workload"]
CMD ["default", "two words"]
DOCKER
cat > "$d/workload" <<'SH'
#!/bin/sh
set -eu
if [ "$1" = 'sleep' ]; then
    trap 'echo graceful-stop; exit 0' TERM
    echo started
    while :; do sleep 0.2; done
fi
test "$(id -u):$(id -g)" = 1234:1234
test "$PWD" = /work
test "$HOME" = /home/tester
test ! -e /sys/class/net/eth0
test ! -f /work/prior
touch /work/prior
printf 'PASS:%s:<%s>:<%s>\n' "$FC_DEMO" "$1" "$2"
if [ "$1" = 'fail' ]; then exit 17; fi
SH
"$fcvm" build --context "$d" --size-mib 96 "$tag" "$d/artifact"
hash_before=$(sha256sum "$d/artifact/root.ext4")
"$fcvm" run "$d/artifact" --timeout 15 >"$d/default"
grep -F 'PASS:from-image:<default>:<two words>' "$d/default"
"$fcvm" run "$d/artifact" --timeout 15 -- 'override; no shell' 'an argument' >"$d/override"
grep -F 'PASS:from-image:<override; no shell>:<an argument>' "$d/override"
rc=0
"$fcvm" run "$d/artifact" --timeout 15 -- fail 'requested exit' >"$d/fail" || rc=$?
test "$rc" = 17
rc=0
"$fcvm" run "$d/artifact" --timeout 3 -- sleep >"$d/stop" || rc=$?
test "$rc" = 124
grep -F 'graceful-stop' "$d/stop"
test "$hash_before" = "$(sha256sum "$d/artifact/root.ext4")"
python3 - "$d/artifact/image.json" <<'PY'
import json, sys
p=sys.argv[1]
with open(p) as f:
    m=json.load(f)
m["user"]="nonexistent"
with open(p,"w") as f:
    json.dump(m,f)
PY
rc=0
"$fcvm" run "$d/artifact" --timeout 15 >"$d/bad-user" || rc=$?
test "$rc" = 126
grep -F 'unknown image user' "$d/bad-user"
rc=0
"$fcvm" build "$tag" "$d/artifact" || rc=$?
test "$rc" = 125
printf 'Firecracker smoke test passed.\n'
