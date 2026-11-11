# szal — Parity Notes (accepted Rust → Cyrius divergences)

> The port's correctness bar is "matches what Rust did" (`rust-old/` is the frozen oracle).
> This file is the canonical home for the **deliberate, accepted divergences** — the cases where
> the Cyrius port intentionally behaves differently from Rust for a documented reason. Inline
> `# … see parity-notes.md` comments across `src/*.cyr` point here. Anything NOT listed here is a
> bug if it diverges. Diverging further requires either an entry here or an ADR.
>
> Most entries are **non-observable in practice** — they only manifest at physically unreachable
> magnitudes or for hand-crafted/partial JSON that neither side's serializer ever emits. They are
> recorded so parity audits can distinguish "known + accepted" from "new regression".

## 1. Integer width: Rust `u64`/`u32` → Cyrius `i64`

**What:** Cyrius's native integer is a 64-bit **signed** `i64`; there is no `u64`. Every Rust
`u64`/`u32` field is carried as `i64` throughout the port: `StepDef.timeout_ms / max_retries /
retry_delay_ms`, `StepResult.duration_ms / attempts`, `WorkflowEvent.duration_ms / attempt`,
`FlowDef.timeout_ms / version`, `FlowResult.total_duration_ms`, backoff math, etc.

**Divergence:** Values in `(i64::MAX, u64::MAX]` (i.e. ≥ 2^63) wrap to negative in Cyrius and do
not round-trip through JSON. Rust's serde handles the full unsigned range.

**Why accepted:** These fields are durations-in-ms, retry counts, attempt counts, and versions. A
duration > `i64::MAX` ms is ~292 million years; a retry/attempt count near 2^63 is impossible. No
realistic workflow reaches these magnitudes, so the divergence is unobservable. Introducing a fake
`u64` only for these fields would be inconsistent with the whole codebase and the stdlib JSON
parser (`lib/bayan.cyr`, which is vendored and must not be modified).

**Where:** all numeric struct fields; backoff saturation is the sharpest case — see §2.

## 2. Backoff saturation: `i64::MAX` vs `u64::MAX`

**What:** `step_backoff_delay_ms` (Linear `base*attempt`, Exponential `base*2^(attempt-1)`) uses
saturating math. On overflow Cyrius clamps to `i64::MAX` (`0x7FFFFFFFFFFFFFFF`, `STEP_I64_MAX`);
Rust's `checked_shl(...).unwrap_or(u64::MAX)` / saturating mul clamps to `u64::MAX`.

**Divergence:** the saturation ceiling differs by the sign bit (`i64::MAX` ≈ half `u64::MAX`).

**Why accepted:** a backoff delay anywhere near `i64::MAX` ms is unreachable in practice; the
clamp only fires on pathological `base`/`attempt`. Consequence of §1. See `src/step.cyr:50-51,
123-156`.

## 3. Lenient serde-default deserializers (`_*_from_v` helpers)

**What:** the JSON deserializers — `_step_from_v` / `step_from_json`, `_flow_from_v` /
`flow_from_json`, `_step_result_from_v` / `step_result_from_json`, `_flow_result_from_v` /
`flow_result_from_json` — apply **serde-default semantics to every field**: a missing or
type-mismatched field falls back to its zero/default value (`""`, empty vec, `0`, `false`,
`Null`, `None`) rather than aborting. A missing/malformed UUID id yields a freshly generated id
(the port always carries a valid `StepId`/`FlowId`).

**Divergence:** Rust serde marks non-`Option`, non-`#[serde(default)]` fields as **required** and
**errors** on missing/unknown input (e.g. `StepResult.{step_id, status, output, duration_ms,
attempts}` and all `FlowResult` fields have no `#[serde(default)]`). The Cyrius port instead
succeeds with defaults. So partial/hand-crafted JSON that Rust rejects round-trips in Cyrius.

**Why accepted:** this is a deliberate, **port-wide** convention (not a per-field decision) — the
deserializers are uniformly lenient so the engine never aborts on a slightly-stale persisted
record. It is **unobservable for real round-trips**: every serializer (`*_to_json`) emits all
fields unconditionally (the structs derive `Serialize` with no skip attrs except documented
`Option`/`Vec::is_empty` cases), so the leniency only changes behavior for inputs neither side
produces. Confirmed intentional in `docs/development/port-plan.md` §4 (step "serde-default
semantics: missing backoff/trigger_mode/sub_steps must default, not fail").

**Where:** `src/step.cyr` (`_step_from_v`, `_step_result_from_v`), `src/flow.cyr`
(`_flow_from_v`), `src/engine_result.cyr` (`_flow_result_from_v`).

## 4. Timestamp precision: epoch-ns `i64` internal, second-precision ISO-8601 at boundaries

**What:** `WorkflowEvent.timestamp` is epoch-nanoseconds `i64` internally; `event_to_json` emits
ISO-8601 at **second** precision (the epoch-ns is truncated to seconds via `iso8601`).

**Divergence:** Rust's `chrono::DateTime<Utc>` serializes at sub-second (RFC-3339) precision; the
Cyrius boundary form drops sub-second digits, so a serialized timestamp does not byte-match Rust's.

**Why accepted:** pre-port decision (roadmap "Timestamps"): `iso8601()` second precision cannot
round-trip sub-second, and second precision is sufficient for event ordering. See
`src/bus.cyr:280-289`.

## 5. Condition numeric comparison as `f64`; cross-type compares are false

**What:** the condition DSL evaluator compares numbers as `f64` and returns `0` (false) for any
cross-type comparison. Equality is same-type-only.

**Why accepted:** mirrors the Rust evaluator's truthiness/comparison rules exactly (this is parity,
documented here because `src/condition.cyr:498` points at parity-notes). See `src/condition.cyr`.

## 6. Storage: returns the stored pointer, not a deep clone

