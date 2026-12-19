#!/usr/bin/env bash
# HTTP checks. Polar credentials are not required; checkout should fail closed at Polar.
set -euo pipefail
BASE="${BASE:-http://127.0.0.1:8080}"
fail=0

check() {
  local name="$1" want="$2" got="$3"
  if [[ "$got" == "$want" ]]; then
    echo "ok  $name ($got)"
  else
    echo "FAIL $name (got $got, want $want)"
    echo " body: $(head -c 200 /tmp/nc-body)"
    fail=1
  fi
}

code() {
  curl -sS --max-time 15 -o /tmp/nc-body -D /tmp/nc-hdr -w '%{http_code}' "$@"
}

has_header() {
  local name="$1" value="$2"
  if grep -qi "^${name}: ${value}" /tmp/nc-hdr; then
    echo "ok  header ${name}"
  else
    echo "FAIL missing ${name}: ${value}"
    fail=1
  fi
}

no_header_value() {
  local name="$1" value="$2"
  if grep -qi "^${name}: ${value}" /tmp/nc-hdr; then
    echo "FAIL unexpected ${name}: ${value}"
    fail=1
  else
    echo "ok  no ${name} ${value}"
  fi
}

echo "-- welcome and production CORS"
check "GET /" 200 "$(code -H 'Origin: https://nightcore.app' "$BASE/")"
has_header 'access-control-allow-origin' 'https://nightcore.app'
check "GET / localhost" 200 "$(code -H 'Origin: http://localhost:1337' "$BASE/")"
no_header_value 'access-control-allow-origin' 'http://localhost:1337'
check "GET / deno" 200 "$(code -H 'Origin: https://nightcore--polar.deno.dev' "$BASE/")"
no_header_value 'access-control-allow-origin' 'https://nightcore--polar.deno.dev'

echo "-- old GET methods do not accept a key"
check "GET /checkout" 405 "$(code "$BASE/checkout")"
grep -q 'Method not allowed' /tmp/nc-body
check "GET /validate" 405 "$(code "$BASE/validate?key=SECRET-KEY-VALUE")"
grep -q 'Method not allowed' /tmp/nc-body
if grep -q 'SECRET-KEY-VALUE' /tmp/nc-body; then
  echo "FAIL validate echoed the key"
  fail=1
else
  echo "ok  key not echoed"
fi
check "GET /use" 405 "$(code "$BASE/use?key=SECRET-KEY-VALUE")"
check "GET /activate" 404 "$(code "$BASE/activate")"
check "POST /activate" 404 "$(code -X POST -H 'Content-Type: application/json' --data '{"key":"ABCDEFGHIJKLMNOP"}' "$BASE/activate")"

echo "-- preflight"
check "OPTIONS /use" 204 "$(code -X OPTIONS -H 'Origin: https://nightcore.app' -H 'Access-Control-Request-Method: POST' "$BASE/use")"
has_header 'access-control-allow-methods' 'GET, POST, OPTIONS'

echo "-- bad license bodies never look valid"
check "empty validate" 400 "$(code -X POST -H 'Content-Type: application/json' --data '{}' "$BASE/validate")"
check "long key" 400 "$(code -X POST -H 'Content-Type: application/json' \
  --data "{\"key\":\"$(python3 -c 'print("A"*200)')\"}" "$BASE/validate")"
check "quote in key" 400 "$(code -X POST -H 'Content-Type: application/json' \
  --data '{"key":"ABCD\"EFGHIJKLMNOP"}' "$BASE/validate")"
BIG=$(python3 -c 'print("{" + "x"*600 + "}")')
check "oversize body" 400 "$(code -X POST -H 'Content-Type: application/json' --data "$BIG" "$BASE/use")"
# A body with only the key must get past local validation. Polar then answers.
got="$(code -X POST -H 'Content-Type: application/json' --data '{"key":"ABCDEFGHIJKLMNOP"}' "$BASE/validate")"
if [[ "$got" == "200" || "$got" == "502" ]]; then
  echo "ok  key-only validate ($got)"
else
  echo "FAIL key-only validate (got $got, want 200 or 502)"
  echo " body: $(head -c 200 /tmp/nc-body)"
  fail=1
fi
if grep -q 'activation' /tmp/nc-body; then
  echo "FAIL validate response mentions activation"
  fail=1
fi

echo "-- checkout reaches Polar and fails closed (fake token)"
check "POST /checkout" 502 "$(code -X POST -H 'Origin: http://localhost:1337' "$BASE/checkout")"
no_header_value 'access-control-allow-origin' 'http://localhost:1337'
if grep -q 'test-token' /tmp/nc-body; then
  echo "FAIL checkout body leaked the token"
  fail=1
else
  echo "ok  token not in checkout error"
fi

echo "-- per-instance license budget"
# The requests above already consumed some of the 30. Drive until 429, but cap the loop.
seen429=0
i=0
while [[ "$i" -lt 40 ]]; do
  got="$(code -X POST -H 'Content-Type: application/json' --data '{}' "$BASE/validate")"
  if [[ "$got" == "429" ]]; then
    seen429=1
    break
  fi
  if [[ "$got" != "400" ]]; then
    echo "FAIL validate burst status $got"
    fail=1
    break
  fi
  i=$((i + 1))
done
if [[ "$seen429" == 1 ]]; then
  echo "ok  rate limit 429 after ${i} extra 400s"
  grep -q 'Too many requests' /tmp/nc-body
else
  echo "FAIL never got 429"
  fail=1
fi

if [[ "${SANDBOX_BASE:-}" != "" ]]; then
  echo "-- sandbox CORS"
  BASE="$SANDBOX_BASE"
  check "sandbox GET /" 200 "$(code -H 'Origin: http://localhost:1337' "$BASE/")"
  has_header 'access-control-allow-origin' 'http://localhost:1337'
  check "sandbox deno" 200 "$(code -H 'Origin: https://nightcore--polar.deno.dev' "$BASE/")"
  no_header_value 'access-control-allow-origin' 'https://nightcore--polar.deno.dev'
fi

if [[ "$fail" != 0 ]]; then
  exit 1
fi
echo "route checks passed"
