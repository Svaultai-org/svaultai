#!/usr/bin/env bash
set -euo pipefail

live="vaultai-backend"
canary="svaultai-wallet-contract-canary-20261202"
retired="vaultai-backend-pre-wallet-contract-20261202"
network="svaultai-production-v2-net"
expected_revision="e808f267c6e3ea2f7b0f81c6b9b04a13dab329de"
expected_commit="abc128df5432ca294793dbc90561ebcd8ecc0921"
expected_archive_sha="1a11b2cc1edb4bf113eee4e534ce0ebd87f68ac56f9b2f5472a9b5546224685a"
archive="/root/svaultai-web-abc128df.tar"
frontend_root="/opt/svaultai/frontend"
release_dir="$frontend_root/strict-pinfree-abc128df-20261202"
current_link="$frontend_root/current"
apple_roots="/opt/svaultai/apple-roots"

state_dir="$(mktemp -d /root/svaultai-wallet-web-cutover.XXXXXX)"
chmod 700 "$state_dir"
original_env="$state_dir/original.env"
candidate_env="$state_dir/candidate.env"
candidate_dir="$state_dir/frontend"
old_frontend=""
backend_switched=false
frontend_switched=false

fail() {
  echo "coordinated wallet/web cutover failed: $*" >&2
  exit 2
}

exists() {
  docker container inspect "$1" >/dev/null 2>&1
}

wait_healthy() {
  local name="$1"
  local count
  for count in $(seq 1 60); do
    if test "$(docker inspect --format '{{.State.Health.Status}}' "$name" 2>/dev/null || true)" = "healthy"; then
      return 0
    fi
    sleep 1
  done
  return 1
}

assert_runtime_shape() {
  local name="$1"
  test "$(docker inspect --format '{{.Config.User}}' "$name")" = "vaultai"
  test "$(docker inspect --format '{{.Config.WorkingDir}}' "$name")" = "/app"
  test "$(docker inspect --format '{{.HostConfig.NetworkMode}}' "$name")" = "$network"
  test "$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$name")" = "$expected_revision"
}

internal_get() {
  local name="$1"
  local path="$2"
  docker exec "$name" python -c \
    "import urllib.request; r=urllib.request.urlopen('http://127.0.0.1:8000${path}',timeout=3); assert r.status==200; print(r.read().decode())"
}

run_container() {
  local name="$1"
  local env_file="$2"
  shift 2
  docker run -d --name "$name" --network "$network" \
    --env-file "$env_file" --user vaultai --workdir /app \
    --log-driver json-file --log-opt max-size=10m --log-opt max-file=3 \
    --mount "type=bind,source=$apple_roots,target=/app/apple-roots,readonly" \
    "$@" "$image" \
    uvicorn main:app --host 0.0.0.0 --port 8000 --proxy-headers \
    --forwarded-allow-ips 127.0.0.1 --workers 2 >/dev/null
}

compare_contract() {
  local manifest="$1"
  local contract="$2"
  MANIFEST="$manifest" CONTRACT="$contract" EXPECTED_COMMIT="$expected_commit" python3 - <<'PY'
import json
import os
from pathlib import Path

manifest = json.loads(Path(os.environ["MANIFEST"]).read_text())
contract = json.loads(Path(os.environ["CONTRACT"]).read_text())
assert manifest["commit"] == os.environ["EXPECTED_COMMIT"]
assert contract == {
    "apiContract": manifest["apiContract"],
    "features": manifest["features"],
}
for name in (
    "walletBackupV2Read", "walletBackupV2Write", "walletBackupV2Migration",
    "walletV2Read", "walletV2Write", "walletV2Migration",
):
    assert manifest["features"].get(name) is True
PY
}

rollback() {
  set +e
  if test "$frontend_switched" = true && test -n "$old_frontend"; then
    ln -s "$old_frontend" "$state_dir/current-rollback"
    mv -Tf "$state_dir/current-rollback" "$current_link"
  fi
  if test "$backend_switched" = true; then
    if exists "$live"; then docker rm -f "$live" >/dev/null 2>&1; fi
    if exists "$retired"; then
      docker rename "$retired" "$live" >/dev/null 2>&1
      docker start "$live" >/dev/null 2>&1
    fi
  fi
  if exists "$canary"; then docker rm -f "$canary" >/dev/null 2>&1; fi
  if test -d "$release_dir" && test "$frontend_switched" != true; then
    rm -rf "$release_dir"
  fi
  rm -rf "$state_dir"
}

trap rollback ERR INT TERM
trap 'rm -rf "$state_dir"' EXIT

