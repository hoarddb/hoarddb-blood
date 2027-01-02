# hoarddb-blood

![status](https://img.shields.io/badge/status-prototype-orange)
![blood](https://img.shields.io/badge/blood-0.0.25-blue)
![license](https://img.shields.io/badge/license-Apache--2.0-green)

A hoardDB driver in Blood: dial -> login -> create -> insert -> read.

> **Warning:** Blood's cryptography and TLS are early pre-alpha and unaudited
> upstream (`std.crypto`, `pkg/tls`). Upstream says: do not use them in
> production. This driver inherits that. APIs will change.

- Status: early beta prototype, `-CURRENT` line. No compatibility promises.
- Licence: Apache-2.0 (see `LICENSE`). Driver only; no hoardDB server code is
  imported or depended on (`package.lock` lists only Blood's `tls` and
  `tls.io`).
- Wire: TCP + TLS 1.3, ALPN `hoarddb/1`, 22-byte frame header, BSON payloads,
  `scram-argon2id` login. Frame/opcode layout follows the shared driver
  vectors (`clients/testdata/driver-vectors/v1.json` in the hoardDB clients
  tree) and wire handbook sections 1, 2, 4, 10.2–10.4 in that tree.

## Works / doesn't work / limits

Works:

- TLS 1.3 dial (`pkg/tls` + `pkg/tls.io`), ALPN `hoarddb/1`, CA pinning from a
  PEM file, SNI/server-name match.
- `scram-argon2id` login: Argon2id from `std.crypto`, HMAC-SHA256/SHA-256,
  client proof, `server_final` verification before the session is used.
- `PING`/`PONG`.
- `RING_ADMIN`: `create_database`, `create_bucket`, `describe_bucket`.
- `RING_KEYED`: `insert` (0x01), `upsert` (0x03), `get` (0x81) on scalar
  fields; string document ids.
- BSON via the published [`blood-bson`](https://github.com/hoarddb/blood-bson)
  package (`github:hoarddb/blood-bson@v0.1.0`): all scalar types plus
  ObjectId, datetime, timestamp and Decimal128 (raw); decode-by-name with
  unknown fields skipped.

Doesn't work / limits:

- No skip-verify mode exists in Blood `pkg/tls`, and its verifier requires a
  subjectAltName match. A stock hoardDB server certificate (CN only, no SAN)
  therefore cannot be verified by this driver. The smoke script works around
  this by serving a generated localhost-SAN certificate pinned to a generated
  CA (see Troubleshooting).
- Host must be an IP literal (or `localhost`); no DNS resolution in this
  prototype. TLS server name is a separate argument.
- One request in flight per connection; no pool, no pipelining, no routing to
  a slot owner (prologue epoch/state_seq 0 = "route it for me" on a single
  node), no retry/resend logic.
- IO waits by polling with 1 ms sleeps (`IO_ROUNDS` cap), not `std.sys.Poll`.
- Request ids are a per-connection counter from a random 64-bit start, not
  random UUIDs. Ids from two connections are very unlikely to overlap, but
  nothing guarantees it.
- Keyed forms beyond insert/upsert/get (update, delete, store verbs, reads
  with options, batch, list/count at the keyed level) are not implemented.
- BSON: no datetime, ObjectId, decimal, or regexp; array-of-document decode
  only where the driver needs it (`fields`, `elements`).

## Prerequisites

- Blood 0.0.25 (pinned by `package.lock` to `refs/tags/v0.0.25`):

  ```sh
  curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
  sh install.sh
  export PATH="$HOME/.blood/bin:$PATH"
  blood --version   # -> blood 0.0.25 (...)
  ```

- Clang 16+ and `lld` for native builds (Linux: `sudo apt install clang lld`).
  `blood test --engine vm` runs the unit tests without Clang.
- A hoardDB server binary (ring mode) for the smoke test; its path goes in
  `HOARDDB_SERVER_BIN`. Nothing is downloaded by the smoke script.
- `openssl` (smoke script only, for the generated CA and certificate).

## Build and test

```sh
blood check
blood test
blood build -o hoardblood .
```

`blood test` runs 6 tests: BSON round-trip, string-id encoding, 2 request-id
tests (no restart on reconnect, id layout), and 2 frame vectors byte-for-byte
from `v1.json` group `frame` ("an empty payload", "a BSON payload"). The full vector suite is not run by this repo; the live
login exchange is exercised by the smoke test (auth vectors vary per run by
design: server nonce, salt, work factors).

Hello-world proving the toolchain (from `blood new hello`):

```blood
namespace hello

pub fn greet() -> str {
    "hello from hello\n"
}

pub fn main() needs { std.sys.Stdio } fails { std.sys.IoError } {
    std.sys.Stdio.write_out(greet())?
}
```

```sh
blood new hello && cd hello && blood run
# -> hello from hello
```

## Smoke test

```sh
HOARDDB_SERVER_BIN=/path/to/hoarddb-server bash scripts/smoke.sh
```

`scripts/smoke.sh` creates a fresh server data directory in a temp folder,
generates a CA and a `localhost` SAN certificate and installs them as the
server's TLS certificate/key (`keys/server.crt`, `keys/server.key` in the
data directory) before first start, starts the server on `<host>:7433`
(loopback by default), builds this driver, and runs it. It kills the server
and removes the temp folder on exit. Set `SMOKE_DB=<name>` to choose the
database name; reusing a name on a live server fails at `create_database`.

Expected output (ids, position and seq vary per run):

```text
logged in as admin (server version devel)
pong
create_database: {cmd: "create_database", database_id: 1, rf: 1, storage: "disk"}
create_bucket: {cmd: "create_bucket", bucket_id: "0123456789abcdef", state: "active", decl_version: 1, schema_version_seen: 1, fields: <binary or nested>}
describe_bucket: {cmd: "describe_bucket", bucket_id: "0123456789abcdef", state: "active", decl_version: 1, schema_version_seen: 1, fields: <binary or nested>}
insert: {write_outcome: "applied", copies_confirmed: 1, served_by: "<node>", position: "1:1", id: "ada", epoch: 1, state_seq: 3}
found: true
document: {_id_: "ada", Name: "Ada", Age: 36}
SMOKE OK
```

Exit status 0 and a final `SMOKE OK` line mean the whole path worked.

Running the smoke binary by hand (arguments: host, port, user, TLS server
name, CA PEM path, database, bucket; password via environment):

```sh
HOARDBLOOD_PASSWORD=<password> ./hoardblood 127.0.0.1 7433 admin localhost ca.pem bloodsmoke User
```

## API

Namespace `hoardblood`. All functions fail with `hoardblood.Error`
(`IoError(str)` / `TlsError(str)` / `AuthError(str)` / `ProtocolError(str)` /
`ServerError(str)`) unless noted.

| Function | Signature | Notes |
|---|---|---|
| `Client.connect` | `(host: str, port: u16, server_name: str, ca_pem: Vec<u8>) -> Client` needs `{ Net, Clock, Random }` | IP-literal host (`localhost` ok); TLS 1.3 dial, ALPN `hoarddb/1`; SAN must match `server_name` |
| `Client.login` | `(mut c, user: str, password: str) -> str` (server version) | `scram-argon2id`; verifies `server_final`; same request id for both frames |
| `Client.ping` | `(mut c) -> ()` | post-login only |
| `Client.create_database` | `(mut c, name: str, rf: i32) -> Vec<u8>` (reply doc) | `RING_ADMIN create_database` |
| `Client.create_bucket` | `(mut c, database: str, name: str, fields: Vec<FieldSpec>) -> Vec<u8>` | `FieldSpec { name, typ }`; typ e.g. `string`, `int`, `hashStore` |
| `Client.describe_bucket` | `(mut c, database: str, name: str) -> Vec<u8>` | reply parsed by the two helpers below |
| `bucket_head` | `(describe_reply: [u8]) -> BucketHead` | `{ bucket_id: u64, decl_version: i64, schema_version_seen: i64 }` |
| `bucket_field_id` | `(describe_reply: [u8], field_name: str) -> Option<i64>` | by declared field name |
| `Client.insert` | `(mut c, head: BucketHead, id: str, fields: Vec<ScalarField>) -> Vec<u8>` | class 0x01; refuses an existing id |
| `Client.upsert` | `(mut c, head: BucketHead, id: str, fields: Vec<ScalarField>) -> Vec<u8>` | class 0x03 |
| `Client.get` | `(mut c, head: BucketHead, id: str) -> Vec<u8>` | class 0x81; reply `found` bool + `elements[0]` binary doc |
| `Client.close` | `(move c) -> ()` | abortive TLS close |
| `ScalarField` | `{ field_id: u16, value: Vec<u8> }` | value from `bson_value_string` / `bson_value_i64` / `bson_value_i32` / `bson_value_f64` / `bson_value_bool` |
| `bson_get_*` | `(bytes: [u8], name: str) -> Option<...>` | `get_string`, `get_i64` (any int width), `get_bool`, `get_f64`, `get_binary`, `get_doc`, `get_binary_array`; `bson_array_docs`, `bson_doc_text` |

## Troubleshooting

Exact strings to search for:

| Output contains | Cause | Fix |
|---|---|---|
| `HOARDBLOOD_PASSWORD is not set` | password env var missing | `export HOARDBLOOD_PASSWORD=<password>` |
| `cannot read CA PEM at <path>` | CA file missing/unreadable | pass a readable CA PEM as argument 4 (smoke script generates one) |
| `host must be an IP literal or "localhost"` | DNS names are not resolved in this prototype | use an IP literal for argument 0 |
| `NameMismatch` inside a `TlsError(...)` | server certificate has no SAN matching the TLS server name, or the pinned CA did not sign it | pin the CA that signed a SAN-bearing server cert; for a local smoke server use `scripts/smoke.sh`, which installs a generated `localhost` SAN cert before first start |
| `challenge nonce does not extend the client nonce` | server-first message malformed or not for this login | treat as a protocol failure; do not retry the login in a loop |
| `login refused (reason 1)` | wrong user/password (`AUTH_FAIL` CREDENTIALS) | check both; failures count toward the server's login rate limit |
| `database "<name>" already exists` | `create_database` on a reused name | use a fresh data directory or a new `SMOKE_DB` name |
| `could not start clang` / `clang was not found` | native link needs Clang 16+ | `sudo apt install clang lld` (Linux), or `blood test --engine vm` for tests only |
| `timed out reading a frame` / `timed out writing a frame` | server did not answer within the poll budget | check the server is listening on `<host>:7433` with TLS ALPN `hoarddb/1` |

## Blood stdlib gaps hit

- TLS (`pkg/tls`, `pkg/tls.io`): present and usable for a pinned-CA dial, but
  no skip-verify/insecure mode and SAN match is mandatory, so a stock
  hoardDB server certificate (no SAN) cannot be connected to. Workaround in
  the smoke script: generated CA + SAN leaf, pinned CA. A driver-side fix
  would be a TLS option in Blood's `ClientConfig` to trust a pinned leaf by
  fingerprint without a SAN check; absent that, the server would need to
  serve a SAN certificate. Rough size: one config flag + verifier branch
  upstream, or a server-side cert change; days, not hours, either way once
  the upstream API exists.
- TLS transport is non-blocking (`tls.io.Stream`): there is no blocking
  socket wrapper, so this prototype polls with sleeps. Wiring `std.sys.Poll`
  (as `pkg/redis` does) is mechanical: roughly a day.
- Argon2id, SHA-256, HMAC-SHA256, base64 decode: present in `std.crypto` /
  `std.enc`. No gap. (One friction: `base64_encode_into` writes into a
  `slice_mut` view; `client.blood` carries a small own encoder instead.)
- BSON: nothing in `std` or `pkg` (CBOR and MessagePack exist), so this
  driver depends on [`blood-bson`](https://github.com/hoarddb/blood-bson)
  v0.1.0 instead of carrying its own copy. Left there: building regex,
  JavaScript and code-with-scope values, and Decimal128 as a decimal number
  (it is raw 16 bytes here).
- DNS: `std.sys.Dns` exists; this prototype does not use it. Wiring hostname
  resolution + the TLS name from the same host string: hours.

Toolchain notes from building this prototype: Blood 0.0.25 installs via the
upstream script and `blood pkg add tls` / `tls.io` resolved from the release
tag. Native builds need Clang 16+ (the VM engine runs tests without it).
