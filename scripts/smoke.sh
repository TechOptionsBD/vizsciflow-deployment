#!/bin/bash
# ============================================================================
# vizsciflow — end-to-end smoke test (exercises the split through the frontend).
# Usage: ./deploy.sh smoke [env]   or   scripts/smoke.sh [env]
# ============================================================================
set -u
ENV="${1:-dev}"

# Pull FRONTEND_PORT from the env if available; default 5000.
COMMON_ENV="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/env/${ENV}/common.env"
[ -f "$COMMON_ENV" ] && { set -a; . "$COMMON_ENV"; set +a; }
BASE="http://localhost:${FRONTEND_PORT:-5000}"
EMAIL="${SMOKE_EMAIL:-fardushi@gmail.com}"
PASS="${SMOKE_PASSWORD:-aaa}"
JAR="$(mktemp)"; trap 'rm -f "$JAR"' EXIT

pass=0; fail=0
ok(){   echo "  PASS  $1"; pass=$((pass+1)); }
no(){   echo "  FAIL  $1"; fail=$((fail+1)); }
chk(){  local d="$1" got="$2" exp="$3"; [ "$got" = "$exp" ] && ok "$d ($got)" || no "$d (got $got, want $exp)"; }

echo "== vizsciflow smoke [$ENV] against $BASE =="

chk "frontend healthz"      "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/healthz")" "200"
chk "shell / renders"       "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/")"        "200"
chk "static served"         "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/static/styles.css")" "200"

csrf=$(curl -s -c "$JAR" "$BASE/auth/login" | grep -oP 'name="csrf_token"[^>]*value="\K[^"]+' | head -1)
chk "login POST -> redirect" \
    "$(curl -s -o /dev/null -w '%{http_code}' -b "$JAR" -c "$JAR" -X POST "$BASE/auth/login" \
        --data-urlencode "csrf_token=$csrf" --data-urlencode "email=$EMAIL" \
        --data-urlencode "password=$PASS" --data-urlencode "submit=Log In")" "302"

auth=$(curl -s -b "$JAR" "$BASE/api/whoami" | grep -o '"authenticated"[^,}]*' | head -1 | tr -d ' ')
chk "whoami authenticated"   "$auth" '"authenticated":true'
chk "GET /functions"         "$(curl -s -o /dev/null -w '%{http_code}' -b "$JAR" "$BASE/functions?datatypes=")" "200"

echo "== smoke result: $pass passed, $fail failed =="
[ "$fail" -eq 0 ]
