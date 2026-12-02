#!/usr/bin/env bash
set -euo pipefail

live="vaultai-backend"
candidate="svaultai-strict-pinfree-canary-20261202"
retired="vaultai-backend-pre-strict-pinfree-20261202"
network="svaultai-production-v2-net"
apple_roots="/opt/svaultai/apple-roots"

state_dir="$(mktemp -d /root/svaultai-strict-pinfree-cutover.XXXXXX)"
chmod 700 "$state_dir"
original_env="$state_dir/original.env"
candidate_env="$state_dir/candidate.env"
switched=false

exists() { docker container inspect "$1" >/dev/null 2>&1; }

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

assert_strict_env() {
  local name="$1"
  local value
  for value in \
    VAULTAI_LEGACY_PIN_LOGIN_DISABLED=true \
    VAULTAI_LEGACY_PIN_ROUTES_DISABLED=true \
    VAULTAI_STRICT_RAW_PIN_INGRESS_ENABLED=true \
    VAULTAI_ZK_RAW_PIN_CONTENT_DISABLED=true \
    VAULTAI_ZK_GENERAL_CHAT_ENABLED=true \
    VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED=false \
    VAULTAI_ZK_VERIFIER_FREE_REGISTRATION_ENABLED=true; do
    docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$name" |
      grep -Fx "$value" >/dev/null
  done
}

probe_strict_contract() {
  local name="$1"
  docker exec -i "$name" python - <<'PY'
import json
import urllib.error
import urllib.request

base = "http://127.0.0.1:8000"

def post(path, headers=None):
    request = urllib.request.Request(
        base + path, data=b"{}", method="POST",
        headers={"Content-Type": "application/json", **(headers or {})},
    )
    try:
        with urllib.request.urlopen(request, timeout=3) as response:
            return response.status
    except urllib.error.HTTPError as exc:
        return exc.code

with urllib.request.urlopen(base + "/health", timeout=3) as response:
    assert response.status == 200
assert post("/auth/login") == 426
assert post("/chat") == 426
assert post("/auth/zk-login-finalize") == 426
assert post(
    "/auth/zk-login-finalize",
    {"X-SVaultAI-Strict-Pin-Free-Client": "v1"},
) in (400, 422)
print(json.dumps({"health": 200, "legacy_pin_routes": 426,
                  "old_opaque_client": 426, "strict_client": "accepted"},
                 sort_keys=True))
PY
}

rollback() {
  set +e
  if test "$switched" = true; then
    if exists "$live"; then docker rm -f "$live" >/dev/null 2>&1; fi
    if exists "$retired"; then
      docker rename "$retired" "$live" >/dev/null 2>&1
      docker start "$live" >/dev/null 2>&1
    fi
  fi
  if exists "$candidate"; then docker rm -f "$candidate" >/dev/null 2>&1; fi
  rm -rf "$state_dir"
}

trap rollback ERR INT TERM
trap 'rm -rf "$state_dir"' EXIT

exists "$live"
test "$(docker inspect --format '{{.State.Health.Status}}' "$live")" = "healthy"
! exists "$candidate"
! exists "$retired"
test "$(docker inspect --format '{{.HostConfig.NetworkMode}}' "$live")" = "$network"
test "$(docker inspect --format '{{.Config.User}}' "$live")" = "vaultai"
test "$(docker inspect --format '{{.Config.WorkingDir}}' "$live")" = "/app"
test "$(docker inspect --format '{{json .HostConfig.PortBindings}}' "$live")" = \
  '{"8000/tcp":[{"HostIp":"127.0.0.1","HostPort":"8000"}]}'

image="$(docker inspect --format '{{.Image}}' "$live")"
docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' \
  "$live" >"$original_env"
chmod 600 "$original_env"

ORIGINAL_ENV="$original_env" CANDIDATE_ENV="$candidate_env" python3 - <<'PY'
import os
from pathlib import Path

values = {}
for row in Path(os.environ["ORIGINAL_ENV"]).read_text().splitlines():
    if not row:
        continue
    key, value = row.split("=", 1)
    if key in values or "\n" in value or "\r" in value:
        raise SystemExit("unsafe or duplicate environment row")
    values[key] = value

values.update({
    "VAULTAI_LEGACY_PIN_LOGIN_DISABLED": "true",
    "VAULTAI_LEGACY_PIN_ROUTES_DISABLED": "true",
    "VAULTAI_STRICT_RAW_PIN_INGRESS_ENABLED": "true",
    "VAULTAI_ZK_RAW_PIN_CONTENT_DISABLED": "true",
    "VAULTAI_ZK_GENERAL_CHAT_ENABLED": "true",
    "VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED": "false",
    "VAULTAI_ZK_VERIFIER_FREE_REGISTRATION_ENABLED": "true",
    # Existing verifiers are retired separately only after the strict route
    # cutover has been proved live.
    "VAULTAI_ZK_PIN_VERIFIER_RETIRE_ENABLED": "false",
})
target = Path(os.environ["CANDIDATE_ENV"])
target.write_text("".join(f"{key}={value}\n" for key, value in values.items()))
target.chmod(0o600)
PY

run_container "$candidate" "$candidate_env" \
  --env INACTIVE_UNPAID_DELETE_ENABLED=false \
  --env FILE_SCAN_ENABLED=false \
  --env VAULTAI_CONCIERGE_BACKGROUND_ENABLED=false \
  --env VAULTAI_CRYPTO_MAINNET_SEND_PAUSED=true \
  --env VAULTAI_CRYPTO_SOLANA_SEND_PAUSED=true \
  --env VAULTAI_CRYPTO_TRON_SEND_PAUSED=true
wait_healthy "$candidate"
assert_strict_env "$candidate"
probe_strict_contract "$candidate"

docker stop --time 15 "$live" >/dev/null
docker rename "$live" "$retired"
switched=true
run_container "$live" "$candidate_env" --restart unless-stopped \
  -p 127.0.0.1:8000:8000
wait_healthy "$live"
assert_strict_env "$live"
probe_strict_contract "$live"

docker rm -f "$candidate" >/dev/null
trap - ERR INT TERM
echo '{"strict_pinfree":"live","legacy_pin_routes":426,"old_opaque_clients":426,"verifier_free_registration":true,"rollback_container":"retained"}'