**What:** `WorkflowStorage::get_by_name`/`get_by_id` and `ExecutionStore::get`/`remove` in Rust
return `.cloned()` values (independent deep copies). The Cyrius `in_memory_storage_*` /
`in_memory_execution_store_*` impls return the **stored heap pointer** directly.

**Divergence:** a caller that mutates a returned `FlowDef`/`ExecutionRecord` would also mutate the
stored copy (aliasing), whereas Rust hands back an independent clone.

**Why accepted:** the storage read path exists to resolve a sub-flow definition for execution,
which is read-only; there is no `flow_clone`/`record_clone` in the port and adding deep-copy
machinery for an unused mutation path is unwarranted. Observable results of get/list/remove match
Rust exactly. See `src/storage.cyr`.

## 7. Storage: `RwLock` deferred (single-threaded until concurrency sign-off)

**What:** Rust wraps the storage/execution-store maps in `std::sync::RwLock`. The port uses a plain
map with no lock.

**Why accepted:** the whole engine is single-threaded until the concurrency model is signed off
(roadmap M2, Q10/Q11). The data-structure behavior the tests assert is lock-independent; the lock
lands together with the parallel engine rows (`engine_parallel`/`engine_distributed`), not before.
See `src/storage.cyr`.

## 8. Step timeout: cooperative cancel (orphaned worker), not async abort

**What:** Rust wraps each step attempt in `tokio::time::timeout(...)` (async; drops the future on
the deadline). Cyrius runs the handler on a **worker thread** and polls its result channel against a
`clock_now_ms()` deadline (`engine_step_exec.cyr`). On timeout, szal returns `StepTimeout` on time,
but the orphaned worker thread runs to completion.

**Divergence:** a handler that exceeds its deadline keeps executing in the background instead of
being cancelled. Observable only if the handler has side effects after the deadline.

**Why accepted (and why it's the *only* faithful option):** OS threads cannot be force-aborted —
this is true of Rust's own `std::thread` (no `.abort()`); only async tasks are cancellable, and even
`tokio::timeout` only cancels at `await` points (it cannot interrupt blocking work either). Cyrius
has a cooperative async runtime (`lib/async.cyr`) but **`async_timeout` forks a child process**, so a
step's shared-state mutations would be lost — wrong for steps. The port-plan §1.7 therefore
prescribes exactly the worker-thread + deadline-poll approach used here. Token-based cancellation
(`run_with_cancellation`) has **exact** parity: Rust's `tokio_util::CancellationToken` is itself
cooperative/poll-based and maps 1:1 to `cancel_token_new/signal/check`. Only the *timeout abort*
differs, and only for misbehaving handlers. See `src/engine_step_exec.cyr`.

> **Not a divergence, but it lives with §8's machinery — the `thread_join` lost wakeup.** Until
> cyrius 6.5.8, `lib/thread.cyr`'s `thread_join` loaded the tid word twice (loop condition +
> `FUTEX_WAIT` expected-value); a worker exiting between the two loads made the joiner park on a
> wake that had already fired, deadlocking it permanently. A **toolchain bug, not a Rust↔Cyrius
> difference** — Rust's `handle.await` has no such hazard, so a hang here is always a defect, never
> accepted parity. It surfaced as an intermittent `run_parallel` hang (~1 per 2,000 parallel
> `engine_run` calls). szal 2.1.0–2.1.2 routed all four joins through its own `szal_thread_join`;
> cyrius 6.5.8 fixed the stdlib the same way, and szal 2.2.0 retired the shim — every join site calls
> `thread_join` again. Full analysis:
> [`issues/archive/2026-07-29-thread-join-lost-wakeup-deadlock.md`](issues/archive/2026-07-29-thread-join-lost-wakeup-deadlock.md);
> regression guard (mutation-checked against the old double load at 2.2.0):
> `tests/szal_engine_parallel_stress.tcyr`.

> Concurrency scope: in sequential execution the main thread only polls while a worker runs.
> **For parallel execution (rows 14/15) both prerequisites are already satisfied:** (a) `alloc()`
> is thread-safe — `lib/alloc.cyr` has a global allocation lock (v6.0.64) precisely because real
> Cyrius threads share one process heap; (b) handler errors are per-worker isolated by design — the
> handler ABI returns `Err(message_Str)` (no shared global error buffer). So `engine_parallel`/
> `engine_dag` need only a permit-semaphore (build from a bounded `chan` or mutex+counter) +
> `cancel_token_*` — no new allocator work. The model template is ai-hwaccel's `async_detect`
> (`thread_create` + per-resource `mutex`).

## 9. ProgressHub: per-subscriber channels back-pressure, not drop-oldest (`stream.cyr`)

