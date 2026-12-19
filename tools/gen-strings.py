import sys

S = [
    ("root", "Welcome to the Nightcore.app Polar service on Wasmtime."),
    ("notfound", "not found"),
    ("badreq", '{"message":"Bad request"}'),
    ("missingkey", '{"message":"Missing license key"}'),
    ("err_method", '{"message":"Method not allowed"}'),
    ("err_rate", '{"message":"Too many requests"}'),
    ("err_env", '{"message":"Missing environment variable"}'),
    ("err_up", '{"message":"Polar request failed"}'),
    ("err_use", '{"message":"Licence key is not valid"}'),
    ("err_act", '{"message":"Activation refused"}'),
    ("h_ct", "content-type"),
    ("ct_text", "text/plain; charset=utf-8"),
    ("ct_json", "application/json; charset=utf-8"),
    ("h_acao", "access-control-allow-origin"),
    ("h_acam", "access-control-allow-methods"),
    ("h_acah", "access-control-allow-headers"),
    ("h_vary", "vary"),
    ("v_methods", "GET, POST, OPTIONS"),
    ("origin", "origin"),
    ("h_auth", "authorization"),
    ("bearer", "Bearer "),
    ("h_ua", "user-agent"),
    ("v_ua", "nightcore-polar-wasm"),
    ("o_app", "https://nightcore.app"),
    ("o_local", "http://localhost:1337"),
    ("host_prod", "api.polar.sh"),
    ("host_sbx", "sandbox-api.polar.sh"),
    ("p_checkout", "/v1/checkouts/"),
    ("p_validate", "/v1/customer-portal/license-keys/validate"),
    ("p_activate", "/v1/customer-portal/license-keys/activate"),
    ("r_root", "/"),
    ("r_checkout", "/checkout"),
    ("r_validate", "/validate"),
    ("r_use", "/use"),
    ("r_activate", "/activate"),
    ("e_token", "POLAR_ACCESS_TOKEN"),
    ("e_product", "POLAR_PRODUCT_ID"),
    ("e_org", "POLAR_ORGANIZATION_ID"),
    ("e_benefit", "POLAR_BENEFIT_ID"),
    ("e_env", "POLAR_ENV"),
    ("v_sandbox", "sandbox"),
    ("v_production", "production"),
    ("j_ck_pre", '{"products":["'),
    ("j_ck_post", '"]}'),
    ("j_key_pre", '{"key":"'),
    ("j_org", '","organization_id":"'),
    ("j_ben", '","benefit_id":"'),
    ("j_act", '","activation_id":"'),
    ("j_label", '","label":"'),
    ("j_cond", '","conditions":{"instance":"'),
    ("j_cond_end", '"}'),
    ("j_end", "}"),
    ("j_inc", ',"increment_usage":1}'),
    ("k_key", "key"),
    ("k_instance", "instance"),
    ("k_act", "activation_id"),
    ("k_act_camel", "activationId"),
    ("n_url", '"url"'),
    ("n_status", '"status"'),
    ("n_limit", '"limit_usage"'),
    ("n_usage", '"usage"'),
    ("n_id", '"id"'),
    ("granted", "granted"),
    ("null", "null"),
    ("o_url_pre", '{"url":"'),
    ("o_act_pre", '{"activationId":"'),
    ("o_valid_t", '{"valid":true,"limitUsage":'),
    ("o_valid_f", '{"valid":false,"limitUsage":'),
    ("o_usage", ',"usage":'),
    ("o_close", "}"),
    ("o_use_t", '{"valid":true}'),
    ("o_use_f", '{"valid":false}'),
    ("quote", '"'),
]


def esc(s):
    return s.replace("\\", "\\\\").replace('"', '\\"')


off = 1024
out = [";; ---- string table (generated offsets) ----"]
for name, s in S:
    n = len(s.encode())
    out.append(f'  (data (i32.const {off}) "{esc(s)}")')
    out.append(f"  (global $S_{name} i32 (i32.const {off}))")
    out.append(f"  (global $L_{name} i32 (i32.const {n}))")
    off += (n + 7) // 8 * 8
assert off < 0x2000, off
print("\n".join(out))
print(f";; end {off}", file=sys.stderr)