test -f "$archive" || fail "web archive missing"
test "$(sha256sum "$archive" | awk '{print $1}')" = "$expected_archive_sha" || fail "web archive checksum mismatch"
test -L "$current_link" || fail "frontend current is not a symlink"
old_frontend="$(readlink -f "$current_link")"
case "$old_frontend" in
  "$frontend_root"/*) ;;
  *) fail "current frontend target is outside release root" ;;
esac
test -d "$old_frontend" || fail "current frontend target missing"
test ! -e "$release_dir" || fail "target release directory already exists"

ARCHIVE="$archive" python3 - <<'PY'
import os
import tarfile
from pathlib import PurePosixPath

with tarfile.open(os.environ["ARCHIVE"], "r:") as bundle:
    members = bundle.getmembers()
    if not members:
        raise SystemExit("empty web archive")
    for member in members:
        path = PurePosixPath(member.name)
        if path.is_absolute() or ".." in path.parts:
            raise SystemExit("unsafe archive path")
        if not (member.isfile() or member.isdir()):
            raise SystemExit("archive contains a link or special file")
PY

mkdir -p "$candidate_dir"
tar --no-same-owner -xf "$archive" -C "$candidate_dir"
test -f "$candidate_dir/release.json" || fail "release manifest missing"
MANIFEST="$candidate_dir/release.json" EXPECTED_COMMIT="$expected_commit" python3 - <<'PY'
import json
import os
from pathlib import Path

manifest = json.loads(Path(os.environ["MANIFEST"]).read_text())
assert manifest["commit"] == os.environ["EXPECTED_COMMIT"]
assert manifest["commitShort"] == os.environ["EXPECTED_COMMIT"][:7]
assert manifest["apiContract"] == "svaultai-core-v2-2026-08-16"
assert len(manifest["features"]) == 16
PY
find "$candidate_dir" -type d -exec chmod 755 {} +
find "$candidate_dir" -type f -exec chmod 644 {} +
chown -R root:root "$candidate_dir"

exists "$live" || fail "live container missing"
exists "$canary" && fail "canary already exists"
exists "$retired" && fail "rollback container already exists"
test "$(docker inspect --format '{{.State.Health.Status}}' "$live")" = "healthy" || fail "live backend is not healthy"
assert_runtime_shape "$live" || fail "live runtime shape changed"
test "$(docker inspect --format '{{json .HostConfig.PortBindings}}' "$live")" = \
  '{"8000/tcp":[{"HostIp":"127.0.0.1","HostPort":"8000"}]}' || fail "live port binding changed"

image="$(docker inspect --format '{{.Image}}' "$live")"
test "$image" = "$(docker inspect --format '{{.Config.Image}}' "$live")" || fail "live image is not immutable"
docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$live" >"$original_env"
chmod 600 "$original_env"

ORIGINAL_ENV="$original_env" CANDIDATE_ENV="$candidate_env" python3 - <<'PY'
import os
from pathlib import Path

values = {}
for row in Path(os.environ["ORIGINAL_ENV"]).read_text().splitlines():
    if not row:
        continue
    if "=" not in row:
        raise SystemExit("invalid environment row")
    key, value = row.split("=", 1)
    if key in values or "\n" in value or "\r" in value:
        raise SystemExit("unsafe or duplicate environment row")
    values[key] = value

values.update({
    "WALLET_BACKUP_V2_READ_ENABLED": "true",
    "WALLET_BACKUP_V2_WRITE_ENABLED": "true",
    "WALLET_BACKUP_V2_MIGRATION_ENABLED": "true",
    "VAULTAI_ZK_WALLET_BACKUP_SOURCE_BIND_ENABLED": "true",
    "WALLET_V2_READ_ENABLED": "true",
    "WALLET_V2_WRITE_ENABLED": "true",
    "WALLET_V2_MIGRATION_ENABLED": "true",
    "VAULTAI_STRICT_RAW_PIN_INGRESS_ENABLED": "false",
    "VAULTAI_LEGACY_PIN_ROUTES_DISABLED": "false",
    "VAULTAI_ZK_RAW_PIN_CONTENT_DISABLED": "false",
    "VAULTAI_ZK_PIN_VERIFIER_RETIRE_ENABLED": "false",
    "VAULTAI_ZK_LEGACY_ITEM_RETIRE_ENABLED": "false",
    "VAULTAI_ZK_SENSITIVE_WALLET_BACKUP_ITEM_RETIRE_ENABLED": "false",
    "VAULTAI_ZK_LEGACY_FILE_RETIRE_ENABLED": "false",
    "VAULTAI_ZK_LEGACY_FILE_EXTRA_RETIRE_ENABLED": "false",
})
target = Path(os.environ["CANDIDATE_ENV"])
target.write_text("".join(f"{key}={value}\n" for key, value in values.items()))
target.chmod(0o600)
PY

run_container "$canary" "$candidate_env" \
  --env INACTIVE_UNPAID_DELETE_ENABLED=false \
  --env FILE_SCAN_ENABLED=false \
  --env VAULTAI_CONCIERGE_BACKGROUND_ENABLED=false \
  --env VAULTAI_CRYPTO_MAINNET_SEND_PAUSED=true \
  --env VAULTAI_CRYPTO_SOLANA_SEND_PAUSED=true \
  --env VAULTAI_CRYPTO_TRON_SEND_PAUSED=true
wait_healthy "$canary" || fail "canary did not become healthy"
assert_runtime_shape "$canary" || fail "canary runtime shape differs"
internal_get "$canary" /release-contract >"$state_dir/canary-contract.json"
compare_contract "$candidate_dir/release.json" "$state_dir/canary-contract.json"

mv "$candidate_dir" "$release_dir"

docker stop --time 15 "$live" >/dev/null
docker rename "$live" "$retired"
backend_switched=true
run_container "$live" "$candidate_env" --restart unless-stopped -p 127.0.0.1:8000:8000
wait_healthy "$live" || fail "replacement live backend did not become healthy"
assert_runtime_shape "$live" || fail "replacement live runtime shape differs"
internal_get "$live" /release-contract >"$state_dir/live-contract.json"
compare_contract "$release_dir/release.json" "$state_dir/live-contract.json"

ln -s "$release_dir" "$state_dir/current-next"
mv -Tf "$state_dir/current-next" "$current_link"
frontend_switched=true

for _ in $(seq 1 10); do
  internal_get "$live" /health >/dev/null
done
test "$(readlink -f "$current_link")" = "$release_dir"
cmp -s "$release_dir/release.json" "$current_link/release.json"

docker rm -f "$canary" >/dev/null
trap - ERR INT TERM
echo '{"wallet_contract":"live","web_commit":"abc128df5432ca294793dbc90561ebcd8ecc0921","strict_raw_pin_ingress":false,"retirement":false,"health_checks":10,"rollback_backend":"retained","rollback_frontend":"retained"}'
