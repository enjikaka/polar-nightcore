;; nightcore-api.wat - wasi:http handler written by hand.
;;
;;   GET  /            -> welcome text
;;   POST /checkout    -> creates a Polar checkout, returns {"url": ...}
;;   POST /validate    -> validates a license key for POLAR_BENEFIT_ID
;;   POST /use         -> validates and increments usage by 1
;;   GET of those routes, and any other method, is 405.
;;   The benefit uses unlimited activations, so validate does not send
;;   activation_id or conditions.
;;
;; Sandbox is selected only by POLAR_ENV=sandbox (api host). Credentials are
;; always POLAR_ACCESS_TOKEN / POLAR_PRODUCT_ID / POLAR_ORGANIZATION_ID /
;; POLAR_BENEFIT_ID. Origin never selects credentials.
;;
;; Memory map (16 pages = 1 MiB):
;;   0x0000..0x03FF  scratch / canonical-ABI return areas
;;   0x0400..0x1FFF  string table (generated; live data starts at 1024)
;;   0x2000..0x27FF  outgoing JSON body (hard cap, never reaches the token)
;;   0x2800..0x2FFF  our JSON response
;;   0x3000..0x3FFF  "Bearer <token>" for checkout only
;;   0x4000..0xBFFF  Polar response (32 KiB)
;;   0xC000..0xC1FF  incoming POST body (512 bytes)
;;   0xC200..0xC27F  license key (max 128)
;;   0x10000..       bump heap for cabi_realloc (env strings live here)
;;
;; Outgoing bodies are built only with $put_lim, whose end address is 0x2800,
;; so a long key cannot spill into the bearer token at 0x3000.

