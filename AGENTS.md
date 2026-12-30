# AGENTS.md — hoarddb-blood

A minimal hoardDB driver in Blood. Early beta prototype, `-CURRENT` line:
change or remove directly, no compatibility promises, no tags or releases.

## What this is

- `client.blood` — TLS 1.3 dial (Blood `pkg/tls` + `pkg/tls.io`), frame
  codec, `scram-argon2id` login, `RING_ADMIN`
  (create_database/create_bucket/describe_bucket), `RING_KEYED`
  insert/upsert/get.
- BSON — from the published `hoarddb/blood-bson` package (dep in
  `package.blood`: `bson.Doc`, `bson.get_string`, `bson.value_string`, …).
  Blood ships CBOR/MessagePack, not BSON. Do not vendor a copy back in.
- `main.blood` — smoke program: dial -> login -> ping -> create -> insert ->
  get. Arguments: host, port, user, TLS server name, CA PEM path, database,
  bucket. Password only from `HOARDBLOOD_PASSWORD`.
- `scripts/smoke.sh` — fresh server data dir + generated CA/localhost-SAN
  cert + server start + build + run. Needs `HOARDDB_SERVER_BIN`.

## Commands

```sh
blood check
blood test
blood build -o hoardblood .
HOARDDB_SERVER_BIN=/path/to/hoarddb-server bash scripts/smoke.sh
```

Blood 0.0.25, pinned in `package.lock` (`refs/tags/v0.0.25`). Deps fetched by
`blood pkg add tls` / `tls.io` land in the Blood package cache, not this repo.

## Hard rules

- **Apache-2.0 only.** Never add a BSL header or import a hoardDB server
  package. Dependencies are Blood's `tls`/`tls.io` plus `std` — check
  `package.lock` before adding any.
- **TLS warning stays:** Blood's TLS/crypto are early pre-alpha and unaudited
  upstream; do not present this driver as production-ready.
- **Wire contract (shared, not copied):** `clients/handbook/wire.md` sections
  1, 2, 4, 10.2–10.4 and `clients/testdata/driver-vectors/` in the hoardDB
  clients tree. Two frame vectors are pinned byte-exact in `client.blood`
  tests; extend that pin before changing frame/BSON encoding.
- **No secrets in the repo:** passwords via env, generated smoke credentials
  only inside `scripts/smoke.sh` temp dirs. No IPs/hostnames beyond the
  documented `<host>:7433` / `localhost` examples, no local paths.
- Keep the prototype small: happy path (dial -> auth -> create -> insert ->
  read) first; record gaps in `README.md` and `llms.txt` when you add or
  remove a capability.

Details for agents: see `llms.txt` (dense index) and `README.md`
(works/doesn't-work, API table, troubleshooting by exact error string).
