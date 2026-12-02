#!/usr/bin/env bash
set -euo pipefail

source_container="svaultai-pinfree-rehearsal-api"
database_container="svaultai-pinfree-rehearsal-db"
candidate_container="svaultai-pinfree-full-rehearsal-06320583"
network_name="svaultai-pinfree-rehearsal-net"

for name in "$source_container" "$database_container"; do
  test "$(docker inspect --format '{{.State.Running}}' "$name")" = "true"
done

database_host="$({ docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$source_container"; } |
  python3 -c 'import sys,urllib.parse as u
for line in sys.stdin:
    if line.startswith("DATABASE_URL="):
        print(u.urlparse(line.rstrip().split("=",1)[1]).hostname or "")
        break')"
test "$database_host" = "$database_container"

if docker inspect "$candidate_container" >/dev/null 2>&1; then
  candidate_network="$(docker inspect --format \
    '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' \
    "$candidate_container")"
  test "$candidate_network" = "$network_name"
  docker rm -f "$candidate_container" >/dev/null
fi

env_file="$(mktemp /root/svaultai-pinfree-rehearsal-env.XXXXXX)"
trap 'rm -f "$env_file"' EXIT
chmod 600 "$env_file"
docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' \
  "$source_container" >"$env_file"

image_ref="$(docker inspect --format '{{.Config.Image}}' vaultai-backend)"

docker run -d --name "$candidate_container" \
  --label com.svaultai.purpose=strict-pinfree-rehearsal \
  --network "$network_name" \
  --env-file "$env_file" \
  --env APP_RELEASE=06320583f8720fc13e07e2fdfb4384203ebff97a \
  --env VAULTAI_LEGACY_PIN_LOGIN_DISABLED=true \
  --env VAULTAI_LEGACY_PIN_ROUTES_DISABLED=true \
  --env VAULTAI_STRICT_RAW_PIN_INGRESS_ENABLED=true \
  --env VAULTAI_ZK_RAW_PIN_CONTENT_DISABLED=true \
  --env VAULTAI_ZK_PIN_VERIFIER_RETIRE_ENABLED=false \
  --env VAULTAI_SIGNED_OFFER_PREBODY_PIN_FENCE_ENABLED=true \
  --env VAULTAI_SIGNED_READ_OFFERS_ENABLED=true \
  --env VAULTAI_SIGNED_FILE_CREATE_ENABLED=true \
  --env VAULTAI_SIGNED_FILE_MUTATION_ENABLED=true \
  --env VAULTAI_SIGNED_PASSWORD_ANALYSIS_ENABLED=true \
  --env VAULTAI_SIGNED_BENEFICIARY_OFFER_ENABLED=true \
  --env VAULTAI_SIGNED_AUTH_DEVICE_OFFER_ENABLED=true \
  --env VAULTAI_SIGNED_IMPORT_OFFER_ENABLED=true \
  --env VAULTAI_SIGNED_MEMORY_OFFER_ENABLED=true \
  --env VAULTAI_SIGNED_PRIVATE_CHAT_ENABLED=true \
  --env VAULTAI_ZK_NEW_FILE_V2_ENABLED=true \
  --env VAULTAI_ZK_FILE_DELETE_PROOF_ENABLED=true \
  --env VAULTAI_ZK_FILE_V2_RENAME_ENABLED=true \
  --env VAULTAI_ZK_IMPORT_SESSION_ACTIONS_ENABLED=true \
  --env VAULTAI_ZK_GENERAL_CHAT_ENABLED=true \
  --env VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED=false \
  --env VAULTAI_ZK_PRIVATE_MEDIA_ENABLED=true \
  --env VAULTAI_ZK_PRIVATE_LEGACY_MEDIA_ENABLED=true \
  --env VAULTAI_ZK_PRIVATE_AUDIO_VIDEO_ENABLED=true \
  --env VAULTAI_EXACT_SEARCH_EVIDENCE_APPROVAL_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_EXPORT_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_MEMORY_STAGE_CONFIRM_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_MEMORY_ON_DEMAND_ENABLED=true \
  --env VAULTAI_ZK_BENEFICIARY_PROOF_ENABLED=true \
  --env VAULTAI_ZK_BENEFICIARY_V2_PAIRING_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_BENEFICIARY_UPGRADE_ENABLED=true \
  --env VAULTAI_ZK_METADATA_INVENTORY_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_MIGRATION_STAGE_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_FILE_EXTRA_STAGE_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_FILE_EXTRA_V3_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_STAGE_RECOVERY_ENABLED=true \
  --env WALLET_BACKUP_V2_READ_ENABLED=true \
  --env WALLET_BACKUP_V2_WRITE_ENABLED=true \
  --env WALLET_BACKUP_V2_MIGRATION_ENABLED=true \
  --env VAULTAI_ZK_WALLET_BACKUP_SOURCE_BIND_ENABLED=true \
  --env WALLET_V2_READ_ENABLED=true \
  --env WALLET_V2_WRITE_ENABLED=true \
  --env WALLET_V2_MIGRATION_ENABLED=true \
  --env VAULTAI_ZK_LEGACY_ITEM_RETIRE_ENABLED=false \
  --env VAULTAI_ZK_SENSITIVE_WALLET_BACKUP_ITEM_RETIRE_ENABLED=false \
  --env VAULTAI_ZK_LEGACY_FILE_RETIRE_ENABLED=false \
  --env VAULTAI_ZK_LEGACY_FILE_EXTRA_RETIRE_ENABLED=false \
  "$image_ref" >/dev/null

for _ in $(seq 1 30); do
  if docker exec "$candidate_container" python -c \
      'import urllib.request; assert urllib.request.urlopen("http://127.0.0.1:8000/health",timeout=2).status == 200' \
      >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

docker exec -i "$candidate_container" python - <<'PY'
import json
import urllib.error
import urllib.request

base = "http://127.0.0.1:8000"

def request(path, *, headers=None, body=b"{}"):
    req = urllib.request.Request(
        base + path, data=body, method="POST",
        headers={"Content-Type": "application/json", **(headers or {})},
    )
    try:
        with urllib.request.urlopen(req, timeout=3) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read()

status, _ = request("/auth/login")
assert status == 426, status
status, payload = request("/auth/zk-login-finalize")
assert status == 426, (status, payload)
status, payload = request(
    "/auth/zk-login-finalize",
    headers={"X-SVaultAI-Strict-Pin-Free-Client": "v1"},
)
assert status in (400, 422), (status, payload)

with urllib.request.urlopen(base + "/health", timeout=3) as response:
    assert response.status == 200

print(json.dumps({
    "health": 200,
    "legacy_login_without_body": 426,
    "opaque_finalize_without_signal": 426,
    "opaque_finalize_with_signal_reached_validation": status,
    "database": "rehearsal",
    "retirement_enabled": False,
}, sort_keys=True))
PY