(module
  ;; ---- wasi:http/types ----
  (import "cm32p2|wasi:http/types@0.2" "[constructor]fields"
    (func $fields_new (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]fields.append"
    (func $fields_append (param i32 i32 i32 i32 i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]fields.get"
    (func $fields_get (param i32 i32 i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "fields_drop"
    (func $fields_drop (param i32)))
  (import "cm32p2|wasi:http/types@0.2" "[constructor]outgoing-response"
    (func $resp_new (param i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]outgoing-response.set-status-code"
    (func $resp_set_status (param i32 i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]outgoing-response.body"
    (func $resp_body (param i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]outgoing-body.write"
    (func $body_write (param i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "[static]outgoing-body.finish"
    (func $body_finish (param i32 i32 i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "[static]response-outparam.set"
    (func $outparam_set (param i32 i32 i32 i32 i64 i32 i32 i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]incoming-request.method"
    (func $req_method (param i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]incoming-request.path-with-query"
    (func $req_path (param i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]incoming-request.headers"
    (func $req_headers (param i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]incoming-request.consume"
    (func $req_consume (param i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "incoming-request_drop"
    (func $req_drop (param i32)))

  ;; outgoing requests
  (import "cm32p2|wasi:http/types@0.2" "[constructor]outgoing-request"
    (func $oreq_new (param i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]outgoing-request.body"
    (func $oreq_body (param i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]outgoing-request.set-method"
    (func $oreq_set_method (param i32 i32 i32 i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]outgoing-request.set-scheme"
    (func $oreq_set_scheme (param i32 i32 i32 i32 i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]outgoing-request.set-authority"
    (func $oreq_set_authority (param i32 i32 i32 i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]outgoing-request.set-path-with-query"
    (func $oreq_set_path (param i32 i32 i32 i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[constructor]request-options"
    (func $ropt_new (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]request-options.set-connect-timeout"
    (func $ropt_set_connect (param i32 i32 i64) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]request-options.set-first-byte-timeout"
    (func $ropt_set_first (param i32 i32 i64) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]request-options.set-between-bytes-timeout"
    (func $ropt_set_between (param i32 i32 i64) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "request-options_drop"
    (func $ropt_drop (param i32)))
  (import "cm32p2|wasi:http/outgoing-handler@0.2" "handle"
    (func $outgoing_handle (param i32 i32 i32 i32)))

  ;; incoming responses
  (import "cm32p2|wasi:http/types@0.2" "[method]future-incoming-response.subscribe"
    (func $fut_subscribe (param i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]future-incoming-response.get"
    (func $fut_get (param i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "future-incoming-response_drop"
    (func $fut_drop (param i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]incoming-response.status"
    (func $iresp_status (param i32) (result i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]incoming-response.consume"
    (func $iresp_consume (param i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "incoming-response_drop"
    (func $iresp_drop (param i32)))
  (import "cm32p2|wasi:http/types@0.2" "[method]incoming-body.stream"
    (func $ibody_stream (param i32 i32)))
  (import "cm32p2|wasi:http/types@0.2" "incoming-body_drop"
    (func $ibody_drop (param i32)))

  ;; ---- wasi:io / clocks ----
  (import "cm32p2|wasi:io/streams@0.2" "[method]output-stream.blocking-write-and-flush"
    (func $stream_write (param i32 i32 i32 i32)))
  (import "cm32p2|wasi:io/streams@0.2" "output-stream_drop"
    (func $stream_drop (param i32)))
  (import "cm32p2|wasi:io/streams@0.2" "[method]input-stream.blocking-read"
    (func $istream_read (param i32 i64 i32)))
  (import "cm32p2|wasi:io/streams@0.2" "input-stream_drop"
    (func $istream_drop (param i32)))
  (import "cm32p2|wasi:io/poll@0.2" "[method]pollable.block"
    (func $pollable_block (param i32)))
  (import "cm32p2|wasi:io/poll@0.2" "pollable_drop"
    (func $pollable_drop (param i32)))
  (import "cm32p2|wasi:clocks/monotonic-clock@0.2" "now"
    (func $clock_now (result i64)))

  ;; ---- wasi:cli ----
  (import "cm32p2|wasi:cli/environment@0.2" "get-environment"
    (func $get_environment (param i32)))

  (memory (export "cm32p2_memory") 16)


;; ---- string table (generated offsets) ----
  (data (i32.const 1024) "Welcome to the Nightcore.app Polar service on Wasmtime.")
  (global $S_root i32 (i32.const 1024))
  (global $L_root i32 (i32.const 55))
  (data (i32.const 1080) "not found")
  (global $S_notfound i32 (i32.const 1080))
  (global $L_notfound i32 (i32.const 9))
  (data (i32.const 1096) "{\"message\":\"Bad request\"}")
  (global $S_badreq i32 (i32.const 1096))
  (global $L_badreq i32 (i32.const 25))
  (data (i32.const 1128) "{\"message\":\"Missing license key\"}")
  (global $S_missingkey i32 (i32.const 1128))
  (global $L_missingkey i32 (i32.const 33))
  (data (i32.const 1168) "{\"message\":\"Method not allowed\"}")
  (global $S_err_method i32 (i32.const 1168))
  (global $L_err_method i32 (i32.const 32))
  (data (i32.const 1200) "{\"message\":\"Too many requests\"}")
  (global $S_err_rate i32 (i32.const 1200))
  (global $L_err_rate i32 (i32.const 31))
  (data (i32.const 1232) "{\"message\":\"Missing environment variable\"}")
  (global $S_err_env i32 (i32.const 1232))
  (global $L_err_env i32 (i32.const 42))
  (data (i32.const 1280) "{\"message\":\"Polar request failed\"}")
  (global $S_err_up i32 (i32.const 1280))
  (global $L_err_up i32 (i32.const 34))
  (data (i32.const 1320) "{\"message\":\"Licence key is not valid\"}")
  (global $S_err_use i32 (i32.const 1320))
  (global $L_err_use i32 (i32.const 38))
  (data (i32.const 1360) "content-type")
  (global $S_h_ct i32 (i32.const 1360))
  (global $L_h_ct i32 (i32.const 12))
  (data (i32.const 1376) "text/plain; charset=utf-8")
  (global $S_ct_text i32 (i32.const 1376))
  (global $L_ct_text i32 (i32.const 25))
  (data (i32.const 1408) "application/json; charset=utf-8")
  (global $S_ct_json i32 (i32.const 1408))
  (global $L_ct_json i32 (i32.const 31))
  (data (i32.const 1440) "access-control-allow-origin")
  (global $S_h_acao i32 (i32.const 1440))
  (global $L_h_acao i32 (i32.const 27))
  (data (i32.const 1472) "access-control-allow-methods")
  (global $S_h_acam i32 (i32.const 1472))
  (global $L_h_acam i32 (i32.const 28))
  (data (i32.const 1504) "access-control-allow-headers")
  (global $S_h_acah i32 (i32.const 1504))
  (global $L_h_acah i32 (i32.const 28))
  (data (i32.const 1536) "vary")
  (global $S_h_vary i32 (i32.const 1536))
  (global $L_h_vary i32 (i32.const 4))
  (data (i32.const 1544) "GET, POST, OPTIONS")
  (global $S_v_methods i32 (i32.const 1544))
  (global $L_v_methods i32 (i32.const 18))
  (data (i32.const 1568) "origin")
  (global $S_origin i32 (i32.const 1568))
  (global $L_origin i32 (i32.const 6))
  (data (i32.const 1576) "authorization")
  (global $S_h_auth i32 (i32.const 1576))
  (global $L_h_auth i32 (i32.const 13))
  (data (i32.const 1592) "Bearer ")
  (global $S_bearer i32 (i32.const 1592))
  (global $L_bearer i32 (i32.const 7))
  (data (i32.const 1600) "user-agent")
  (global $S_h_ua i32 (i32.const 1600))
  (global $L_h_ua i32 (i32.const 10))
  (data (i32.const 1616) "nightcore-polar-wasm")
  (global $S_v_ua i32 (i32.const 1616))
  (global $L_v_ua i32 (i32.const 20))
  (data (i32.const 1640) "https://nightcore.app")
  (global $S_o_app i32 (i32.const 1640))
  (global $L_o_app i32 (i32.const 21))
  (data (i32.const 1664) "http://localhost:1337")
  (global $S_o_local i32 (i32.const 1664))
  (global $L_o_local i32 (i32.const 21))
  (data (i32.const 1688) "api.polar.sh")
  (global $S_host_prod i32 (i32.const 1688))
  (global $L_host_prod i32 (i32.const 12))
  (data (i32.const 1704) "sandbox-api.polar.sh")
  (global $S_host_sbx i32 (i32.const 1704))
  (global $L_host_sbx i32 (i32.const 20))
  (data (i32.const 1728) "/v1/checkouts/")
  (global $S_p_checkout i32 (i32.const 1728))
  (global $L_p_checkout i32 (i32.const 14))
  (data (i32.const 1744) "/v1/customer-portal/license-keys/validate")
  (global $S_p_validate i32 (i32.const 1744))
  (global $L_p_validate i32 (i32.const 41))
  (data (i32.const 1792) "/")
  (global $S_r_root i32 (i32.const 1792))
  (global $L_r_root i32 (i32.const 1))
  (data (i32.const 1800) "/checkout")
  (global $S_r_checkout i32 (i32.const 1800))
  (global $L_r_checkout i32 (i32.const 9))
  (data (i32.const 1816) "/validate")
  (global $S_r_validate i32 (i32.const 1816))
  (global $L_r_validate i32 (i32.const 9))
  (data (i32.const 1832) "/use")
  (global $S_r_use i32 (i32.const 1832))
  (global $L_r_use i32 (i32.const 4))
  (data (i32.const 1840) "POLAR_ACCESS_TOKEN")
  (global $S_e_token i32 (i32.const 1840))
  (global $L_e_token i32 (i32.const 18))
  (data (i32.const 1864) "POLAR_PRODUCT_ID")
  (global $S_e_product i32 (i32.const 1864))
  (global $L_e_product i32 (i32.const 16))
  (data (i32.const 1880) "POLAR_ORGANIZATION_ID")
  (global $S_e_org i32 (i32.const 1880))
  (global $L_e_org i32 (i32.const 21))
  (data (i32.const 1904) "POLAR_BENEFIT_ID")
  (global $S_e_benefit i32 (i32.const 1904))
  (global $L_e_benefit i32 (i32.const 16))
  (data (i32.const 1920) "POLAR_ENV")
  (global $S_e_env i32 (i32.const 1920))
  (global $L_e_env i32 (i32.const 9))
  (data (i32.const 1936) "sandbox")
  (global $S_v_sandbox i32 (i32.const 1936))
  (global $L_v_sandbox i32 (i32.const 7))
  (data (i32.const 1944) "production")
  (global $S_v_production i32 (i32.const 1944))
  (global $L_v_production i32 (i32.const 10))
  (data (i32.const 1960) "{\"products\":[\"")
  (global $S_j_ck_pre i32 (i32.const 1960))
  (global $L_j_ck_pre i32 (i32.const 14))
  (data (i32.const 1976) "\"]}")
  (global $S_j_ck_post i32 (i32.const 1976))
  (global $L_j_ck_post i32 (i32.const 3))
  (data (i32.const 1984) "{\"key\":\"")
  (global $S_j_key_pre i32 (i32.const 1984))
  (global $L_j_key_pre i32 (i32.const 8))
  (data (i32.const 1992) "\",\"organization_id\":\"")
  (global $S_j_org i32 (i32.const 1992))
  (global $L_j_org i32 (i32.const 21))
  (data (i32.const 2016) "\",\"benefit_id\":\"")
  (global $S_j_ben i32 (i32.const 2016))
  (global $L_j_ben i32 (i32.const 16))
  (data (i32.const 2032) "}")
  (global $S_j_end i32 (i32.const 2032))
  (global $L_j_end i32 (i32.const 1))
  (data (i32.const 2040) ",\"increment_usage\":1}")
  (global $S_j_inc i32 (i32.const 2040))
  (global $L_j_inc i32 (i32.const 21))
  (data (i32.const 2064) "key")
  (global $S_k_key i32 (i32.const 2064))
  (global $L_k_key i32 (i32.const 3))
  (data (i32.const 2072) "\"url\"")
  (global $S_n_url i32 (i32.const 2072))
  (global $L_n_url i32 (i32.const 5))
  (data (i32.const 2080) "\"status\"")
  (global $S_n_status i32 (i32.const 2080))
  (global $L_n_status i32 (i32.const 8))
  (data (i32.const 2088) "\"limit_usage\"")
  (global $S_n_limit i32 (i32.const 2088))
  (global $L_n_limit i32 (i32.const 13))
  (data (i32.const 2104) "\"usage\"")
  (global $S_n_usage i32 (i32.const 2104))
  (global $L_n_usage i32 (i32.const 7))
  (data (i32.const 2112) "granted")
  (global $S_granted i32 (i32.const 2112))
  (global $L_granted i32 (i32.const 7))
  (data (i32.const 2120) "null")
  (global $S_null i32 (i32.const 2120))
  (global $L_null i32 (i32.const 4))
  (data (i32.const 2128) "{\"url\":\"")
  (global $S_o_url_pre i32 (i32.const 2128))
  (global $L_o_url_pre i32 (i32.const 8))
  (data (i32.const 2136) "{\"valid\":true,\"limitUsage\":")
  (global $S_o_valid_t i32 (i32.const 2136))
  (global $L_o_valid_t i32 (i32.const 27))
  (data (i32.const 2168) "{\"valid\":false,\"limitUsage\":")
  (global $S_o_valid_f i32 (i32.const 2168))
  (global $L_o_valid_f i32 (i32.const 28))
  (data (i32.const 2200) ",\"usage\":")
  (global $S_o_usage i32 (i32.const 2200))
  (global $L_o_usage i32 (i32.const 9))
  (data (i32.const 2216) "}")
  (global $S_o_close i32 (i32.const 2216))
  (global $L_o_close i32 (i32.const 1))
  (data (i32.const 2224) "{\"valid\":true}")
  (global $S_o_use_t i32 (i32.const 2224))
  (global $L_o_use_t i32 (i32.const 14))
  (data (i32.const 2240) "{\"valid\":false}")
  (global $S_o_use_f i32 (i32.const 2240))
  (global $L_o_use_f i32 (i32.const 15))
  (data (i32.const 2256) "\"")
  (global $S_quote i32 (i32.const 2256))
  (global $L_quote i32 (i32.const 1))

  ;; ---- state ----
  (global $heap (mut i32) (i32.const 65536))
  (global $heap_retain (mut i32) (i32.const 65536))
  (global $env_ready (mut i32) (i32.const 0))
  (global $env_ok (mut i32) (i32.const 0))
  (global $sandbox (mut i32) (i32.const 0))
  (global $origin_ptr (mut i32) (i32.const 0))
  (global $origin_len (mut i32) (i32.const 0))
  (global $env_ptr (mut i32) (i32.const 0))
  (global $env_n (mut i32) (i32.const 0))
  (global $resp_len (mut i32) (i32.const 0))
  (global $post_len (mut i32) (i32.const 0))
  (global $r_status (mut i32) (i32.const 404))
  (global $r_ptr (mut i32) (i32.const 0))
  (global $r_len (mut i32) (i32.const 0))
  (global $r_json (mut i32) (i32.const 0))
  ;; Per-instance fixed window. Not a global limiter: each wasm instance has
  ;; its own counters, and a new instance starts over. See README.
  (global $win_start (mut i64) (i64.const 0))
  (global $n_checkout (mut i32) (i32.const 0))
  (global $n_license (mut i32) (i32.const 0))
  (global $q_usage (mut i32) (i32.const 0))
  (global $q_usage_ok (mut i32) (i32.const 0))
  (global $q_limit (mut i32) (i32.const 0))
  (global $q_limit_ok (mut i32) (i32.const 0))
  (global $q_unlimited (mut i32) (i32.const 0))
  (global $q_granted (mut i32) (i32.const 0))
  (global $q_valid (mut i32) (i32.const 0))

  (func (export "cm32p2_realloc")
    (param $old i32) (param $old_size i32) (param $align i32) (param $new_size i32)
    (result i32)
    (local $aligned i32) (local $sum i32)
    (if (i32.eqz (local.get $align)) (then (unreachable)))
    (local.set $sum (i32.add (global.get $heap) (i32.sub (local.get $align) (i32.const 1))))
    (if (i32.and
          (i32.lt_u (local.get $sum) (global.get $heap))
          (i32.gt_u (local.get $align) (i32.const 1)))
      (then (unreachable)))
    (local.set $aligned
      (i32.and
        (local.get $sum)
        (i32.xor (i32.sub (local.get $align) (i32.const 1)) (i32.const -1))))
    (if (i32.gt_u (local.get $aligned) (i32.const 1048576)) (then (unreachable)))
    (if (i32.gt_u (local.get $new_size) (i32.sub (i32.const 1048576) (local.get $aligned)))
      (then (unreachable)))
    (if (local.get $old)
      (then
        (memory.copy
          (local.get $aligned)
          (local.get $old)
          (select
            (local.get $old_size)
            (local.get $new_size)
            (i32.lt_u (local.get $old_size) (local.get $new_size))))))
    (global.set $heap (i32.add (local.get $aligned) (local.get $new_size)))
    (local.get $aligned))

  (func $memeq (param $a i32) (param $b i32) (param $n i32) (result i32)
    (local $i i32)
    (loop $l
      (if (i32.ge_u (local.get $i) (local.get $n)) (then (return (i32.const 1))))
      (if (i32.ne
            (i32.load8_u (i32.add (local.get $a) (local.get $i)))
            (i32.load8_u (i32.add (local.get $b) (local.get $i))))
        (then (return (i32.const 0))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l))
    (i32.const 0))

  (func $put (param $dst i32) (param $src i32) (param $n i32) (result i32)
    (memory.copy (local.get $dst) (local.get $src) (local.get $n))
    (i32.add (local.get $dst) (local.get $n)))

  ;; Copy n bytes if they fit strictly before $end. Returns the new end, or 0.
  (func $put_lim (param $dst i32) (param $src i32) (param $n i32) (param $end i32) (result i32)
    (if (i32.or (i32.eqz (local.get $dst)) (i32.lt_u (local.get $end) (local.get $dst)))
      (then (return (i32.const 0))))
    (if (i32.lt_u (i32.sub (local.get $end) (local.get $dst)) (local.get $n))
      (then (return (i32.const 0))))
    (memory.copy (local.get $dst) (local.get $src) (local.get $n))
    (i32.add (local.get $dst) (local.get $n)))

  (func $put_u32 (param $dst i32) (param $v i32) (param $end i32) (result i32)
    (local $digits i32) (local $t i32) (local $p i32)
    (local.set $digits (i32.const 1))
    (local.set $t (local.get $v))
    (block $done
      (loop $count
        (br_if $done (i32.lt_u (local.get $t) (i32.const 10)))
        (local.set $t (i32.div_u (local.get $t) (i32.const 10)))
        (local.set $digits (i32.add (local.get $digits) (i32.const 1)))
        (br $count)))
    (if (i32.or (i32.eqz (local.get $dst)) (i32.lt_u (local.get $end) (local.get $dst)))
      (then (return (i32.const 0))))
    (if (i32.lt_u (i32.sub (local.get $end) (local.get $dst)) (local.get $digits))
      (then (return (i32.const 0))))
    (local.set $p (i32.add (local.get $dst) (local.get $digits)))
    (local.set $t (local.get $v))
    (loop $w
      (local.set $p (i32.sub (local.get $p) (i32.const 1)))
      (i32.store8 (local.get $p)
        (i32.add (i32.const 48) (i32.rem_u (local.get $t) (i32.const 10))))
      (local.set $t (i32.div_u (local.get $t) (i32.const 10)))
      (br_if $w (i32.ne (local.get $p) (local.get $dst))))
    (i32.add (local.get $dst) (local.get $digits)))

  (func $find (param $h i32) (param $hn i32) (param $nd i32) (param $nn i32) (result i32)
    (local $i i32)
    (if (i32.gt_u (local.get $nn) (local.get $hn)) (then (return (i32.const 0))))
    (loop $l
      (if (i32.gt_u (local.get $i) (i32.sub (local.get $hn) (local.get $nn)))
        (then (return (i32.const 0))))
      (if (call $memeq (i32.add (local.get $h) (local.get $i)) (local.get $nd) (local.get $nn))
        (then (return (i32.add (local.get $h) (local.get $i)))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l))
    (i32.const 0))

  (func $is_route (param $p i32) (param $n i32) (param $r i32) (param $rn i32) (result i32)
    (if (i32.lt_u (local.get $n) (local.get $rn)) (then (return (i32.const 0))))
    (if (i32.eqz (call $memeq (local.get $p) (local.get $r) (local.get $rn)))
      (then (return (i32.const 0))))
    (if (i32.eq (local.get $n) (local.get $rn)) (then (return (i32.const 1))))
    (i32.eq (i32.load8_u (i32.add (local.get $p) (local.get $rn))) (i32.const 0x3f)))

  (func $skip_ws (param $p i32) (param $end i32) (result i32)
    (local $c i32)
    (loop $l
      (if (i32.ge_u (local.get $p) (local.get $end)) (then (return (local.get $p))))
      (local.set $c (i32.load8_u (local.get $p)))
      (if (i32.or
            (i32.or (i32.eq (local.get $c) (i32.const 32)) (i32.eq (local.get $c) (i32.const 9)))
            (i32.or (i32.eq (local.get $c) (i32.const 10)) (i32.eq (local.get $c) (i32.const 13))))
        (then
          (local.set $p (i32.add (local.get $p) (i32.const 1)))
          (br $l))))
    (local.get $p))

  (func $origin_allowed (result i32)
    (local $p i32) (local $n i32)
    (local.set $p (global.get $origin_ptr))
    (local.set $n (global.get $origin_len))
    (if (i32.eqz (local.get $p)) (then (return (i32.const 0))))
    (if (i32.and (i32.eq (local.get $n) (global.get $L_o_app))
                 (call $memeq (local.get $p) (global.get $S_o_app) (local.get $n)))
      (then (return (i32.const 1))))
    ;; localhost is not a credential switch. It is CORS for an explicit sandbox process.
    (if (i32.and (global.get $sandbox)
          (i32.and (i32.eq (local.get $n) (global.get $L_o_local))
                   (call $memeq (local.get $p) (global.get $S_o_local) (local.get $n))))
      (then (return (i32.const 1))))
    (i32.const 0))

  (func $read_origin (param $req i32)
    (local $fields i32) (local $list i32)
    (local.set $fields (call $req_headers (local.get $req)))
    (call $fields_get (local.get $fields) (global.get $S_origin) (global.get $L_origin) (i32.const 0x100))
    (if (i32.load (i32.const 0x104))
      (then
        (local.set $list (i32.load (i32.const 0x100)))
        (global.set $origin_ptr (i32.load (local.get $list)))
        (global.set $origin_len (i32.load offset=4 (local.get $list)))))
    (call $fields_drop (local.get $fields)))

  (func $getenv (param $base i32) (param $base_len i32) (result i32 i32)
    (local $d i32) (local $n i32) (local $i i32) (local $e i32)
    (local.set $d (call $put (i32.const 0x300) (local.get $base) (local.get $base_len)))
    (local.set $n (i32.sub (local.get $d) (i32.const 0x300)))
    (block $out
      (loop $l
        (br_if $out (i32.ge_u (local.get $i) (global.get $env_n)))
        (local.set $e (i32.add (global.get $env_ptr) (i32.mul (local.get $i) (i32.const 16))))
        (if (i32.eq (i32.load offset=4 (local.get $e)) (local.get $n))
          (then
            (if (call $memeq (i32.load (local.get $e)) (i32.const 0x300) (local.get $n))
              (then
                (return (i32.load offset=8 (local.get $e)) (i32.load offset=12 (local.get $e)))))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $l)))
    (i32.const 0) (i32.const 0))

  ;; 0 = production (also the default when POLAR_ENV is unset), 1 = sandbox, -1 = anything else.
  (func $classify_env (param $p i32) (param $n i32) (result i32)
    (if (i32.eqz (local.get $p)) (then (return (i32.const 0))))
    (if (i32.and (i32.eq (local.get $n) (global.get $L_v_production))
                 (call $memeq (local.get $p) (global.get $S_v_production) (local.get $n)))
      (then (return (i32.const 0))))
    (if (i32.and (i32.eq (local.get $n) (global.get $L_v_sandbox))
                 (call $memeq (local.get $p) (global.get $S_v_sandbox) (local.get $n)))
      (then (return (i32.const 1))))
    (i32.const -1))

  (func (export "classify_env_test") (param $p i32) (param $n i32) (result i32)
    (call $classify_env (local.get $p) (local.get $n)))

  (func $load_env
    (local $p i32) (local $n i32) (local $mode i32)
    (if (global.get $env_ready) (then (return)))
    (call $get_environment (i32.const 0x108))
    (global.set $env_ptr (i32.load (i32.const 0x108)))
    (global.set $env_n (i32.load (i32.const 0x10c)))
    (global.set $heap_retain (global.get $heap))
    (global.set $env_ready (i32.const 1))
    (call $getenv (global.get $S_e_env) (global.get $L_e_env))
    (local.set $n)
    (local.set $p)
    (local.set $mode (call $classify_env (local.get $p) (local.get $n)))
    (if (i32.lt_s (local.get $mode) (i32.const 0))
      (then (global.set $env_ok (i32.const 0)) (return)))
    (global.set $sandbox (local.get $mode))
    (global.set $env_ok (i32.const 1)))

  ;; Printable ASCII except '"' and '\'.
  (func $json_safe (param $p i32) (param $n i32) (result i32)
    (local $i i32) (local $c i32)
    (loop $l
      (if (i32.ge_u (local.get $i) (local.get $n)) (then (return (i32.const 1))))
      (local.set $c (i32.load8_u (i32.add (local.get $p) (local.get $i))))
      (if (i32.or
            (i32.or (i32.lt_u (local.get $c) (i32.const 0x20)) (i32.gt_u (local.get $c) (i32.const 0x7e)))
            (i32.or (i32.eq (local.get $c) (i32.const 0x22)) (i32.eq (local.get $c) (i32.const 0x5c))))
        (then (return (i32.const 0))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l))
    (i32.const 1))

  ;; Unsigned decimal at p. Fails closed on overflow, leading junk, or no digits.
  (func $parse_u32 (param $p i32) (param $end i32) (result i32 i32)
    (local $v i32) (local $c i32) (local $n i32) (local $d i32)
    (loop $l
      (if (i32.ge_u (local.get $p) (local.get $end)) (then (return (local.get $v) (i32.ne (local.get $n) (i32.const 0)))))
      (local.set $c (i32.load8_u (local.get $p)))
      (if (i32.or (i32.lt_u (local.get $c) (i32.const 48)) (i32.gt_u (local.get $c) (i32.const 57)))
        (then (return (local.get $v) (i32.ne (local.get $n) (i32.const 0)))))
      (local.set $d (i32.sub (local.get $c) (i32.const 48)))
      (if (i32.gt_u (local.get $v) (i32.const 429496729)) (then (return (i32.const 0) (i32.const 0))))
      (if (i32.and (i32.eq (local.get $v) (i32.const 429496729)) (i32.gt_u (local.get $d) (i32.const 5)))
        (then (return (i32.const 0) (i32.const 0))))
      (local.set $v (i32.add (i32.mul (local.get $v) (i32.const 10)) (local.get $d)))
      (local.set $n (i32.add (local.get $n) (i32.const 1)))
      (local.set $p (i32.add (local.get $p) (i32.const 1)))
      (br $l))
    (local.get $v) (i32.const 0))

  ;; Pointer just after the colon of the first `"name"` key in the Polar body.
  (func $after_key (param $nd i32) (param $nn i32) (result i32)
    (local $p i32) (local $end i32) (local $from i32)
    (local.set $end (i32.add (i32.const 0x4000) (global.get $resp_len)))
    (local.set $from (i32.const 0x4000))
    (loop $try
      (if (i32.ge_u (local.get $from) (local.get $end)) (then (return (i32.const 0))))
      (local.set $p (call $find
        (local.get $from) (i32.sub (local.get $end) (local.get $from))
        (local.get $nd) (local.get $nn)))
      (if (i32.eqz (local.get $p)) (then (return (i32.const 0))))
      (local.set $from (i32.add (local.get $p) (i32.const 1)))
      (local.set $p (call $skip_ws (i32.add (local.get $p) (local.get $nn)) (local.get $end)))
      (if (i32.and (i32.lt_u (local.get $p) (local.get $end))
                   (i32.eq (i32.load8_u (local.get $p)) (i32.const 0x3a)))
        (then (return (i32.add (local.get $p) (i32.const 1)))))
      (br $try))
    (i32.const 0))

  ;; Length of a JSON string that contains no escape and no control byte.
  ;; -1 if the closing quote is missing or the contents are not safe to copy.
  (func $quoted_len (param $p i32) (param $end i32) (result i32)
    (local $e i32) (local $c i32)
    (local.set $e (local.get $p))
    (block $x
      (loop $l
        (br_if $x (i32.ge_u (local.get $e) (local.get $end)))
        (local.set $c (i32.load8_u (local.get $e)))
        (br_if $x (i32.eq (local.get $c) (i32.const 0x22)))
        (if (i32.or
              (i32.or (i32.lt_u (local.get $c) (i32.const 0x20)) (i32.gt_u (local.get $c) (i32.const 0x7e)))
              (i32.eq (local.get $c) (i32.const 0x5c)))
          (then (return (i32.const -1))))
        (local.set $e (i32.add (local.get $e) (i32.const 1)))
        (br $l)))
    (if (i32.ge_u (local.get $e) (local.get $end)) (then (return (i32.const -1))))
    (i32.sub (local.get $e) (local.get $p)))

  (func $starts_null (param $p i32) (param $end i32) (result i32)
    (local $q i32) (local $c i32)
    (if (i32.lt_u (i32.sub (local.get $end) (local.get $p)) (i32.const 4)) (then (return (i32.const 0))))
    (if (i32.eqz (call $memeq (local.get $p) (global.get $S_null) (i32.const 4)))
      (then (return (i32.const 0))))
    (local.set $q (i32.add (local.get $p) (i32.const 4)))
    (if (i32.ge_u (local.get $q) (local.get $end)) (then (return (i32.const 1))))
    (local.set $c (i32.load8_u (local.get $q)))
    (i32.eqz
      (i32.or
        (i32.and (i32.ge_u (local.get $c) (i32.const 48)) (i32.le_u (local.get $c) (i32.const 57)))
        (i32.or
          (i32.and (i32.ge_u (local.get $c) (i32.const 65)) (i32.le_u (local.get $c) (i32.const 90)))
          (i32.or
            (i32.and (i32.ge_u (local.get $c) (i32.const 97)) (i32.le_u (local.get $c) (i32.const 122)))
            (i32.eq (local.get $c) (i32.const 95)))))))

  ;; $use = 0: /validate, which does not increment. Remaining uses means usage < limit.
  ;; $use = 1: /use, after Polar has incremented. The call that lands on the limit is valid.
  (func $read_quota (param $use i32)
    (local $p i32) (local $end i32) (local $v i32) (local $ok i32)
    (local.set $end (i32.add (i32.const 0x4000) (global.get $resp_len)))
    (global.set $q_granted (i32.const 0))
    (global.set $q_usage (i32.const 0))
    (global.set $q_usage_ok (i32.const 0))
    (global.set $q_limit (i32.const 0))
    (global.set $q_limit_ok (i32.const 0))
    (global.set $q_unlimited (i32.const 0))
    (global.set $q_valid (i32.const 0))
    (local.set $p (call $after_key (global.get $S_n_status) (global.get $L_n_status)))
    (if (local.get $p)
      (then
        (local.set $p (call $skip_ws (local.get $p) (local.get $end)))
        (if (i32.and (i32.lt_u (local.get $p) (local.get $end))
                     (i32.eq (i32.load8_u (local.get $p)) (i32.const 0x22)))
          (then
            (local.set $p (i32.add (local.get $p) (i32.const 1)))
            (if (i32.ge_u (i32.sub (local.get $end) (local.get $p)) (i32.const 8))
              (then
                (if (i32.and
                      (call $memeq (local.get $p) (global.get $S_granted) (global.get $L_granted))
                      (i32.eq
                        (i32.load8_u (i32.add (local.get $p) (global.get $L_granted)))
                        (i32.const 0x22)))
                  (then (global.set $q_granted (i32.const 1))))))))))
    (local.set $p (call $after_key (global.get $S_n_limit) (global.get $L_n_limit)))
    (if (local.get $p)
      (then
        (local.set $p (call $skip_ws (local.get $p) (local.get $end)))
        (if (call $starts_null (local.get $p) (local.get $end))
          (then
            (global.set $q_unlimited (i32.const 1))
            (global.set $q_limit_ok (i32.const 1)))
          (else
            (call $parse_u32 (local.get $p) (local.get $end))
            (local.set $ok)
            (local.set $v)
            (global.set $q_limit (local.get $v))
            (global.set $q_limit_ok (local.get $ok))))))
    (local.set $p (call $after_key (global.get $S_n_usage) (global.get $L_n_usage)))
    (if (local.get $p)
      (then
        (local.set $p (call $skip_ws (local.get $p) (local.get $end)))
        (call $parse_u32 (local.get $p) (local.get $end))
        (local.set $ok)
        (local.set $v)
        (global.set $q_usage (local.get $v))
        (global.set $q_usage_ok (local.get $ok))))
    (global.set $q_valid
      (i32.and (global.get $q_granted)
        (i32.and (global.get $q_usage_ok)
          (i32.and (global.get $q_limit_ok)
            (i32.or (global.get $q_unlimited)
              (if (result i32) (local.get $use)
                (then (i32.le_u (global.get $q_usage) (global.get $q_limit)))
                (else (i32.lt_u (global.get $q_usage) (global.get $q_limit)))))))))

  )

  (func (export "quota_valid_test") (param $len i32) (param $use i32) (result i32)
    (global.set $resp_len (local.get $len))
    (call $read_quota (local.get $use))
    (global.get $q_valid))

  ;; Extract a JSON string field. Returns its length, or -1.
  (func $json_field (param $body i32) (param $blen i32) (param $name i32) (param $nlen i32)
        (param $dst i32) (param $cap i32) (result i32)
    (local $i i32) (local $p i32) (local $end i32) (local $s i32) (local $n i32)
    (local.set $end (i32.add (local.get $body) (local.get $blen)))
    (loop $scan
      (if (i32.ge_u (local.get $i) (local.get $blen)) (then (return (i32.const -1))))
      (if (i32.eq (i32.load8_u (i32.add (local.get $body) (local.get $i))) (i32.const 0x22))
        (then
          (if (i32.ge_u (i32.sub (local.get $blen) (local.get $i)) (i32.add (local.get $nlen) (i32.const 2)))
            (then
              (if (call $memeq
                    (i32.add (local.get $body) (i32.add (local.get $i) (i32.const 1)))
                    (local.get $name) (local.get $nlen))
                (then
                  (local.set $p (i32.add
                    (i32.add (local.get $body) (i32.add (local.get $i) (i32.const 1)))
                    (local.get $nlen)))
                  (if (i32.eq (i32.load8_u (local.get $p)) (i32.const 0x22))
                    (then
                      (local.set $p (call $skip_ws (i32.add (local.get $p) (i32.const 1)) (local.get $end)))
                      (if (i32.and (i32.lt_u (local.get $p) (local.get $end))
                                   (i32.eq (i32.load8_u (local.get $p)) (i32.const 0x3a)))
                        (then
                          (local.set $p (call $skip_ws (i32.add (local.get $p) (i32.const 1)) (local.get $end)))
                          (if (i32.and (i32.lt_u (local.get $p) (local.get $end))
                                       (i32.eq (i32.load8_u (local.get $p)) (i32.const 0x22)))
                            (then
                              (local.set $s (i32.add (local.get $p) (i32.const 1)))
                              (local.set $n (call $quoted_len (local.get $s) (local.get $end)))
                              (if (i32.or (i32.lt_s (local.get $n) (i32.const 1))
                                          (i32.gt_u (local.get $n) (local.get $cap)))
                                (then (return (i32.const -1))))
                              (memory.copy (local.get $dst) (local.get $s) (local.get $n))
                              (return (local.get $n))))))))))))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $scan))
    (i32.const -1))

  (func (export "json_field_test") (param $blen i32) (result i32)
    (call $json_field (i32.const 0xC000) (local.get $blen)
      (global.get $S_k_key) (global.get $L_k_key) (i32.const 0xC200) (i32.const 128)))

  ;; kind 0 = checkout (10 / 60s), kind 1 = license routes (30 / 60s). Per instance.
  (func $rate_ok (param $kind i32) (result i32)
    (local $now i64) (local $lim i32) (local $cur i32)
    (local.set $now (call $clock_now))
    (if (i64.gt_u (i64.sub (local.get $now) (global.get $win_start)) (i64.const 60000000000))
      (then
        (global.set $win_start (local.get $now))
        (global.set $n_checkout (i32.const 0))
        (global.set $n_license (i32.const 0))))
    (if (i32.eqz (local.get $kind))
      (then
        (local.set $lim (i32.const 10))
        (local.set $cur (global.get $n_checkout)))
      (else
        (local.set $lim (i32.const 30))
        (local.set $cur (global.get $n_license))))
    (if (i32.ge_u (local.get $cur) (local.get $lim)) (then (return (i32.const 0))))
    (if (i32.eqz (local.get $kind))
      (then (global.set $n_checkout (i32.add (local.get $cur) (i32.const 1))))
      (else (global.set $n_license (i32.add (local.get $cur) (i32.const 1)))))
    (i32.const 1))

  (func (export "rate_allow_test") (param $kind i32) (param $n i32) (result i32)
    (local $i i32) (local $ok i32)
    (global.set $win_start (i64.const 0))
    (global.set $n_checkout (i32.const 0))
    (global.set $n_license (i32.const 0))
    (loop $l
      (if (i32.ge_u (local.get $i) (local.get $n)) (then (return (local.get $ok))))
      (if (call $rate_ok (local.get $kind))
        (then (local.set $ok (i32.add (local.get $ok) (i32.const 1)))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l))
    (local.get $ok))

  (func $reply (param $status i32) (param $ptr i32) (param $len i32) (param $json i32)
    (global.set $r_status (local.get $status))
    (global.set $r_ptr (local.get $ptr))
    (global.set $r_len (local.get $len))
    (global.set $r_json (local.get $json)))

  (func $https_url (param $p i32) (param $n i32) (result i32)
    (if (i32.lt_u (local.get $n) (i32.const 12)) (then (return (i32.const 0))))
    (if (i32.eqz (call $json_safe (local.get $p) (local.get $n))) (then (return (i32.const 0))))
    (i32.and
      (i32.eq (i32.load8_u (local.get $p)) (i32.const 0x68))
      (i32.and
        (i32.eq (i32.load8_u offset=1 (local.get $p)) (i32.const 0x74))
        (i32.and
          (i32.eq (i32.load8_u offset=2 (local.get $p)) (i32.const 0x74))
          (i32.and
            (i32.eq (i32.load8_u offset=3 (local.get $p)) (i32.const 0x70))
            (i32.and
              (i32.eq (i32.load8_u offset=4 (local.get $p)) (i32.const 0x73))
              (i32.and
                (i32.eq (i32.load8_u offset=5 (local.get $p)) (i32.const 0x3a))
                (i32.and
                  (i32.eq (i32.load8_u offset=6 (local.get $p)) (i32.const 0x2f))
                  (i32.eq (i32.load8_u offset=7 (local.get $p)) (i32.const 0x2f))))))))))

  ;; 5s connect, 10s to first byte, 5s between body chunks.
  ;; 5s connect, 10s to first byte, 5s between body chunks.
  (func $configure_opts (result i32)
    (local $o i32)
    (local.set $o (call $ropt_new))
    (if (i32.eqz (local.get $o)) (then (return (i32.const 0))))
    (if (call $ropt_set_connect (local.get $o) (i32.const 1) (i64.const 5000000000))
      (then (call $ropt_drop (local.get $o)) (return (i32.const 0))))
    (if (call $ropt_set_first (local.get $o) (i32.const 1) (i64.const 10000000000))
      (then (call $ropt_drop (local.get $o)) (return (i32.const 0))))
    (if (call $ropt_set_between (local.get $o) (i32.const 1) (i64.const 5000000000))
      (then (call $ropt_drop (local.get $o)) (return (i32.const 0))))
    (local.get $o))

  ;; POST JSON to Polar. $auth attaches the org token (checkout only).
  ;; Returns the HTTP status, or 0 on transport failure, timeout, or a truncated body.
  (func $polar_post (param $path i32) (param $path_len i32) (param $body i32) (param $body_len i32)
        (param $auth i32) (result i32)
    (local $tok_ptr i32) (local $tok_len i32) (local $d i32)
    (local $fields i32) (local $req i32) (local $opts i32) (local $obody i32) (local $stream i32)
    (local $fut i32) (local $pol i32) (local $resp i32) (local $status i32)
    (local $ibody i32) (local $istream i32) (local $off i32) (local $n i32)
    (global.set $resp_len (i32.const 0))
    (local.set $opts (call $configure_opts))
    (if (i32.eqz (local.get $opts)) (then (return (i32.const 0))))
    (local.set $fields (call $fields_new))
    (if (local.get $auth)
      (then
        (call $getenv (global.get $S_e_token) (global.get $L_e_token))
        (local.set $tok_len)
        (local.set $tok_ptr)
        (if (i32.or (i32.eqz (local.get $tok_ptr))
                    (i32.ge_u (local.get $tok_len) (i32.const 4080)))
          (then
            (call $fields_drop (local.get $fields))
            (call $ropt_drop (local.get $opts))
            (return (i32.const 0))))
        (local.set $d (call $put (i32.const 0x3000) (global.get $S_bearer) (global.get $L_bearer)))
        (local.set $d (call $put (local.get $d) (local.get $tok_ptr) (local.get $tok_len)))
        (call $fields_append (local.get $fields)
          (global.get $S_h_auth) (global.get $L_h_auth)
          (i32.const 0x3000) (i32.sub (local.get $d) (i32.const 0x3000)) (i32.const 0x40))))
    (call $fields_append (local.get $fields)
      (global.get $S_h_ct) (global.get $L_h_ct)
      (global.get $S_ct_json) (global.get $L_ct_json) (i32.const 0x40))
    (call $fields_append (local.get $fields)
      (global.get $S_h_ua) (global.get $L_h_ua)
      (global.get $S_v_ua) (global.get $L_v_ua) (i32.const 0x40))
    (local.set $req (call $oreq_new (local.get $fields)))
    (drop (call $oreq_set_method (local.get $req) (i32.const 2) (i32.const 0) (i32.const 0)))
    (drop (call $oreq_set_scheme (local.get $req) (i32.const 1) (i32.const 1) (i32.const 0) (i32.const 0)))
    (if (global.get $sandbox)
      (then
        (drop (call $oreq_set_authority (local.get $req) (i32.const 1)
          (global.get $S_host_sbx) (global.get $L_host_sbx))))
      (else
        (drop (call $oreq_set_authority (local.get $req) (i32.const 1)
          (global.get $S_host_prod) (global.get $L_host_prod)))))
    (drop (call $oreq_set_path (local.get $req) (i32.const 1) (local.get $path) (local.get $path_len)))
    (if (local.get $body_len)
      (then
        (call $oreq_body (local.get $req) (i32.const 0x40))
        (local.set $obody (i32.load (i32.const 0x44)))))
    ;; some(request-options)
    ;; handle takes ownership of both the request and the options.
    (call $outgoing_handle (local.get $req) (i32.const 1) (local.get $opts) (i32.const 0x40))
    (if (i32.load8_u (i32.const 0x40))
      (then (return (i32.const 0))))
    (local.set $fut (i32.load (i32.const 0x48)))
    (if (local.get $body_len)
      (then
        (call $body_write (local.get $obody) (i32.const 0x40))
        (local.set $stream (i32.load (i32.const 0x44)))
        (call $stream_write (local.get $stream) (local.get $body) (local.get $body_len) (i32.const 0x40))
        (call $stream_drop (local.get $stream))
        (call $body_finish (local.get $obody) (i32.const 0) (i32.const 0) (i32.const 0x40))))
    (local.set $pol (call $fut_subscribe (local.get $fut)))
    (call $pollable_block (local.get $pol))
    (call $pollable_drop (local.get $pol))
    (call $fut_get (local.get $fut) (i32.const 0x40))
    (if (i32.or
          (i32.eqz (i32.load8_u (i32.const 0x40)))
          (i32.or (i32.load8_u (i32.const 0x48)) (i32.load8_u (i32.const 0x50))))
      (then
        (call $fut_drop (local.get $fut))
        (return (i32.const 0))))
    (local.set $resp (i32.load (i32.const 0x58)))
    (local.set $status (call $iresp_status (local.get $resp)))
    (call $iresp_consume (local.get $resp) (i32.const 0x40))
    (local.set $ibody (i32.load (i32.const 0x44)))
    (call $ibody_stream (local.get $ibody) (i32.const 0x40))
    (local.set $istream (i32.load (i32.const 0x44)))
    (block $eof
      (loop $rd
        (call $istream_read (local.get $istream) (i64.const 4096) (i32.const 0x40))
        (br_if $eof (i32.load8_u (i32.const 0x40)))
        (local.set $n (i32.load (i32.const 0x48)))
        (br_if $eof (i32.eqz (local.get $n)))
        (if (i32.lt_u (i32.sub (i32.const 32768) (local.get $off)) (local.get $n))
          (then
            (call $istream_drop (local.get $istream))
            (call $ibody_drop (local.get $ibody))
            (call $iresp_drop (local.get $resp))
            (call $fut_drop (local.get $fut))
            (global.set $resp_len (i32.const 0))
            (return (i32.const 0))))
        (memory.copy
          (i32.add (i32.const 0x4000) (local.get $off))
          (i32.load (i32.const 0x44))
          (local.get $n))
        (local.set $off (i32.add (local.get $off) (local.get $n)))
        (br $rd)))
    (global.set $resp_len (local.get $off))
    (call $istream_drop (local.get $istream))
    (call $ibody_drop (local.get $ibody))
    (call $iresp_drop (local.get $resp))
    (call $fut_drop (local.get $fut))
    (local.get $status))

  (func $env_id (param $name i32) (param $nlen i32) (result i32 i32)
    (local $p i32) (local $n i32)
    (call $getenv (local.get $name) (local.get $nlen))
    (local.set $n)
    (local.set $p)
    (if (i32.or
          (i32.or (i32.eqz (local.get $p)) (i32.eqz (local.get $n)))
          (i32.or (i32.gt_u (local.get $n) (i32.const 80))
                  (i32.eqz (call $json_safe (local.get $p) (local.get $n)))))
      (then (return (i32.const 0) (i32.const 0))))
    (local.get $p) (local.get $n))

  (func $build_checkout (param $prod i32) (param $plen i32) (result i32)
    (local $d i32)
    (local.set $d (call $put_lim (i32.const 0x2000) (global.get $S_j_ck_pre) (global.get $L_j_ck_pre) (i32.const 0x2800)))
    (local.set $d (call $put_lim (local.get $d) (local.get $prod) (local.get $plen) (i32.const 0x2800)))
    (local.set $d (call $put_lim (local.get $d) (global.get $S_j_ck_post) (global.get $L_j_ck_post) (i32.const 0x2800)))
    (if (i32.eqz (local.get $d)) (then (return (i32.const 0))))
    (i32.sub (local.get $d) (i32.const 0x2000)))

  (func $build_validate (param $key i32) (param $klen i32) (param $org i32) (param $olen i32)
        (param $ben i32) (param $blen i32) (param $use i32) (result i32)
    (local $d i32)
    (local.set $d (call $put_lim (i32.const 0x2000) (global.get $S_j_key_pre) (global.get $L_j_key_pre) (i32.const 0x2800)))
    (local.set $d (call $put_lim (local.get $d) (local.get $key) (local.get $klen) (i32.const 0x2800)))
    (local.set $d (call $put_lim (local.get $d) (global.get $S_j_org) (global.get $L_j_org) (i32.const 0x2800)))
    (local.set $d (call $put_lim (local.get $d) (local.get $org) (local.get $olen) (i32.const 0x2800)))
    (local.set $d (call $put_lim (local.get $d) (global.get $S_j_ben) (global.get $L_j_ben) (i32.const 0x2800)))
    (local.set $d (call $put_lim (local.get $d) (local.get $ben) (local.get $blen) (i32.const 0x2800)))
    (local.set $d (call $put_lim (local.get $d) (global.get $S_quote) (global.get $L_quote) (i32.const 0x2800)))
    (if (local.get $use)
      (then (local.set $d (call $put_lim (local.get $d) (global.get $S_j_inc) (global.get $L_j_inc) (i32.const 0x2800))))
      (else (local.set $d (call $put_lim (local.get $d) (global.get $S_j_end) (global.get $L_j_end) (i32.const 0x2800)))))
    (if (i32.eqz (local.get $d)) (then (return (i32.const 0))))
    (i32.sub (local.get $d) (i32.const 0x2000)))

  (func (export "build_len_test") (param $n i32) (result i32)
    (local $i i32)
    (if (i32.gt_u (local.get $n) (i32.const 4096)) (then (return (i32.const 0))))
    (loop $l
      (if (i32.lt_u (local.get $i) (local.get $n))
        (then
          (i32.store8 (i32.add (i32.const 0xC200) (local.get $i)) (i32.const 65))
          (local.set $i (i32.add (local.get $i) (i32.const 1)))
          (br $l))))
    (i32.store8 (i32.const 0x3000) (i32.const 0xAB))
    (call $build_validate
      (i32.const 0xC200) (local.get $n)
      (global.get $S_v_production) (global.get $L_v_production)
      (global.get $S_v_production) (global.get $L_v_production)
      (i32.const 0)))

  (func $write_validate_json (result i32)
    (local $d i32)
    (if (global.get $q_valid)
      (then (local.set $d (call $put_lim (i32.const 0x2800) (global.get $S_o_valid_t) (global.get $L_o_valid_t) (i32.const 0x3000))))
      (else (local.set $d (call $put_lim (i32.const 0x2800) (global.get $S_o_valid_f) (global.get $L_o_valid_f) (i32.const 0x3000)))))
    (if (i32.and (global.get $q_limit_ok) (i32.eqz (global.get $q_unlimited)))
      (then (local.set $d (call $put_u32 (local.get $d) (global.get $q_limit) (i32.const 0x3000))))
      (else (local.set $d (call $put_lim (local.get $d) (global.get $S_null) (global.get $L_null) (i32.const 0x3000)))))
    (local.set $d (call $put_lim (local.get $d) (global.get $S_o_usage) (global.get $L_o_usage) (i32.const 0x3000)))
    (if (global.get $q_usage_ok)
      (then (local.set $d (call $put_u32 (local.get $d) (global.get $q_usage) (i32.const 0x3000))))
      (else (local.set $d (call $put_lim (local.get $d) (global.get $S_null) (global.get $L_null) (i32.const 0x3000)))))
    (local.set $d (call $put_lim (local.get $d) (global.get $S_o_close) (global.get $L_o_close) (i32.const 0x3000)))
    (local.get $d))

  (func $invalid_validate
    (local $d i32)
    (global.set $q_valid (i32.const 0))
    (global.set $q_limit_ok (i32.const 0))
    (global.set $q_usage_ok (i32.const 0))
    (global.set $q_unlimited (i32.const 0))
    (local.set $d (call $write_validate_json))
    (if (i32.eqz (local.get $d))
      (then (return (call $reply (i32.const 502) (global.get $S_err_up) (global.get $L_err_up) (i32.const 1)))))
    (call $reply (i32.const 200) (i32.const 0x2800) (i32.sub (local.get $d) (i32.const 0x2800)) (i32.const 1)))

  (func $do_checkout
    (local $prod i32) (local $plen i32) (local $tok i32) (local $tlen i32)
    (local $n i32) (local $st i32) (local $u i32) (local $end i32) (local $ulen i32) (local $d i32)
    (if (i32.eqz (call $rate_ok (i32.const 0)))
      (then (return (call $reply (i32.const 429) (global.get $S_err_rate) (global.get $L_err_rate) (i32.const 1)))))
    (if (i32.lt_s (global.get $post_len) (i32.const 0))
      (then (return (call $reply (i32.const 400) (global.get $S_badreq) (global.get $L_badreq) (i32.const 1)))))
    (if (i32.eqz (global.get $env_ok))
      (then (return (call $reply (i32.const 500) (global.get $S_err_env) (global.get $L_err_env) (i32.const 1)))))
    (call $env_id (global.get $S_e_product) (global.get $L_e_product))
    (local.set $plen)
    (local.set $prod)
    (call $env_id (global.get $S_e_token) (global.get $L_e_token))
    (local.set $tlen)
    (local.set $tok)
    (if (i32.or (i32.eqz (local.get $prod)) (i32.eqz (local.get $tok)))
      (then (return (call $reply (i32.const 500) (global.get $S_err_env) (global.get $L_err_env) (i32.const 1)))))
    (local.set $n (call $build_checkout (local.get $prod) (local.get $plen)))
    (if (i32.eqz (local.get $n))
      (then (return (call $reply (i32.const 500) (global.get $S_err_env) (global.get $L_err_env) (i32.const 1)))))
    (local.set $st (call $polar_post (global.get $S_p_checkout) (global.get $L_p_checkout)
      (i32.const 0x2000) (local.get $n) (i32.const 1)))
    (if (i32.or (i32.lt_u (local.get $st) (i32.const 200)) (i32.ge_u (local.get $st) (i32.const 300)))
      (then (return (call $reply (i32.const 502) (global.get $S_err_up) (global.get $L_err_up) (i32.const 1)))))
    (local.set $end (i32.add (i32.const 0x4000) (global.get $resp_len)))
    (local.set $u (call $after_key (global.get $S_n_url) (global.get $L_n_url)))
    (if (i32.eqz (local.get $u))
      (then (return (call $reply (i32.const 502) (global.get $S_err_up) (global.get $L_err_up) (i32.const 1)))))
    (local.set $u (call $skip_ws (local.get $u) (local.get $end)))
    (if (i32.or (i32.ge_u (local.get $u) (local.get $end))
                (i32.ne (i32.load8_u (local.get $u)) (i32.const 0x22)))
      (then (return (call $reply (i32.const 502) (global.get $S_err_up) (global.get $L_err_up) (i32.const 1)))))
    (local.set $u (i32.add (local.get $u) (i32.const 1)))
    (local.set $ulen (call $quoted_len (local.get $u) (local.get $end)))
    (if (i32.or (i32.lt_s (local.get $ulen) (i32.const 0))
                (i32.eqz (call $https_url (local.get $u) (local.get $ulen))))
      (then (return (call $reply (i32.const 502) (global.get $S_err_up) (global.get $L_err_up) (i32.const 1)))))
    (local.set $d (call $put_lim (i32.const 0x2800) (global.get $S_o_url_pre) (global.get $L_o_url_pre) (i32.const 0x3000)))
    (local.set $d (call $put_lim (local.get $d) (local.get $u) (local.get $ulen) (i32.const 0x3000)))
    (local.set $d (call $put_lim (local.get $d) (global.get $S_quote) (global.get $L_quote) (i32.const 0x3000)))
    (local.set $d (call $put_lim (local.get $d) (global.get $S_j_end) (global.get $L_j_end) (i32.const 0x3000)))
    (if (i32.eqz (local.get $d))
      (then (return (call $reply (i32.const 502) (global.get $S_err_up) (global.get $L_err_up) (i32.const 1)))))
    (call $reply (i32.const 200) (i32.const 0x2800) (i32.sub (local.get $d) (i32.const 0x2800)) (i32.const 1)))

  (func $do_license (param $use i32)
    (local $klen i32)
    (local $org i32) (local $olen i32) (local $ben i32) (local $blen i32)
    (local $n i32) (local $st i32) (local $d i32)
    (if (i32.eqz (call $rate_ok (i32.const 1)))
      (then (return (call $reply (i32.const 429) (global.get $S_err_rate) (global.get $L_err_rate) (i32.const 1)))))
    (if (i32.lt_s (global.get $post_len) (i32.const 0))
      (then (return (call $reply (i32.const 400) (global.get $S_badreq) (global.get $L_badreq) (i32.const 1)))))
    (local.set $klen (call $json_field (i32.const 0xC000) (global.get $post_len)
      (global.get $S_k_key) (global.get $L_k_key) (i32.const 0xC200) (i32.const 128)))
    (if (i32.or (i32.lt_s (local.get $klen) (i32.const 16)) (i32.gt_s (local.get $klen) (i32.const 128)))
      (then (return (call $reply (i32.const 400) (global.get $S_missingkey) (global.get $L_missingkey) (i32.const 1)))))
    (if (i32.eqz (global.get $env_ok))
      (then (return (call $reply (i32.const 500) (global.get $S_err_env) (global.get $L_err_env) (i32.const 1)))))
    (call $env_id (global.get $S_e_org) (global.get $L_e_org))
    (local.set $olen)
    (local.set $org)
    (call $env_id (global.get $S_e_benefit) (global.get $L_e_benefit))
    (local.set $blen)
    (local.set $ben)
    (if (i32.or (i32.eqz (local.get $org)) (i32.eqz (local.get $ben)))
      (then (return (call $reply (i32.const 500) (global.get $S_err_env) (global.get $L_err_env) (i32.const 1)))))
    (local.set $n (call $build_validate
      (i32.const 0xC200) (local.get $klen)
      (local.get $org) (local.get $olen)
      (local.get $ben) (local.get $blen)
      (local.get $use)))
    (if (i32.eqz (local.get $n))
      (then (return (call $reply (i32.const 500) (global.get $S_err_env) (global.get $L_err_env) (i32.const 1)))))
    (local.set $st (call $polar_post (global.get $S_p_validate) (global.get $L_p_validate)
      (i32.const 0x2000) (local.get $n) (i32.const 0)))
    ;; 400/403/404 are "this key is not usable". Other statuses (for example 422
    ;; from a bad organization id) are our request failing, not an invalid key.
    (if (i32.or (i32.eqz (local.get $st)) (i32.ge_u (local.get $st) (i32.const 500)))
      (then (return (call $reply (i32.const 502) (global.get $S_err_up) (global.get $L_err_up) (i32.const 1)))))
    (if (i32.ne (local.get $st) (i32.const 200))
      (then
        (if (i32.or
              (i32.eq (local.get $st) (i32.const 400))
              (i32.or (i32.eq (local.get $st) (i32.const 403)) (i32.eq (local.get $st) (i32.const 404))))
          (then
            (if (local.get $use)
              (then (return (call $reply (i32.const 400) (global.get $S_o_use_f) (global.get $L_o_use_f) (i32.const 1)))))
            (return (call $invalid_validate))))
        (return (call $reply (i32.const 502) (global.get $S_err_up) (global.get $L_err_up) (i32.const 1)))))
    (call $read_quota (local.get $use))
    (if (local.get $use)
      (then
        (if (global.get $q_valid)
          (then (return (call $reply (i32.const 200) (global.get $S_o_use_t) (global.get $L_o_use_t) (i32.const 1))))
          (else (return (call $reply (i32.const 400) (global.get $S_o_use_f) (global.get $L_o_use_f) (i32.const 1)))))))
    (local.set $d (call $write_validate_json))
    (if (i32.eqz (local.get $d))
      (then (return (call $reply (i32.const 502) (global.get $S_err_up) (global.get $L_err_up) (i32.const 1)))))
    (call $reply (i32.const 200) (i32.const 0x2800) (i32.sub (local.get $d) (i32.const 0x2800)) (i32.const 1)))

  (func $read_post (param $req i32) (result i32)
    (local $body i32) (local $stream i32) (local $off i32) (local $n i32)
    (call $req_consume (local.get $req) (i32.const 0x40))
    (if (i32.load8_u (i32.const 0x40)) (then (return (i32.const -1))))
    (local.set $body (i32.load (i32.const 0x44)))
    (call $ibody_stream (local.get $body) (i32.const 0x40))
    (if (i32.load8_u (i32.const 0x40))
      (then (call $ibody_drop (local.get $body)) (return (i32.const -1))))
    (local.set $stream (i32.load (i32.const 0x44)))
    (block $eof
      (loop $rd
        (call $istream_read (local.get $stream) (i64.const 1024) (i32.const 0x40))
        (br_if $eof (i32.load8_u (i32.const 0x40)))
        (local.set $n (i32.load (i32.const 0x48)))
        (br_if $eof (i32.eqz (local.get $n)))
        (if (i32.lt_u (i32.sub (i32.const 512) (local.get $off)) (local.get $n))
          (then
            (call $istream_drop (local.get $stream))
            (call $ibody_drop (local.get $body))
            (return (i32.const -1))))
        (memory.copy (i32.add (i32.const 0xC000) (local.get $off)) (i32.load (i32.const 0x44)) (local.get $n))
        (local.set $off (i32.add (local.get $off) (local.get $n)))
        (br $rd)))
    (call $istream_drop (local.get $stream))
    (call $ibody_drop (local.get $body))
    (local.get $off))

  (func $require_post (result i32)
    (if (i32.eq (i32.load8_u (i32.const 32)) (i32.const 2))
      (then (return (i32.const 1))))
    (call $reply (i32.const 405) (global.get $S_err_method) (global.get $L_err_method) (i32.const 1))
    (i32.const 0))

  (func (export "cm32p2|wasi:http/incoming-handler@0.2|handle")
    (param $req i32) (param $out i32)
    (local $path i32) (local $len i32) (local $method i32)
    (local $resp i32) (local $fields i32) (local $body i32) (local $stream i32)
    (global.set $origin_ptr (i32.const 0))
    (global.set $origin_len (i32.const 0))
    (global.set $resp_len (i32.const 0))
    (global.set $post_len (i32.const 0))
    (memory.fill (i32.const 0x0000) (i32.const 0) (i32.const 0x0400))
    (memory.fill (i32.const 0x2000) (i32.const 0) (i32.const 0xB000))
    (memory.fill
      (global.get $heap_retain)
      (i32.const 0)
      (i32.sub (i32.const 1048576) (global.get $heap_retain)))
    (global.set $heap (global.get $heap_retain))
    (call $load_env)
    (call $req_method (local.get $req) (i32.const 32))
    (local.set $method (i32.load8_u (i32.const 32)))
    (call $req_path (local.get $req) (i32.const 16))
    (if (i32.load8_u (i32.const 16))
      (then
        (local.set $path (i32.load (i32.const 20)))
        (local.set $len (i32.load (i32.const 24)))))
    (call $read_origin (local.get $req))
    (if (i32.eq (local.get $method) (i32.const 2))
      (then (global.set $post_len (call $read_post (local.get $req)))))
    (call $req_drop (local.get $req))

    (call $reply (i32.const 404) (global.get $S_notfound) (global.get $L_notfound) (i32.const 0))
    (if (i32.eq (local.get $method) (i32.const 6))
      (then (call $reply (i32.const 204) (i32.const 0) (i32.const 0) (i32.const 0)))
      (else
        (if (call $is_route (local.get $path) (local.get $len) (global.get $S_r_root) (global.get $L_r_root))
          (then
            (if (i32.eq (local.get $method) (i32.const 0))
              (then (call $reply (i32.const 200) (global.get $S_root) (global.get $L_root) (i32.const 0)))
              (else (call $reply (i32.const 405) (global.get $S_err_method) (global.get $L_err_method) (i32.const 1))))))
        (if (call $is_route (local.get $path) (local.get $len) (global.get $S_r_checkout) (global.get $L_r_checkout))
          (then (if (call $require_post) (then (call $do_checkout)))))
        (if (call $is_route (local.get $path) (local.get $len) (global.get $S_r_validate) (global.get $L_r_validate))
          (then (if (call $require_post) (then (call $do_license (i32.const 0))))))
        (if (call $is_route (local.get $path) (local.get $len) (global.get $S_r_use) (global.get $L_r_use))
          (then (if (call $require_post) (then (call $do_license (i32.const 1))))))))

    (local.set $fields (call $fields_new))
    (if (call $origin_allowed)
      (then
        (call $fields_append (local.get $fields)
          (global.get $S_h_acao) (global.get $L_h_acao)
          (global.get $origin_ptr) (global.get $origin_len) (i32.const 0x40))
        (call $fields_append (local.get $fields)
          (global.get $S_h_acam) (global.get $L_h_acam)
          (global.get $S_v_methods) (global.get $L_v_methods) (i32.const 0x40))
        (call $fields_append (local.get $fields)
          (global.get $S_h_acah) (global.get $L_h_acah)
          (global.get $S_h_ct) (global.get $L_h_ct) (i32.const 0x40))
        (call $fields_append (local.get $fields)
          (global.get $S_h_vary) (global.get $L_h_vary)
          (global.get $S_origin) (global.get $L_origin) (i32.const 0x40))))
    (if (global.get $r_json)
      (then
        (call $fields_append (local.get $fields)
          (global.get $S_h_ct) (global.get $L_h_ct)
          (global.get $S_ct_json) (global.get $L_ct_json) (i32.const 0x40)))
      (else
        (if (global.get $r_len)
          (then
            (call $fields_append (local.get $fields)
              (global.get $S_h_ct) (global.get $L_h_ct)
              (global.get $S_ct_text) (global.get $L_ct_text) (i32.const 0x40))))))
    (local.set $resp (call $resp_new (local.get $fields)))
    (drop (call $resp_set_status (local.get $resp) (global.get $r_status)))
    (call $resp_body (local.get $resp) (i32.const 0x40))
    (local.set $body (i32.load (i32.const 0x44)))
    (call $outparam_set
      (local.get $out)
      (i32.const 0)
      (local.get $resp)
      (i32.const 0) (i64.const 0)
      (i32.const 0) (i32.const 0) (i32.const 0) (i32.const 0))
    (call $body_write (local.get $body) (i32.const 0x40))
    (local.set $stream (i32.load (i32.const 0x44)))
    (call $stream_write (local.get $stream) (global.get $r_ptr) (global.get $r_len) (i32.const 0x40))
    (call $stream_drop (local.get $stream))
    (call $body_finish (local.get $body) (i32.const 0) (i32.const 0) (i32.const 0x40)))
)
