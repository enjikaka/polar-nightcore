#!/usr/bin/env python3
"""Parser, quota, body-bound, and rate-limit checks against the core module."""
import sys

from wasmtime import Engine, Func, Linker, Module, Store, Trap

BODY = 0x4000
POST = 0xC000
KEY = 0xC200
BEARER = 0x3000


def link(path):
    engine = Engine()
    store = Store(engine)
    module = Module.from_file(engine, path)
    linker = Linker(engine)

    def stub(ft):
        n = len(list(ft.results))

        def f(*_args):
            if n == 0:
                return None
            if n == 1:
                return 0
            return tuple(0 for _ in range(n))

        return Func(store, ft, f)

    for imp in module.imports:
        linker.define(store, imp.module, imp.name, stub(imp.type))
    inst = linker.instantiate(store, module)
    return store, inst


def write(mem, store, addr, data):
    mem.write(store, data, addr)


def quota(path, body):
    store, inst = link(path)
    ex = inst.exports(store)
    mem = ex["cm32p2_memory"]
    raw = body.encode()
    write(mem, store, BODY, raw)
    return ex["quota_valid_test"](store, len(raw))


def field(path, body):
    store, inst = link(path)
    ex = inst.exports(store)
    mem = ex["cm32p2_memory"]
    raw = body.encode()
    write(mem, store, POST, raw)
    n = ex["json_field_test"](store, len(raw))
    if n < 0:
        return None
    return bytes(mem.read(store, KEY, KEY + n)).decode()


def build(path, n):
    store, inst = link(path)
    ex = inst.exports(store)
    mem = ex["cm32p2_memory"]
    length = ex["build_len_test"](store, n)
    marker = mem.read(store, BEARER, BEARER + 1)[0]
    head = bytes(mem.read(store, 0x2000, 0x2000 + max(length, 0)))
    return length, marker, head


def main():
    path = sys.argv[1]
    failed = 0

    def check(name, got, want):
        nonlocal failed
        if got != want:
            print(f"FAIL {name}: {got!r} want {want!r}")
            failed += 1
        else:
            print(f"ok   {name}")

    check(
        "usage below limit",
        quota(path, '{"status":"granted","usage":4,"limit_usage":5}'),
        1,
    )
    check(
        "last permitted use",
        quota(path, '{"status":"granted","usage":5,"limit_usage":5}'),
        1,
    )
    check(
        "over limit",
        quota(path, '{"status":"granted","usage":6,"limit_usage":5}'),
        0,
    )
    check(
        "null limit is unlimited",
        quota(path, '{"status":"granted","usage":99,"limit_usage":null}'),
        1,
    )
    check(
        "whitespace around values",
        quota(path, '{ "status" : "granted" , "usage" : 1 , "limit_usage" : 1 }'),
        1,
    )
    check(
        "revoked status",
        quota(path, '{"status":"revoked","usage":0,"limit_usage":5}'),
        0,
    )
    check(
        "status word inside a string does not grant",
        quota(
            path,
            '{"note":"status granted","status":"revoked","usage":0,"limit_usage":5}',
        ),
        0,
    )
    check(
        "overflowing usage",
        quota(path, '{"status":"granted","usage":4294967296,"limit_usage":5}'),
        0,
    )
    check(
        "missing status",
        quota(path, '{"usage":0,"limit_usage":5}'),
        0,
    )
    check("key field", field(path, '{"key":"ABCDEFGHIJKLMNOP"}'), "ABCDEFGHIJKLMNOP")
    check("quoted key is not extracted", field(path, r'{"key":"AB\"CD"}'), None)
    check("key longer than 128", field(path, '{"key":"' + ("A" * 129) + '"}'), None)

    length, marker, head = build(path, 128)
    check("128-byte key fits", length > 0 and marker == 0xAB and b"Bearer" not in head, True)
    length, marker, head = build(path, 4000)
    check("4000-byte key rejected", length == 0 and marker == 0xAB, True)

    store, inst = link(path)
    ex = inst.exports(store)
    check("checkout budget", ex["rate_allow_test"](store, 0, 15), 10)
    check("license budget", ex["rate_allow_test"](store, 1, 40), 30)

    mem = ex["cm32p2_memory"]
    write(mem, store, 0xD000, b"sandbox")
    check("sandbox env", ex["classify_env_test"](store, 0xD000, 7), 1)
    write(mem, store, 0xD000, b"production")
    check("production env", ex["classify_env_test"](store, 0xD000, 10), 0)
    write(mem, store, 0xD000, b"localhost:1337")
    check("origin is not an env", ex["classify_env_test"](store, 0xD000, 14), -1)
    check("unset env is production", ex["classify_env_test"](store, 0, 0), 0)

    try:
        ex["cm32p2_realloc"](store, 0, 0, 1, 0xFFFFFFFF)
        print("FAIL realloc wrap: no trap")
        failed += 1
    except Trap:
        print("ok   realloc wrap trapped")

    if failed:
        sys.exit(1)


if __name__ == "__main__":
    main()
