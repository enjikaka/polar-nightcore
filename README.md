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
| `POST /activate` | JSON `{"key","instance"}`. Reserves one activation seat. `{"activationId":"..."}` |
| `POST /validate` | JSON `{"key","instance","activation_id"}`. `{"valid","limitUsage","usage"}` |
| `POST /use` | same body as validate, and increments usage by 1. `200 {"valid":true}` or `400 {"valid":false}` |
| `GET` of `/checkout`, `/activate`, `/validate`, `/use` | `405` |
| `OPTIONS *` | CORS preflight (`204`) |

`activation_id` may also be spelled `activationId`. The license key is not read
from the query string. Keys must be 16–128 printable ASCII characters. `instance`
is a stable per-install id, 8–64 of the same characters, sent again on every
validate and use. Bodies larger than 512 bytes are `400`.

`limit_usage: null` from Polar means unlimited. A use that lands exactly on the
limit is still valid. `usage` above the limit is not. Transport failures are
`502`, not `valid: false`.

### Abuse limits

Each Wasmtime instance allows **10** `POST /checkout` calls and **30**
activate/validate/use calls per **60 seconds**. The 31st license call in that
window is `429`. This is not a global limit: Wasmtime may run several instances,
and an instance is dropped after 128 requests or 60s idle
(`--max-instance-reuse-count`, `--idle-instance-timeout`), which resets the counters. Put a real limiter in front of the process, for
example nginx:

```nginx
limit_req_zone $binary_remote_addr zone=polar_checkout:1m rate=10r/m;
limit_req_zone $binary_remote_addr zone=polar_license:1m rate=30r/m;
```

## Activations

`POST /validate` and `POST /use` always send `POLAR_BENEFIT_ID`, so a key for
another benefit in the same organization does not validate. They also send
`activation_id` and `conditions.instance`. Polar then rejects a key that has no
matching activation.

The license benefit has to have **Limit Activations** set (Polar's default is
unlimited, and activate then returns 403). Suggested flow in the app:

1. Once per install, `POST /activate` with the license key and a stable `instance` id. Store `activationId`.
2. On later launches, `POST /validate` or `POST /use` with the same `instance` and that `activation_id`.

Copying the key to another install consumes another seat. When the seat limit
is full, activate returns `403 {"message":"Activation refused"}`. A 403 is also
what Polar returns when the benefit has activations disabled, the key is
revoked, or it is expired.

## CORS

`Access-Control-Allow-Origin` is `https://nightcore.app` only, plus
`http://localhost:1337` when `POLAR_ENV=sandbox`. `https://nightcore--polar.deno.dev`
is not allowed. Allowed methods are `GET, POST, OPTIONS`.

## Frontend (`enjikaka/nightcore-app`)

This repo does not contain the app. Until the app changes, the old calls fail
with `405` and no longer touch Polar.

1. `GET /checkout` becomes `POST /checkout` with an empty body. The JSON is still `{"url":"..."}`. Handle `429` and `502`.
2. `GET /validate?key=` and `GET /use?key=` go away. The key must not be placed in the query string.
3. On first unlock, pick a stable install id and:

```js
const activated = await fetch("https://polar.nightcore.app/activate", {
  method: "POST",
  headers: { "Content-Type": "application/json", Origin: "https://nightcore.app" },
  body: JSON.stringify({ key, instance }),
});
// 200 {"activationId":"..."} — store both instance and activationId
// 403 activation refused (seat limit, or the benefit has no activation limit)
```

4. Validate and consume:

```js
await fetch("https://polar.nightcore.app/validate", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ key, instance, activation_id: activationId }),
});
await fetch("https://polar.nightcore.app/use", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ key, instance, activation_id: activationId }),
});
```

`/validate` is `200` with `valid`, `limitUsage` (`null` if unlimited), and `usage`.
`/use` is `200 {"valid":true}` or `400 {"valid":false}`. A Polar outage is `502`
for both. `limitUsage: null` is a valid license, and the call that reaches the
usage limit is still `valid: true`.

5. Browsers on `http://localhost:1337` can call this API only when the server
   is started with `POLAR_ENV=sandbox`. Production no longer sends CORS headers
   for localhost or for the old Deno host.

## Layout

- `nightcore-api.wat` — the service. Polar calls go through `wasi:http/outgoing-handler`. JSON is built and read by hand, with a hard cap so the checkout token cannot be copied into a request body.
- `wit/nightcore.wit` — world = `wasi:http/proxy` + `wasi:cli/environment`.
- `tools/gen-strings.py` — regenerates the string table. Re-run and paste if you add strings.
- `tools/test-license.py` — core-module checks (quota, key bounds, rate counters).
- `tools/test-routes.sh` — HTTP checks against a running server.
