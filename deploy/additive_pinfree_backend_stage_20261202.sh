#!/usr/bin/env bash
set -euo pipefail

live="vaultai-backend"
canary="svaultai-additive-pinfree-canary-20261202"
retired="vaultai-backend-pre-additive-pinfree-20261202"
network="svaultai-production-v2-net"
expected_revision="e808f267c6e3ea2f7b0f81c6b9b04a13dab329de"
apple_roots="/opt/svaultai/apple-roots"

state_dir="$(mktemp -d /root/svaultai-additive-pinfree.XXXXXX)"
chmod 700 "$state_dir"
trap 'rm -rf "$state_dir"' EXIT
original_env="$state_dir/original.env"
candidate_env="$state_dir/candidate.env"
contract_before="$state_dir/contract-before.json"

fail() {
  echo "additive PIN-free stage failed: $*" >&2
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

internal_get "$live" /release-contract >"$contract_before"

ORIGINAL_ENV="$original_env" CANDIDATE_ENV="$candidate_env" python3 - <<'PY'
import os
from pathlib import Path

source = Path(os.environ["ORIGINAL_ENV"])
target = Path(os.environ["CANDIDATE_ENV"])
rows = source.read_text().splitlines()
values = {}
for row in rows:
    if not row:
        continue
    if "=" not in row:
        raise SystemExit("invalid environment row")
    key, value = row.split("=", 1)
    if key in values or "\n" in value or "\r" in value:
        raise SystemExit("unsafe or duplicate environment row")
    values[key] = value

overlay = {
    "VAULTAI_STRICT_RAW_PIN_INGRESS_ENABLED": "false",
    "VAULTAI_LEGACY_PIN_ROUTES_DISABLED": "false",
    "VAULTAI_ZK_RAW_PIN_CONTENT_DISABLED": "false",
    "VAULTAI_ZK_PIN_VERIFIER_RETIRE_ENABLED": "false",
    "VAULTAI_SIGNED_OFFER_PREBODY_PIN_FENCE_ENABLED": "true",
    "VAULTAI_SIGNED_READ_OFFERS_ENABLED": "true",
    "VAULTAI_SIGNED_FILE_CREATE_ENABLED": "true",
    "VAULTAI_SIGNED_FILE_MUTATION_ENABLED": "true",
    "VAULTAI_SIGNED_PASSWORD_ANALYSIS_ENABLED": "true",
    "VAULTAI_SIGNED_BENEFICIARY_OFFER_ENABLED": "true",
    "VAULTAI_SIGNED_AUTH_DEVICE_OFFER_ENABLED": "true",
    "VAULTAI_SIGNED_IMPORT_OFFER_ENABLED": "true",
    "VAULTAI_SIGNED_MEMORY_OFFER_ENABLED": "true",
    "VAULTAI_SIGNED_PRIVATE_CHAT_ENABLED": "true",
    "VAULTAI_ZK_NEW_FILE_V2_ENABLED": "true",
    "VAULTAI_ZK_FILE_DELETE_PROOF_ENABLED": "true",
    "VAULTAI_ZK_FILE_V2_RENAME_ENABLED": "true",
    "VAULTAI_ZK_IMPORT_SESSION_ACTIONS_ENABLED": "true",
    "VAULTAI_ZK_GENERAL_CHAT_ENABLED": "true",
    "VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED": "true",
    "VAULTAI_ZK_PRIVATE_MEDIA_ENABLED": "true",
    "VAULTAI_ZK_PRIVATE_LEGACY_MEDIA_ENABLED": "true",
    "VAULTAI_ZK_PRIVATE_AUDIO_VIDEO_ENABLED": "true",
    "VAULTAI_EXACT_SEARCH_EVIDENCE_APPROVAL_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_EXPORT_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_MEMORY_STAGE_CONFIRM_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_MEMORY_ON_DEMAND_ENABLED": "true",
    "VAULTAI_ZK_BENEFICIARY_PROOF_ENABLED": "true",
    "VAULTAI_ZK_BENEFICIARY_V2_PAIRING_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_BENEFICIARY_UPGRADE_ENABLED": "true",
    "VAULTAI_ZK_METADATA_INVENTORY_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_MIGRATION_STAGE_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_FILE_EXTRA_STAGE_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_FILE_EXTRA_V3_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_STAGE_RECOVERY_ENABLED": "true",
    "VAULTAI_ZK_LEGACY_ITEM_RETIRE_ENABLED": "false",
    "VAULTAI_ZK_SENSITIVE_WALLET_BACKUP_ITEM_RETIRE_ENABLED": "false",
    "VAULTAI_ZK_LEGACY_FILE_RETIRE_ENABLED": "false",
    "VAULTAI_ZK_LEGACY_FILE_EXTRA_RETIRE_ENABLED": "false",
}
values.update(overlay)
target.write_text("".join(f"{key}={value}\n" for key, value in values.items()))
target.chmod(0o600)
PY

# Canary uses the live database only for startup/health; all scheduled or
# transaction-broadcasting work is disabled for this extra process.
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
cmp -s "$contract_before" "$state_dir/canary-contract.json" || fail "additive flags changed public contract"

docker stop --time 15 "$live" >/dev/null
docker rename "$live" "$retired"

rollback() {
  set +e
  if exists "$live"; then docker rm -f "$live" >/dev/null 2>&1; fi
  if exists "$retired"; then
    docker rename "$retired" "$live" >/dev/null 2>&1
    docker start "$live" >/dev/null 2>&1
  fi
}

trap 'rollback; rm -rf "$state_dir"' ERR
run_container "$live" "$candidate_env" --restart unless-stopped -p 127.0.0.1:8000:8000
wait_healthy "$live"
assert_runtime_shape "$live"
internal_get "$live" /release-contract >"$state_dir/live-contract.json"
cmp -s "$contract_before" "$state_dir/live-contract.json"
for _ in $(seq 1 10); do
  internal_get "$live" /health >/dev/null
done

trap 'rm -rf "$state_dir"' EXIT
docker rm -f "$canary" >/dev/null
echo '{"additive_pinfree_stage":"live","strict_raw_pin_ingress":false,"retirement":false,"health_checks":10,"public_contract":"unchanged","rollback_container":"retained"}'