**What:** Rust's `ProgressHub` is a `tokio::sync::broadcast` channel — lossy under back-pressure: a
slow subscriber observes `RecvError::Lagged` and the producer never stalls (the oldest buffered
events are dropped for that subscriber). The Cyrius port (`stream.cyr`) fans each event out to a
per-subscriber bounded `chan_new(capacity)` (port-plan §4 row 22's documented alternative).

**Divergence:** `_hub_publish` sends with the **blocking `chan_send`**, so when a subscriber's
channel is full the producer BLOCKS until that subscriber drains, rather than dropping the oldest
event and continuing. A wedged slow subscriber back-pressures the engine's progress emission instead
of losing events. Through cyrius 6.6.15 that held on Linux only — arm64 macOS and Windows channels
returned -1 and dropped the event when full; from 6.6.16 (szal pins 6.6.20 since 2.2.1) they block
as well.

> **Corrected 2.2.1:** this note used to say the stdlib has no `chan_try_send`. It has had one since
> cyrius 6.4.84 (`0` sent, `-1` closed, `-2` full), so a drop-instead-of-block hub is now a small
> change — but a behavioural one, for its own release alongside majra's `PUBSUB_LAG_*`
> (state.md "Next"). The reasoning below is the original 2.0.0 rationale.

**Why accepted:** the stdlib offered no non-blocking bounded send, and the alternatives (a background
drain thread per subscriber, or a custom ring buffer) add real machinery for a fan-out whose only
caller is fire-and-forget progress telemetry. Per-subscriber channels give exact `subscriber_count`,
a configurable per-subscriber backlog (`capacity`, clamped ≥1 like Rust), and the no-subscribers-is-
a-no-op behavior — all of which the Rust tests assert. Only the *lag policy* differs (block vs
drop-oldest), and only for a subscriber that has stopped reading. Bound `capacity` for the expected
backlog. This is the M3 "pub/sub lag semantics" open question from roadmap.md, resolved for the
progress path. (The same block-vs-drop delta applies to any future majra-pubsub-backed `EventBus`.)
See `src/stream.cyr`.

## 10. SQL store: patra column model + DELETE-then-INSERT upsert + synchronous writes (`sql_store.cyr`)

**What:** Rust's `sql_store.rs` is sqlx-backed (SQLite + a feature-gated Postgres twin) with a
`TEXT TEXT TEXT` schema, `INSERT ... ON CONFLICT DO UPDATE` upsert, and an async fire-and-forget
`engine_sink` (ordered background writer + in-memory mirror to preserve submission order). The port
(`sql_store.cyr`) targets the stdlib **patra** engine.

**Divergences (all behavior-preserving):**
1. **Schema `execution_id STR, flow_name STR, data TEXT`** (not `TEXT TEXT TEXT`). patra's
   variable-length `TEXT` column is chain-page-backed and **not WHERE-matchable**, and patra has no
   `PRIMARY KEY`. The two filtered columns must be the fixed 256-byte `STR` type; only the large
   serialized record uses `TEXT`. A UUID id (36 chars) + a flow name both fit in 256 bytes.
2. **Upsert = DELETE-then-INSERT.** patra has no `ON CONFLICT`, and only `INSERT` writes a `TEXT`
   column. `save` deletes any existing row for the id then inserts. One-row-per-id preserved.
3. **Postgres dropped** for 2.0.0 (roadmap Q6); the Rust `macro_rules!` twin collapses to one store.
4. **Synchronous writes — no SpawnSink.** patra writes synchronously (port-plan §3.4 recommends
   exactly this), so the ordered-writer/mirror/`Once` machinery is unnecessary and the
   "Running must not overwrite a later Completed" guarantee (ADR 0001) holds trivially. Tests need
   no poll-for-persist loop (Rust's did, because its writes were fire-and-forget).

**Why accepted:** patra is the chosen SQL backend (port-plan §2/§3.4); each divergence is forced by
patra's column/SQL model and the synchronous-store decision, and all five Rust behavioral tests pass
unchanged in shape. See `src/sql_store.cyr`.

---

## 11. Hardware: flattened `AcceleratorRequirement` (no `min_chips`) + requirement-token spelling (`engine_hardware.cyr`)

**What:** Rust's `HardwareContext::check_requirements` builds the unavailable error from
`format!("{:?}", step.hardware)` — the `Debug` of the `AcceleratorRequirement` enum, which carries
data (`Tpu { min_chips }`). szal's `StepDef.hardware` was flattened to a plain `REQ_*` i64 at port
row 3 (port-plan §4), dropping the enum payload.

**Divergences (both behavior-preserving for szal's repr):**
1. **`min_chips` is fixed at 1** in `hw_check_requirements` (`count_satisfying(req, 1, profs)`).
   szal has no per-step `min_chips` to thread through, so a `REQ_TPU` step means "any TPU (≥1 chip)".
   Identical to Rust for every requirement except a hypothetical `Tpu { min_chips > 1 }`, which the
   flattened repr cannot express in the first place.
2. **Requirement token is `requirement_name(req)`** (e.g. `"gpu"`, `"tpu"`) rather than the Rust
   `{:?}` Debug spelling (`"Gpu"`, `"Tpu { min_chips: 1 }"`). The full message is otherwise
   identical: `hardware unavailable: step '<name>' requires <req> but no matching device found`. The
   `hardware.rs` test only asserts the message contains `"hardware unavailable"` + the step name, so
   it ports faithfully; the token casing is cosmetic and the flattened repr can't reproduce Debug.

**Why accepted:** forced by the row-3 decision to store `hardware` as a single `REQ_*` i64 (which
matches ai-hwaccel's own `requirement_satisfied(req, min_chips, …)` ABI). The check's observable
verdict (which steps pass/fail) is identical for every requirement szal can represent. See
`src/engine_hardware.cyr` and `docs/development/issues/archive/2026-06-11-registry-new-collision.md` (the
`registry_new` collision that gated this module, resolved by the bote 2.7.5 re-sync).

---

## 12. base64 decode: no error/UTF-8 signalling (`mcp_tools_encoding.cyr`, szal_base64)

**What:** Rust's `szal_base64` decode path returns `McpErrorCode::Internal` for (a) invalid base64
(`STANDARD.decode` error) and (b) decoded bytes that are not valid UTF-8 (`String::from_utf8`).
bayan's `base64_decode` does neither — it returns a best-effort `{ptr, len}` byte buffer for any
input and never validates UTF-8.

**Divergence:** the two `MCP_INTERNAL` error branches are unreachable in the port — malformed input
yields a (possibly garbage) success result rather than a typed error. The **encode** path and the
**valid round-trip decode** path are byte-exact (`encode("hello world") == "aGVsbG8gd29ybGQ="` and
back), which is what the Rust `base64_encode_decode` test exercises.

**Why accepted:** bayan is the stdlib base64 (no decode-error/validation API to thread through), and
the only Rust test covers the valid round trip, which passes unchanged. Hardening this to reject
malformed input is a roadmap follow-up if a consumer needs it. See `src/mcp_tools_encoding.cyr`.

---

## 13. sha256 file hashing capped at 1 MiB (`mcp_tools_hash.cyr`, szal_sha256)

**What:** Rust's `szal_sha256` with a `file` arg reads the whole file uncapped (`tokio::fs::read`).
The port reads through a single fixed `HASH_FILE_CAP` (1 MiB) buffer via `file_read_all`.

**Divergence:** a file larger than 1 MiB hashes only its first 1 MiB (rather than the full contents).
String hashing (`input`) is unaffected and exact; the Rust `sha256_file` test uses a 12-byte file.

**Why accepted:** a fixed buffer is the simplest correct read in Cyrius (no streaming digest wired
yet) and a 1 MiB cap matches szal's file-tool read-cap security posture. Streaming the digest
(`sha256_init`/`_update` over chunks) to remove the cap is a roadmap follow-up. See
`src/mcp_tools_hash.cyr`.

---

## 14. system_info: hardcoded os/arch + second-precision timestamp (`mcp_tools_system.cyr`)

**What:** Rust's `szal_system_info` reports `std::env::consts::OS` / `ARCH` (compile-time per build
target). The port hardcodes `"linux"` / `"x86_64"`. `szal_timestamp`'s `iso8601` field is
second-precision UTC (`"…Z"`) rather than Rust's sub-second `to_rfc3339()` (timezone-offset form).

**Divergences:**
1. **os/arch are literals** matching what the Rust consts resolve to on szal's 2.0.0 target
   (linux/x86_64). A cross-target build would report the wrong values — there is no stdlib
   uname/arch helper to derive them at runtime yet. Exception from 2.3.3: an `--agnos` build reports
   `"os": "agnos"` (a compile-time `#ifdef`, as Rust's consts are compile-time) — §26.
2. **timestamp is second-precision UTC** — the standing `chrono.iso8601` limitation (it cannot
   render or round-trip sub-second / offset RFC3339). `unix_secs`/`unix_ms` are exact.

**Why accepted:** szal 2.0.0 targets linux/x86_64 (the `cyrius build … [x86_64]` target), so the
literals are correct for every supported build; the `system_tools.rs` tests assert only that the
`os`/`arch`/`iso8601` fields are present (not their values). Runtime os/arch detection and sub-second
timestamps are roadmap follow-ups. See `src/mcp_tools_system.cyr`.

---

## 15. json_validate error detail: byte position, not line/column (`mcp_tools_json.cyr`)

**What:** Rust's `szal_json_validate` returns `{valid:false, error, line, column}` for malformed
input (serde's `Error::line()`/`column()`). bayan's parser exposes a message + a single byte
**position** (`_json_err_pos`), not line/column.

**Divergence:** the invalid-JSON result carries `{valid:false, error, position}` (byte offset) instead
of `{error, line, column}`. The valid-JSON result (`{valid, type, size_bytes}`) is exact.

**Why accepted:** bayan is the stdlib JSON parser and its error API is position-based; deriving
line/column would mean re-scanning the input for newlines. The `json_validate_bad` test only asserts
`"valid": false`, which holds. (`szal_json_diff` uses a faithful structural `_json_eq` — order-
independent objects, INT≠FLOAT like serde — so diff parity is exact.) See `src/mcp_tools_json.cyr`.

---

## 16. szal_wc file counting capped at 1 MiB (`mcp_tools_template.cyr`)

**What:** `szal_wc` with a `file` arg reads through a fixed `WC_FILE_CAP` (1 MiB) buffer; Rust reads
the file uncapped (`tokio::fs::read_to_string`). Same shape as the sha256 file cap (§13).

**Divergence:** files over 1 MiB are counted only up to the first 1 MiB. Text-field counting
(lines/words/chars/bytes) is exact — `lines` via `.lines()` semantics (trailing newline adds no empty
line), `words` via whitespace runs, `chars` via UTF-8 leading-byte count, `bytes` via length.

**Why accepted:** same rationale as §13 (fixed buffer + read-cap posture). See `src/mcp_tools_template.cyr`.

---

## 17. base_convert uses i64, not u128 (`mcp_tools_conversion.cyr`, szal_base_convert)

**What:** Rust parses/formats via `u128::from_str_radix`. Cyrius has no 128-bit integer (no bigint
dependency wired), so the port parses and formats with i64.

**Divergence:** values requiring more than 63 bits overflow/wrap rather than converting exactly — the
same `u64→i64` width family as §1, extended to the u128 here. Bases (2/8/10/16), prefix stripping
(0x/0b/0o), digit validation, and lowercase output all match Rust for any value that fits in i64.

**Why accepted:** szal has no bigint dep and 64 bits covers realistic base-conversion inputs; the
`conversion_tools.rs` tests use small values (255, 0xFF, 1010). `szal_byte_format` (f64 via
`fmt_float_buf`, 2-decimal rounding) and `szal_duration_format` are exact. See `src/mcp_tools_conversion.cyr`.

---

## 18. math_eval non-integer formatting (`mcp_tools_math.cyr`, szal_math_eval)

**What:** `szal_math_eval` formats an integer-valued result as i64 (exact, matching Rust's
`val as i64` branch). A non-integer result is formatted with `fmt_float_buf` (10 decimals) +
trailing-zero strip, whereas Rust uses `format!("{val}")` (the shortest round-trip f64 Display).

**Divergence:** fractional results may render with slightly different precision/length than Rust
(e.g. a repeating decimal truncates at 10 places). The integer path is exact. The recursive-descent
evaluator itself (precedence, parens, unary minus, `+ - * / %`, div/mod-by-zero errors, the char
allowlist that blocks injection) is faithful. `^` is in the tool *description* but Rust never
implemented it (not in the char allowlist nor tokenizer) — the port omits it identically.

**Why accepted:** Cyrius has no shortest-round-trip f64 formatter; the `math_tools.rs` tests use
integer results (5, 53), which are exact. See `src/mcp_tools_math.cyr`.

---

## 19. flow_create inline steps use lenient deserialization (`mcp_tools_flow.cyr`, szal_flow_create)

**What:** Rust's `szal_flow_create` deserializes each element of the `steps` array via
`serde_json::from_value::<StepDef>` and returns `McpErrorCode::Validation` ("invalid step: …") on a
malformed element. The port uses step.cyr's `_step_from_v`, which is serde-default lenient (missing
fields default rather than erroring — parity-notes §3).

**Divergence:** the "invalid step" error branch is effectively unreachable in the port; a structurally
unexpected step object yields a defaulted StepDef instead of a typed error. Every other path
(name/mode validation, rollback/timeout, serialization) is exact, and `flow_validate` (DAG cycle
detection) is inherited from flow.cyr unchanged.

**Why accepted:** the szal step deserializer is intentionally lenient (§3 — a codebase-wide idiom),
and the `flow_tools.rs` tests don't exercise malformed inline steps. See `src/mcp_tools_flow.cyr`.

---

## 20. server_info version from `SZAL_VERSION` (`mcp_tools_engine.cyr`, szal_server_info) — no longer a divergence

**What:** Rust's `szal_server_info` reads `version`/`description` from `env!("CARGO_PKG_VERSION")` /
`env!("CARGO_PKG_DESCRIPTION")` (cargo build-time env). The Cyrius analog, `CYRIUS_PKG_VERSION`, is
injected per BUILD UNIT — inside a consumer that vendors `dist/szal-mcp.cyr` it would name the
consumer's version — so the port reports its own `var SZAL_VERSION`, and the description as a
literal copied from `rust-old/Cargo.toml`.

**Status at 2.2.0: exact.** `SZAL_VERSION` is written by `scripts/version-bump.sh`, cross-checked
against `VERSION` by CI, and compared with `./VERSION` at runtime by
`tests/szal_mcp_tools_engine.tcyr`; the same test pins the description to the Rust crate's.
Through 2.1.2 both diverged: the version was a hand-kept `"2.0.0"` literal no bump updated (2.1.0–
2.1.2 all reported 2.0.0), and the description read "Workflow orchestration engine" rather than the
crate's "Workflow engine — step/flow execution with branching, retry, rollback, and parallel
stages". `name`/`mcp_backend`/`capabilities` were always exact.

---

## 21. file_read truncates at a byte boundary (`mcp_tools_file.cyr`, szal_file_read)

**What:** Rust's `szal_file_read` reads the whole file then truncates the *string* to `max_bytes` at
the nearest UTF-8 char boundary ≤ max_bytes. The port reads at most `max_bytes` raw bytes
(`file_read_all`), so a file larger than `max_bytes` may cut mid-codepoint.

**Divergence:** only when a file exceeds `max_bytes` AND the cut lands inside a multi-byte UTF-8
sequence. Files ≤ `max_bytes` (the default is 1 MiB) are byte-identical. The security boundary
(validate_path on every op) and all other file tools are exact.

**Why accepted:** Cyrius reads into a fixed buffer (no read-whole-then-truncate-on-char-boundary
primitive); the `file_tools.rs` tests use small files. `szal_file_stat`'s `modified` field is
second-precision iso8601 (the chrono limitation, §14). stat uses `newfstatat` (syscall 262, stable on
x86_64; raw SYS_STAT is aarch64-fragile per syscalls.cyr). See `src/mcp_tools_file.cyr`.

---

## 22. exec: timeout not enforced + 64 KiB output cap + stderr-after-stdout read (`mcp_tools_process.cyr`)

**What:** Rust's `szal_exec` uses `tokio::process` + `tokio::time::timeout` — async spawn with a real
timeout and concurrent stdout/stderr draining. The port forks/execs directly (no shell, PATH resolved
manually via `getenv("PATH")` + `access(X_OK)`), captures stdout/stderr into fixed 64 KiB buffers, and
reads them sequentially after the child exits.

**Divergences (security posture preserved — no shell, `..`/`/` rejected, cwd validated):**
1. **`timeout_ms` is accepted but NOT enforced** — the command runs to completion. No SIGALRM/poll
   timer is wired, so the `McpErrorCode::Timeout` branch is unreachable. Observably identical for
   commands that finish quickly (the only kind the tests run).
2. **Output capped at 64 KiB per stream**; a command emitting more before exit could block (stdout
   read to EOF, then stderr — no `select`/`poll` loop). Fine for small-output commands.
3. **Minimal child env** (`["PATH=…"]` only) rather than the full inherited environment.

**Why accepted:** Cyrius has no async process/timer primitive wired for this; the `process_tools.rs`
tests use fast, small-output commands (echo/false/which) and exercise the security rejections, all of
which pass. A `poll`-based timeout + drain loop is a roadmap follow-up. See `src/mcp_tools_process.cyr`.

---

## 23. net tools: getent DNS + dotted-quad-only port check + no-UTF8-validate decode (`mcp_tools_net.cyr`)

**What:** Rust's `net_tools` uses `tokio::net` for DNS (`lookup_host`) and TCP (`TcpStream::connect`),
and `reqwest`-free curl-via-`tokio::process` for HTTP. The port:

**Divergences (the SSRF guard `is_safe_url` + the `pool()` rate-limit checks are EXACT — both ported
faithfully and tested):**
1. **DNS resolution shells out to `getent ahosts <host>`** (no `getaddrinfo` wired) — addresses are
   its first-column IPs, deduped. Matches Rust's results for `localhost`/invalid (the tested cases).
2. **`szal_port_check` connects to a dotted-quad host only** (no hostname resolution); the default
   `127.0.0.1` and explicit IPs work, a hostname yields `open:false`. The connect timeout IS enforced
   (`net_connect_nb` poll-based).
3. **`szal_url_encode` decode does not UTF-8-validate** (the Rust `from_utf8` error branch is
   unreachable) — encode/decode/round-trip incl. multibyte UTF-8 are byte-exact.
4. **HTTP curl exec** inherits the §22 process limits (timeout via `--max-time` rather than an async
   guard; the success path is untested — the net tests cover the SSRF rejections).

**Why accepted:** Cyrius has no async DNS/TCP/HTTP client wired; `getent`/`curl` + `net_connect_nb`
cover the tested behavior, and the security-critical pieces (`is_safe_url`, rate limits, http(s)-only,
CR/LF header rejection) are exact. The `net_tools.rs` tests (SSRF blocks, dns localhost/invalid, port
closed/invalid, url encode/decode/round-trip/UTF-8) all pass. See `src/mcp_tools_net.cyr`.

---

## 24. Tool error-message detail + signal-exit edge (multiple `mcp_tools_*.cyr`)

Surfaced by the 2026-06-13 adversarial parity audit of the 15 tool files. All are minor,
test-invisible, and do not change any validation verdict or security check — the error-message
**prefixes** and all pass/fail outcomes match Rust exactly; only an appended underlying-error
**detail** (a different parser's/OS's wording) differs or is omitted.

1. **`base_convert` parse-error detail** (`mcp_tools_conversion.cyr`): Rust emits
   `"invalid number '{value}' for base {from}: {e}"` where `{e}` is the std radix-parse error; the
   port omits the `: {e}` suffix (szal's `_parse_radix` returns a bare -1 with no error text).
2. **`invalid JSON` detail** (`mcp_tools_step.cyr` validate/inspect; same family in
   `mcp_tools_flow.cyr`): Rust appends the serde error (`"invalid JSON: {e}"`); the port emits the
   bare `"invalid JSON"`. Even if bayan's `_json_err_msg` were appended it would NOT match Rust's
   text (different parsers → different wording), so the detail is intentionally dropped. (Cf. §15,
   which already records that json_validate reports a byte position, not serde's line/column.)
3. **`szal_exec` signal-killed exit code** (`mcp_tools_process.cyr`): Rust's `status.code()` returns
   `None` for a signal-terminated child → `-1`; the port computes `(status >> 8) & 0xFF` (= 0 for a
   signal kill, no `WIFEXITED` check). Unreachable for the PATH-resolved, fast, well-behaved commands
   the tool runs in practice (and tested).

**Why accepted:** none affect a tested assertion, a validation outcome, or a security boundary; the
divergent text is the wording of a foreign parser/OS error or an unreachable process state. The audit
found **zero security gaps** (SSRF blocklist, no-shell exec, `..`/`/` rejection, `validate_git_ref`,
CR/LF header rejection, validate_path-on-every-file-op all confirmed exact) and **zero correctness
bugs** (the one flagged `file_stat` "readonly" item was a false positive — `0x92` = `0o222` is exactly
Rust's `mode & 0o222 == 0`).

## 25. JSON with a duplicate object key or a malformed number (stdlib bayan 1.11.1, cyrius 6.7.18)

**What:** szal parses every JSON document with the stdlib's bayan: MCP tool arguments, the JSON a
tool is handed to inspect (`szal_json_validate` / `_path` / `_diff`), and step / flow / record JSON.
From bayan 1.11.1 (szal 2.3.1, cyrius 6.7.18) a document with a **duplicate object key** or a
**malformed number** (`01`, no digits, an integer past i64) does not parse. Before it, bayan answered
the FIRST of two duplicate keys and accepted `01`. A tool whose ARGUMENTS bayan refuses returns
`invalid arguments: <reason> at byte <n>` (`szal_args_parse` / `szal_args_error`, 2.3.1, ADR 0003).
From **bote 3.8.6** (vendored at szal 2.3.2) the dispatcher itself refuses a request that names a key
twice anywhere — `-32600 invalid request: a key named twice, or one that is no text` — before any
handler runs; through bote 3.8.5 it read the FIRST and handed the handler both.

**Rust:** `serde_json::from_str::<Value>` (and the `Value` a Rust tool receives its arguments as)
accepts a duplicate key and keeps the LAST value, reads an integer past u64 as an `f64`, and rejects
`01` ("invalid number"); a serde-derived struct (`StepDef`, `FlowDef`, …) rejects a duplicate field.

| input | Rust | szal ≤ 2.3.0 | szal 2.3.2 (bote 3.8.9) |
|---|---|---|---|
| `tools/call` arguments `{"count":3,"count":3}` (`szal_uuid`) | 3 UUIDs | **1 UUID, success** (read as `{}`) | bote: `-32600 invalid request: a key named twice…`, no handler runs |
| the same arguments handed to the handler directly | — | 1 UUID, success | `invalid arguments: duplicate key at byte 11` |
| `tools/call` arguments `{"count":2,"zz":99999999999999999999999}` | 2 UUIDs (`zz` read as `1e23`, ignored) | **1 UUID, success** | `invalid arguments: integer is out of range for i64 at byte 16` (bote passes it: its schema does not name `zz`) |
| `szal_json_validate` of `{"a":1,"a":2}` (a string argument) | `valid: true` | `valid: true` | `valid: false`, `"duplicate key"` |
| `szal_json_path` / `_diff` over that document | `a` = 2 | `a` = 1 | `invalid JSON` / `invalid JSON in 'a'` |
| `{"a":01}` | refused | accepted | refused (in `tools/call` arguments: bote's `-32700 parse error`) |
| step / flow JSON with a duplicate field | refused | first value used | refused |

(The ≤ 2.3.0 column is the 2.3.0 handlers on cyrius 6.7.18 — "1 UUID, success" is the defect 2.3.1
fixed; on 6.7.9 bayan still accepted duplicates and answered the first. Measured through bote
3.8.4's and 3.8.9's dispatchers and the handlers directly; Rust from `serde_json`'s documented
behaviour, oracle read only.)

**Net:** szal gives Rust's answer for malformed numbers and for step / flow JSON, and refuses —
explicitly — what Rust serves: arguments, or documents a tool inspects, that repeat a key or carry an
integer past i64. Through bote 3.8.6+ szal and bote now agree: a repeated key never reaches a handler.

**Why accepted (2.3.1, re-confirmed 2.3.2):** the refusal is the stdlib's, made deliberately upstream on
a security ground, and since bote 3.8.6 the dispatcher refuses repeated keys too — the whole stack
reads a request one way. Taking the last value would have acted on one bote's schema check never saw
(`{"count":3,"count":"x"}`: bote ≤ 3.8.5 checked `3`). The inputs are non-conforming JSON (RFC 8259:
object names SHOULD be unique) or exceed what a handler holds. Restoring Rust's reading would mean a
JSON parser of szal's own. Decision and alternatives:
[ADR 0003](../adr/0003-refuse-json-the-stdlib-refuses.md). bote's issue, fixed at 3.8.6, is archived
in bote's repo (`bote/docs/development/issues/archive/2026-11-03-request-duplicate-keys-read-first-wins.md`);
szal's tracking note:
[`issues/archive/2026-11-03-bote-request-reader-first-wins-duplicate-keys.md`](issues/archive/2026-11-03-bote-request-reader-first-wins-duplicate-keys.md).

## 26. The agnos target: the MCP bundle built with `--agnos` (szal 2.3.3)

**What:** Rust's szal has no agnos target; the oracle says nothing about one. From 2.3.3
`dist/szal-mcp.cyr` compiles for agnos (`CYRIUS_TARGET_AGNOS`), because hoosh serves its tools there.
Through 2.3.2 it did not: `szal_exec`'s child setup is Linux's (`dup2`, `execve`, a 3-argument
`waitpid`). The rule for the agnos code is Rust's behaviour where agnos can give it. Where it cannot,
the tool fails closed with a stated reason. A Linux syscall number never reaches the agnos kernel.
Linux x86_64 behaviour is unchanged. Each raw number the bundle used now goes through the stdlib's
name for it, and on x86_64 that name has the same number: `sys_getpid` 39, `SYS_GETCWD` 79,
`sys_access` 21, `sys_chdir` 80, `sys_fstatat` 262.

**On agnos:**
1. **`szal_exec`** starts the program from disk through `spawn_path#43` (`SPAWN_F_ARGV` +
   `SPAWN_F_CLEANFD`), its fd 1 and 2 on two pipes (`exec_redirect#62`), both read without blocking,
   in turn, to EOF, then reaped (`WAIT_BLOCK`). Same result shape as Linux.
   - argv[0] is the full path, which the kernel opens; Linux passes the bare name.
   - PATH is searched with a stat in place of `access(X_OK)`, since agnos's `sys_access` answers -1
     for every path and agnos has no permission bits.
   - An unset PATH reads as `/bin`. agnos's default environment holds only HOME and PWD, and agnsh runs
     a bare name as `/bin/<name>`. On Linux an unset PATH finds nothing.
   - The child's environment is `PATH=<$PATH>` alone, as on Linux. When PATH is unset it is the
     kernel's default one, since agnos cannot say "no environment".
   - A death by signal (or no status to reap) is `exit_code: -1, success: false`, which is Rust's
     answer. The Linux path's §24.3 edge (0) does not apply.
   - The kernel's limits refuse a spawn and never truncate: 16 argv entries, 1,024 bytes of argv, and
     1,024 bytes of environment. szal reports the refusal as `command failed: <cmd> could not be
     started: <reason>`.
   - A `cwd` is refused. The cyrius 6.7.18 agnos peer has no chdir, so the program is never run
     elsewhere.
2. **`szal_which`** looks the name up as `szal_exec` would, because agnos ships no `which`. A path
   form is never found, so it cannot probe for files outside PATH.
3. **`szal_system_info`** reports `"os": "agnos"`, compile-time like Rust's `consts::OS`, and
   `cpus: 0`, Rust's own "unknown". sched_getaffinity is Linux's #204, which is no agnos call.
4. **Every tool that takes a path is refused** (PermissionDenied / IoError): the file tools,
   `szal_sha256` and word count given a file, `szal_cwd`, `szal_exec` with a `cwd`, and the git tools
   with a `path`. `szal_validate_path` confines a path to the working directory, and the cyrius 6.7.18
   agnos peer has no getcwd (agnos 1.57.18 added `getcwd#113`; the stdlib does not wrap it yet).
   szal will not guess a root to confine to: `/` would confine nothing. Through 2.3.2 this was a raw
   `syscall(79)`, `blk_info#79` on agnos.

**Why accepted:** a new target, not a departure from Rust on one Rust had. Every agnos answer is
either Rust's or a refusal. Each remaining gap (path tools, `cwd`) closes when the cyrius agnos peer
gains getcwd / chdir wrappers: use them then and drop the refusals. Verified on agnos 1.57.19 under
QEMU by `scripts/agnos-smoke.sh` (`tests/agnos/szal_agnos.cyr`). CI compiles the bundle for agnos.
The issue: [`issues/archive/2026-11-11-szal-mcp-does-not-build-for-agnos.md`](issues/archive/2026-11-11-szal-mcp-does-not-build-for-agnos.md).

---

### Disposition log

- **2026-06-11 — M1 foundation parity audit** (7 modules vs `rust-old`: error/state/migration/bus/
  flow/step/condition, 12-auditor adversarial sweep + skeptic verify): 5 modules clean;
  **2 real divergences found and FIXED Cyrius-side** (oracle untouched) — (1) `state.cyr`: Rust
  `WorkflowState` serde emits PascalCase (`"RollingBack"`), distinct from Display snake_case → added
  `state_json_name`/`state_from_json`; (2) `bus.cyr`: `duration_ms` `Some(0)` rendered `null` → added
  the `WE_DURATION_SET` presence flag. (Predates §1–8; these were the only non-idiom findings all port.)
- **2026-06-11 — M2 result-parity audit** (`engine_result.cyr` + `step.cyr` StepResult deser):
  9 "confirmed" findings, all resolved as **accepted idioms already covered by §1 (u64→i64) and
  §3 (lenient deser)** — documented here, no behavioral change. The audit's suggested fixes that
  proposed editing `rust-old/` (adding `#[serde(default)]` to the oracle) were rejected: parity is
  achieved by matching Rust, not by mutating the frozen oracle. A flagged `vec_new()` OOM gap in
  `flow_result_new` was left as-is to match the house convention (`flow_new`/`step_new` likewise do
  not guard `vec_new()`; Rust `Vec::new()` never fails, so it is not a parity concern).
- **2026-06-11 — M2 storage parity audit** (`storage.cyr` vs `storage.rs`): 3 lenses
  (WorkflowStorage / ExecutionStore / ExecutionRecord serde), auditors primed with this file's
  accepted-idiom list. **0 findings** — full behavioral + serde parity; the pointer-return (§6)
  and deferred-lock (§7) divergences were correctly classified as accepted, not regressions.
- **2026-06-11 — M2 engine_core parity audit** (`engine_core.cyr` vs `engine/mod.rs`): 3 lenses
  (config+context types / handler ABI + emit / check_condition). **0 findings** — field-for-field
  parity. The (fn_ptr, ctx) callback pairs replacing `Arc<dyn Fn → BoxFuture>` (synchronous; no
  async — port-plan §1.7) and the opaque i64 slots for not-yet-ported modules (hardware/heartbeat/
  queue) were correctly classified as accepted design, not divergences.
- **2026-06-11 — M2 engine_step_exec parity audit** (`engine_step_exec.cyr` vs `engine/step_exec.rs`):
  3 lenses (retry/attempts/backoff / failure error messages / timeout + event-metric set).
  **0 findings** — exact parity incl. max_attempts, per-attempt vs total duration, the RetryExhausted
  vs last-error selection, the exact Display strings, and the dual `step_failed` on a final-attempt
  timeout. The worker-thread timeout (§8) was correctly classified as accepted, not a divergence.
- **2026-06-11 — M2 engine_sequential parity audit** (`engine_sequential.cyr` vs `sequential.rs`):
  single-lens (skip order/reasons/shape + condition-Err-runs + failure cascade). **0 findings** —
  exact skip-check order and reason strings, condition parse-error runs (not skips), failed cascade.
- **2026-06-11 — M2 engine_hierarchical parity audit** (`engine_hierarchical.cyr` vs `hierarchical.rs`):
  single-lens (pre-order results / subtree skip propagation / `parent step failed` vs `prior step
  failed` / condition-Err-runs). **0 findings** — faithful recursive tree walk; plain recursion
  replacing `Box::pin` futures is an accepted idiom with identical observable output.
- **2026-06-11 — M2 engine_parallel parity audit** (`engine_parallel.cyr` vs `parallel.rs`): 2 lenses
  (result order + condition pre-pass / semaphore + join + cancel-timeout). **0 findings** — exact
  result order (pre_skipped-first ++ spawn-order), condition-against-pre_skipped, permit floor of 1,
  spawn-order join, skip reasons. The thread/semaphore/worker-slot/orphan idioms (§8) were correctly
  classified as accepted with identical observable output.
- **2026-06-11 — M2 engine_dag parity audit** (`engine_dag.cyr` vs `dag.rs`): 2 lenses (Kahn
  bookkeeping: in-degree/dependents/unlock + re-queue prevention / wave exec + transitive failure +
  skips). **0 findings** — exact in-degree formula, MAX-sentinel double-run prevention, fixed-batch
  waves, `dependency failed` transitive skips, cancel/timeout-stops-with-locked-steps-unrun. The
  ordinal-arena-over-HashMap idiom (CLAUDE.md) was correctly classified as accepted.
- **2026-06-11 — M2 engine_queue_runner parity audit** (`engine_queue_runner.cyr` vs
  `queue_runner.rs`): single-lens (enqueue/dequeue/complete-fail loop + drain exit). **0 findings** —
  Normal-priority enqueue, complete-vs-fail on Completed, one-result-per-step exit. The dropped
  ResourcePool arg (port-plan §3.2) and item-keyed mq_complete/mq_fail were correctly classified as accepted.
- **2026-06-13 — M2 engine_hardware (row 17) self-parity** (`engine_hardware.cyr` vs `hardware.rs`,
  branch-for-branch, oracle read-only): faithful — `detect`/`with_ttl`/`registry`/`check_requirements`/
  `effective_concurrency`/Debug map 1:1 onto ai-hwaccel `cached_registry_new(300)`/`cached_get`/
  `count_satisfying`/`reg_count_by_family`/`reg_has_accelerator`. Two accepted divergences recorded in
  §11 above (flattened `min_chips`=1; `requirement_name` token casing). Wired into `engine_runner` at
  all three entry points (`_engine_check_hardware` after validate, no-op when `config.hardware==0`),
  mirroring the Rust `#[cfg(feature = "hardware")]` blocks. The gating `registry_new` collision (Q9)
  was resolved by the bote 2.7.5 re-sync (`registry_new`→`tool_registry_new`) — see the issue file.
- **2026-06-13 — M3 MCP tool-surface parity audit** (all 15 tool files / 54 tools vs `rust-old/src/
  mcp/tools/*.rs`, 5 read-only adversarial auditors, oracle guarded + re-verified pristine):
  **SECURITY CLEAN across the board** — the SSRF blocklist (`is_safe_url`), no-shell fork/exec +
  `..`/`/` command rejection, `validate_git_ref` leading-`-` rejection, CR/LF header-injection
  rejection, and validate_path-on-every-file-op were all confirmed byte/branch-exact vs Rust. **0
  correctness bugs**: the one flagged `file_stat` "readonly" item was a **false positive** (auditor
  misread Rust std — `readonly()` masks `0o222`, exactly the port's `0x92`). **3 minor, test-invisible
  error-detail/edge divergences** triaged to §24 (base_convert `: {e}` suffix omitted; `invalid JSON`
  serde-detail omitted; `exec` signal-killed exit code → 0 not -1). All previously-documented
  divergences (§12–§23) confirmed accurate. Net: the 54-tool surface ports faithfully; no fixes
  required, no oracle mutation.
