# Nightcore Polar API - Wasmtime/WAT

The Nightcore Polar service as a hand-written WAT `wasi:http` component, run with
`wasmtime serve` in Docker. Wasmtime **51.0.2**. The image checks the SHA-256 of
the Wasmtime and wasm-tools archives before unpacking, then AOT-compiles
`nightcore-api.cwasm` with that same `wasmtime` binary.

## Build and run

```sh
docker build -t nightcore-polar-wasm .
docker run --rm -p 8080:8080 --env-file env.example nightcore-polar-wasm
```

See `env.example`. Production (`polar.nightcore.app`) must not set `POLAR_ENV=sandbox`
and must not define `SANDBOX_*` variables. Sandbox is a separate deployment: set
`POLAR_ENV=sandbox` and put that organization's token, product, organization id,
and benefit id in the `POLAR_*` variables. `Origin` does not select credentials.

Outbound calls to Polar use `wasi:http` request options: 5s to connect, 10s to
the first response byte, 5s between body chunks. A timeout or a truncated body
(over 32 KiB) is `502`.

## Routes

| Route | Result |
| --- | --- |
| `GET /` | welcome text |
| `POST /checkout` | creates a Polar checkout for `POLAR_PRODUCT_ID`. Body may be empty. `{"url":"https://..."}` |
| `POST /validate` | JSON `{"key":"..."}`. Does not increment usage. `{"valid","limitUsage","usage"}` |
| `POST /use` | JSON `{"key":"..."}`. Validates and increments usage by 1. `200 {"valid":true}` or `400 {"valid":false}` |
| `GET` of `/checkout`, `/validate`, `/use` | `405` |
| `OPTIONS *` | CORS preflight (`204`) |

The license key is not read from the query string. Keys must be 16–128 printable
ASCII characters, with no `"` or `\`. Bodies larger than 512 bytes are `400`.
The outgoing JSON is capped so a long key cannot reach the checkout bearer token.

`POST /validate` and `POST /use` always send `POLAR_BENEFIT_ID`, so a key for
another benefit in the same organization does not validate. They call Polar's
public customer-portal validate endpoint and do not send `POLAR_ACCESS_TOKEN`.
The Nightcore benefit uses unlimited activations, so these calls do not send
`activation_id` or `conditions`.

### Quota

`limit_usage: null` means unlimited and is valid on both routes when the key is
granted.

`POST /validate` does not increment. When `limit_usage` is a number, the key is
valid only while uses remain: `usage < limit_usage`. At `usage = 9` and
`limit_usage = 10`, `valid` is `true`. At `usage = 10` and `limit_usage = 10`,
`valid` is `false`.

`POST /use` sends `increment_usage: 1`. Polar returns the usage after that
increment. The call that lands on the limit is still valid: `usage <= limit_usage`.
The 10th use (`usage = 10`, `limit_usage = 10`) returns `200 {"valid":true}`.
The 11th use is rejected by Polar and this server returns `400 {"valid":false}`.

Transport failures, and Polar statuses other than 200/400/403/404, are `502`,
not `valid: false`.

### Abuse limits

Each Wasmtime instance allows **10** `POST /checkout` calls and **30**
validate/use calls per **60 seconds**. The 31st license call in that window is
`429`. This is not a global limit: Wasmtime may run several instances, and an
instance is dropped after 128 requests or 60s idle
(`--max-instance-reuse-count`, `--idle-instance-timeout`), which resets the
counters. Put a real limiter in front of the process, for example nginx:

```nginx
limit_req_zone $binary_remote_addr zone=polar_checkout:1m rate=10r/m;
limit_req_zone $binary_remote_addr zone=polar_license:1m rate=30r/m;
```

## CORS

`Access-Control-Allow-Origin` is `https://nightcore.app` only, plus
`http://localhost:1337` when `POLAR_ENV=sandbox`. `https://nightcore--polar.deno.dev`
is not allowed. Allowed methods are `GET, POST, OPTIONS`.

## Frontend (`enjikaka/nightcore-app`)

This repo does not contain the app. Until the app changes, the old calls fail
with `405` and no longer touch Polar.

1. `GET /checkout` becomes `POST /checkout` with an empty body. The JSON is still `{"url":"..."}`. Handle `429` and `502`.
2. `GET /validate?key=` and `GET /use?key=` go away. The key must not be placed in the query string.

```js
await fetch("https://polar.nightcore.app/validate", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ key }),
});
await fetch("https://polar.nightcore.app/use", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ key }),
});
```

`/validate` is `200` with `valid`, `limitUsage` (`null` if unlimited), and `usage`.
`/use` is `200 {"valid":true}` or `400 {"valid":false}`. A Polar outage is `502`
for both.

Browsers on `http://localhost:1337` can call this API only when the server is
started with `POLAR_ENV=sandbox`. Production no longer sends CORS headers for
localhost or for the old Deno host.

## Layout

- `nightcore-api.wat` — the service. Polar calls go through `wasi:http/outgoing-handler`. JSON is built and read by hand, with a hard cap so the checkout token cannot be copied into a request body.
- `wit/nightcore.wit` — world = `wasi:http/proxy` + `wasi:cli/environment`.
- `tools/gen-strings.py` — regenerates the string table. Re-run and paste if you add strings.
- `tools/test-license.py` — core-module checks (quota boundary, key bounds, rate counters).
- `tools/test-routes.sh` — HTTP checks against a running server.
