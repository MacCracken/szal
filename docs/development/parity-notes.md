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

**Divergence:** in a `u64` field, a JSON integer in `(i64::MAX, u64::MAX]` (i.e. ≥ 2^63) reads as
`i64::MAX`, and is written back as that. Rust's serde keeps the full unsigned range. (Through 2.3.3 such
a document did not parse at all; bayan 1.11.2, cyrius 6.7.19, reads the number, and szal clamps it:
`_szal_json_int`, `src/json.cyr`.)

In a `u32` field (a step's `max_retries`, a result's `attempts`, a flow's `version`, a tenant's
`max_concurrent_flows`), anything above `u32::MAX` reads as `u32::MAX`, 4294967295 (`_szal_json_u32`).
Rust's serde refuses the document, and `szal_step_create`, which casts with `as u32`, keeps the low 32 bits:
4294967296 is 0 there.

A negative number in either kind counts as an absent one: a tool's argument has its default, or is
`missing required field`, as with Rust's `as_u64()`; a field of step / flow JSON has its default (§3), where
serde refuses the document. Through 2.3.3 the port took it as it was.

A step makes `max_retries + 1` attempts at most. At `u32::MAX` that sum is 0 in a release build of Rust, so
the step never runs, and a panic in a debug build (read in `engine/step_exec.rs`, not run); in the port it is
4294967296. `step_with_retries` takes any i64: a negative number makes one attempt, and the largest i64 stays
the largest (`_step_max_attempts`, `src/engine_step_exec.cyr`).

**Why accepted:** These fields are durations-in-ms, retry counts, attempt counts, versions and limits. A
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

**What:** the JSON deserializers — `_step_from_v_a` / `step_from_json`, `_flow_from_v_a` /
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

**Where:** `src/step.cyr` (`_step_from_v_a`, `_step_result_from_v`), `src/flow.cyr`
(`_flow_from_v_a`), `src/engine_result.cyr` (`_flow_result_from_v`).

## 4. Timestamp precision: epoch-ns `i64` internal, second-precision ISO-8601 at boundaries

**What:** `WorkflowEvent.timestamp` is epoch-nanoseconds `i64` internally; `event_to_json` emits
ISO-8601 at **second** precision (the epoch-ns is truncated to seconds via `iso8601`).

**Divergence:** Rust's `chrono::DateTime<Utc>` serializes at sub-second (RFC-3339) precision; the
Cyrius boundary form drops sub-second digits, so a serialized timestamp does not byte-match Rust's.

**Why accepted:** pre-port decision (roadmap "Timestamps"): `iso8601()` second precision cannot
round-trip sub-second, and second precision is sufficient for event ordering. See
`event_to_json` in `src/bus.cyr`. From cyrius 6.7.22 the stdlib can write and read what Rust writes
(`rfc3339_fmt`, `rfc3339_parse`), so this is a choice now and no longer a limit. Changing it would mix
two forms in stored records, and is left for a release of its own.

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

## 12. base64 decode errors (`mcp_tools_encoding.cyr`, szal_base64) — only the wording differs

**What:** Rust's `szal_base64` decode path returns `McpErrorCode::Internal` for (a) invalid base64
(`STANDARD.decode` error) and (b) decoded bytes that are not valid UTF-8 (`String::from_utf8`).

**Status at 2.4.0:** both are errors in the port too: `base64 decode error: <reason>` and `decoded bytes
are not valid UTF-8`, with the same code. The reason is bayan's text, not the base64 crate's.
(2.4.0 left bayan's own `base64: ` in front of it, so an answer began `base64 decode error: base64: `; 2.4.1
does not.)

Through 2.3.3 neither branch existed. This note said that malformed input gave "a possibly garbage
success result"; since bayan's decoder answers 0 for such input, the tool read address 0 instead and
the process died (measured on 2.3.3 with `"!!!"`, on cyrius 6.7.18 and 6.7.24). Bytes that are not
UTF-8 were returned as they were.

---

## 13. sha256 file hashing capped at 1 MiB (`mcp_tools_hash.cyr`, szal_sha256)

**What:** Rust's `szal_sha256` with a `file` arg reads the whole file uncapped (`tokio::fs::read`).
The port reads `HASH_FILE_CAP` bytes of it at most, 1 MiB.

**Divergence:** a file larger than 1 MiB hashes only its first 1 MiB (rather than the full contents).
String hashing (`input`) is unaffected and exact; the Rust `sha256_file` test uses a 12-byte file.

**Why accepted:** one read is the simplest correct way (no streaming digest wired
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
2. **timestamp is second-precision UTC** (`chrono.iso8601`); the stdlib can write the sub-second form
   since cyrius 6.7.22 (§4). `unix_secs`/`unix_ms` are exact, and from 2.4.0 all three are read from the
   clock once, so they name the same instant.

**Why accepted:** szal 2.0.0 targets linux/x86_64 (the `cyrius build … [x86_64]` target), so the
literals are correct for every supported build; the `system_tools.rs` tests assert only that the
`os`/`arch`/`iso8601` fields are present (not their values). See `src/mcp_tools_system.cyr`.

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

**What:** `szal_wc` with a `file` arg reads `WC_FILE_CAP` bytes of it at most, 1 MiB; Rust reads
the file uncapped (`tokio::fs::read_to_string`). Same shape as the sha256 file cap (§13).

**Divergence:** files over 1 MiB are counted only up to the first 1 MiB. Text-field counting
(lines/words/chars/bytes) is exact — `lines` via `.lines()` semantics (trailing newline adds no empty
line), `words` via whitespace runs, `chars` via UTF-8 leading-byte count, `bytes` via length.

**Why accepted:** same rationale as §13 (one read + read-cap posture). See `src/mcp_tools_template.cyr`.

---

## 17. base_convert uses i64, not u128 (`mcp_tools_conversion.cyr`, szal_base_convert)

**What:** Rust parses/formats via `u128::from_str_radix`. Cyrius has no 128-bit integer (no bigint
dependency wired), so the port parses and formats with i64.

**Divergence:** values requiring more than 63 bits overflow/wrap rather than converting exactly — the
same `u64→i64` width family as §1, extended to the u128 here. Bases (2/8/10/16), prefix stripping
(0x/0b/0o), digit validation, and lowercase output all match Rust for any value that fits in i64.

**Why accepted:** szal has no bigint dep and 64 bits covers realistic base-conversion inputs; the
`conversion_tools.rs` tests use small values (255, 0xFF, 1010). `szal_byte_format` (f64 via
`fmt_float_buf`, 2-decimal rounding) takes its number as in §1. `szal_duration_format` works from the f64, as
Rust does: the fraction goes, a negative number of seconds is `0s` (through 2.3.3 `-5s`), and from 2^63 s on it
is `i64::MAX` (Rust: `u64::MAX`). See `src/mcp_tools_conversion.cyr`.

---

## 18. math_eval: numbers, their formatting, `%` (`mcp_tools_math.cyr`, szal_math_eval) — no longer a divergence

**What:** Rust writes an integer-valued result below 2^63 as an i64 and any other with `format!("{val}")`
(the shortest digits that read back to the f64, never an exponent).

**Status at 2.4.0: no difference known.** 100,000 random expressions (nested, with `%`, very large and very
small numbers, and about one in five malformed) gave the same text, or an error in both, as Rust's evaluator
compiled from `rust-old/`; the words of an error were not compared. The port writes the second kind with the stdlib's `bayan_f64_to_display`
(cyrius 6.7.19); `tests/szal_mcp_tools_math.tcyr` compares fractions, tiny and very large results with
what rustc prints. Through 2.3.3 it wrote ten decimals and cut the zeros at the end, which was short for
`1/3`, and wrong at both ends of the range: `1/100000000000` read `0`, and `99999999999999999999` read
`1.0000000000e+2`, the zeros of its exponent cut too.

A lone `.` is `invalid number`, as Rust's `parse::<f64>` has it, from cyrius 6.7.23 (it was 0), and so is a
number with a second dot. Through 2.3.3 the number ended at that dot and the rest was dropped: `1.2.3+1` was
2.2. `%` is the exact remainder (the stdlib's `f64_fmod`). Through 2.3.3 it was computed from the rounded
quotient, so `10 % 0.1` was 0 (Rust: 0.09999999999999945) and `100000000000000000000 % 7` was 0 (Rust: 2). `^` is in
the tool *description* but Rust never implemented it (not in the char allowlist nor tokenizer) — the port
omits it identically.

---

## 19. flow_create inline steps use lenient deserialization (`mcp_tools_flow.cyr`, szal_flow_create)

**What:** Rust's `szal_flow_create` deserializes each element of the `steps` array via
`serde_json::from_value::<StepDef>` and returns `McpErrorCode::Validation` ("invalid step: …") on a
malformed element. The port uses step.cyr's `_step_from_v_a`, which is serde-default lenient (missing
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

## 21. file_read looks at `max_bytes` of the file, not all of it (`mcp_tools_file.cyr`, szal_file_read)

**What:** Rust's `szal_file_read` reads the whole file as UTF-8 (`read_to_string`), then truncates the
string to `max_bytes` at the nearest char boundary ≤ `max_bytes`. The port reads `max_bytes` and four bytes
more, to see whether a character spans the cut, into a buffer no larger than the file.

**Divergence:** a file with bytes that are not UTF-8 *past* `max_bytes` is refused by Rust and read by the
port. Within `max_bytes` both refuse it (`failed to read <path>: it is not UTF-8 text`), and both cut at a
char boundary. (Through 2.3.3 the port returned such bytes as they were, in a result that was no JSON a
strict reader would take, and cut inside a character. It also took `max_bytes` 0 for the default; 0 gives no
text now, as in Rust.)

**Why accepted:** reading a file of any size to return its first `max_bytes` is what the cap is there to
avoid. `szal_file_stat`'s `modified` field is second-precision iso8601 (§14). stat goes through the
stdlib's `sys_fstatat` and `STAT_*` offsets on Linux and `sys_stat` / `sys_lstat` on agnos. See
`src/mcp_tools_file.cyr`.

---

## 22. exec: what a timeout ends + 64 KiB output cap + minimal environment (`mcp_tools_process.cyr`)

**What:** Rust's `szal_exec` uses `tokio::process` + `tokio::time::timeout` — async spawn with a real
timeout and concurrent stdout/stderr draining. The port forks/execs directly (no shell, PATH resolved
manually via `getenv("PATH")` + `access(X_OK)`) and reads both pipes side by side with `poll`.

**Divergences (security posture preserved — no shell, `..`/`/` rejected, cwd validated):**
1. **`timeout_ms` is enforced from 2.4.1**, with Rust's default of 30,000 and Rust's words, `command timed out
   after <n>ms`, and code, `timeout`. (Through 2.4.0 it was read and not looked at: a program ran for as long as
   it liked.) Three things are the port's own:
   - Rust drops the future and leaves the program running. The port kills it, with every process of its group and
     every descendant that `/proc` shows. So that this group is not the host's, the program gets a session of its
     own (`setsid`), and has no terminal to ask at. On agnos `kill#16` ends the tree.
   - Rust's answer is that sentence alone. The port's is the object of any other run with it as `error`:
     `exit_code` -1, `success` false, and in `stdout` and `stderr` what was written until then.
   - More than 600,000 is refused (§28). Rust takes any u64.
2. **Output is kept up to 64 KiB per stream.** A stream that reaches that is closed, so a program that goes
   on writing gets SIGPIPE, as from `| head`; one that ends by it after a cut counts as exit code 0. Rust
   keeps all of it. (Through 2.3.3 stderr was read only after stdout had ended: a program that filled the
   stderr pipe before it closed stdout hung the host for good.)
3. **Minimal child env** (`["PATH=…"]` only) rather than the full inherited environment.
4. **What the child inherits.** Rust's std gives the child the host's stdin, its blocked signals emptied
   and SIGPIPE at its default, and opens every descriptor of its own close-on-exec. From 2.4.0 the port's
   child has `/dev/null` as its stdin, no blocked signal, SIGPIPE at its default, and no descriptor above
   2 — a consumer's sockets are not all close-on-exec, so the child closes them (hoosh's report,
   [`issues/archive/2026-12-23-hoosh-an-exec-child-inherits-every-descriptor-and-the-signal-mask.md`](issues/archive/2026-12-23-hoosh-an-exec-child-inherits-every-descriptor-and-the-signal-mask.md)).
   Through 2.3.3 it had all of the host's.
5. **How the program ended, in a host that ignores SIGCHLD.** The kernel reaps that host's children itself, and
   then no wait gives their status; so it is with `SA_NOCLDWAIT`, and a SIGCHLD handler may take the status
   first. The port looks at the host's SIGCHLD before each start. Where a status can be lost, a second process
   starts the program, waits for it and sends the status through a pipe. Should a status be lost all the same,
   the exit code is -1. Through 2.3.3 it was 0 and `success: true`, for `false` and for a killed program too.

A program that could not be started is `command failed: <cmd> could not be started: <reason>`, and one a
signal ended has exit code -1, both as in Rust but for the words.

**Why accepted:** the `process_tools.rs` tests use fast, small-output commands (echo/false/which) and
exercise the security rejections, all of which pass. See `src/mcp_tools_process.cyr`.

---

## 23. net tools: getent DNS + dotted-quad-only port check (`mcp_tools_net.cyr`)

**What:** Rust's `net_tools` uses `tokio::net` for DNS (`lookup_host`) and TCP (`TcpStream::connect`),
and `reqwest`-free curl-via-`tokio::process` for HTTP. The port:

**Divergences:**
1. **DNS resolution shells out to `getent ahosts <host>`** (no `getaddrinfo` wired) — addresses are
   its first-column IPs, deduped. Matches Rust's results for `localhost`/invalid (the tested cases).
2. **`szal_port_check` connects to a dotted-quad host only** (no hostname resolution); the default
   `127.0.0.1` and explicit IPs work, a hostname yields `open:false`. The connect timeout IS enforced
   (`net_connect_nb` poll-based). `timeout_ms` is 600,000 at most (§28).
3. **`szal_url_encode`** is exact. From 2.4.0 decode refuses bytes that are not UTF-8 (`decoded bytes are
   not valid UTF-8`), as Rust's `from_utf8` branch does; through 2.3.3 it returned them.
4. **HTTP curl exec** inherits the §22 process limits. The timeout is curl's `--max-time`, as in Rust; a curl that
   still runs two seconds later is killed (`curl timed out after <n>s`). `timeout_secs` is 600 at most (§28),
   and 0, which is "no limit" to curl and so in Rust, counts as 600. An answer past 64 KiB, headers included, is
   cut there, and its status is then read from its first line (the interim one, where a server sends a 103 first);
   where the status that curl adds at the end is in the 64 KiB, or a part of it, it is not left in the body. (A
   body that is cut just after a line break of its own, or after one and up to three digits, loses these as well.)
   What comes of curl's answer is otherwise Rust's from 2.4.0. Through 2.3.3 the port did not take the CR from the
   header lines, so it never saw where they end: the body was in `headers`, and `body` was empty unless the body had
   an empty line. A curl that failed was a success with `status_code` 0; it is `curl failed: <what
   curl says>` now, as in Rust. A curl that fails without a word and without a status is `curl failed: exit code
   <n>`, where Rust answers `status_code` 0. `HEAD` is asked with `-I` as well: `-X HEAD` alone, Rust's way, makes
   curl wait for a body and fail. `-I` cannot stand beside a body, so `HEAD` with one is refused (`a HEAD request
   cannot carry a body`), and with an empty one it is asked without. Rust sends the body; with curl 8.24 its call
   then fails (`curl: (28)` at the timeout, or `curl: (18)` when the server closes) unless the answer has a
   `Content-Length` of 0, or none and the server closes.
5. **An argument with a NUL byte is refused** (`szal_http`, `szal_dns_lookup`; and every tool that takes a
   path or runs a program). Rust's `Command` refuses it too, and so do its file calls. Through 2.3.3 the
   port cut the text there, after it had checked the whole of it: `http://127.0.0.1\0.example.com/` passed
   `is_safe_url`, and curl asked 127.0.0.1.
6. **The host check is stricter than Rust's `is_safe_url`.** Rust cuts the host at the first `/` or `:` and
   compares its text with a list. curl reads a URL in more ways than that, so with Rust, and with the port
   through 2.3.3, `http://u@127.0.0.1/`, `http://127.1/`, `http://2130706433/`, `http://[::ffff:127.0.0.1]/` and
   `http://127%2E0.0.1/` all reach 127.0.0.1. From 2.4.0:
   - the host is what curl takes for it: after the `@` (the last one; curl 8.24 asks no URL with two), up to
     `/`, `?`, `#` or the port. curl gets `-g`, so a URL is one URL;
   - an address is compared as a number, whichever way it is written. Refused are 0/8, 10/8, 127/8, 169.254/16,
     172.16/12, 192.168/16, ::1, ::, fe80::/10, fc00::/7, and an IPv6 address that carries one of the IPv4
     ones (`::a.b.c.d`, `::ffff:a.b.c.d`, `64:ff9b::a.b.c.d`). Rust's list has neither the rest of 127/8 nor
     link-local addresses, and its `::1` never matches, because the host is cut at the first `:`. Other ranges the internet does not carry, 100.64/10 among them, are not
     refused;
   - `localhost.` and `*.localhost` are localhost;
   - a URL without a valid host is a `validation` error: an empty one (`http:///x`), a `%`, a letter outside
     ASCII (write such a name in its `xn--` form), a name whose last part is a number.

   The check was compared with curl 8.24's own reading of the host on 40,000 random URLs: none whose host curl
   takes for an address of those ranges was let through. **A name is not looked up.** One that leads to a private
   address is asked, as in Rust:
   [`issues/2026-12-25-szal-http-asks-a-private-address-behind-a-name.md`](issues/2026-12-25-szal-http-asks-a-private-address-behind-a-name.md).
   The rate limiter's key is that host in lower case; Rust's is all that stands before the first `/`, so another
   port or user part has an allowance of its own there.
7. **A body that starts with `@` is sent as it is** (`--data-raw`). Rust passes it with `-d`, as the port did
   through 2.3.3, and curl then sends the file of that name: any file the host may read, not only one in the
   working directory.
8. **A header name and a method have to be HTTP tokens** (RFC 9110: ASCII letters, digits and ``!#$%&'*+-.^_`|~``).
   Rust hands on any, as the port did through 2.3.3. curl reads `-H "@name: value"` as a file of header lines,
   `name: value` being its path, and sends those that look like a header. It writes the method into the request as
   it is, so one with a line break is a whole request before the one that was asked for. Now they are `invalid
   header name: '<name>'` and `invalid method: '<method>'`, both `validation` errors. A line break in a header
   keeps Rust's error.
9. **A hostname that starts with `-` is not looked up**, because `getent` takes it for an option: `--help` gave the
   words of its help as addresses, and `-i` the address 127.0.0.1. It is `DNS lookup failed for <hostname>`, as
   Rust's resolver has it. `szal_which` had the same fault, in Rust too (`which --version` succeeds where `which` is
   GNU's, so `found` was true): the name comes after a `--` from 2.4.0.

**Why accepted:** Cyrius has no async DNS/TCP/HTTP client wired; `getent`/`curl` + `net_connect_nb`
cover the tested behavior. The `pool()` limits, http(s)-only and the CR/LF header rejection are Rust's; the host
check, the body, the header names and the method go past Rust because Rust's let a caller reach what they are
there to keep from it. The `net_tools.rs` tests (SSRF blocks, dns localhost/invalid, port closed/invalid, url
encode/decode/round-trip/UTF-8) all pass. See `src/mcp_tools_net.cyr`.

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
3. ~~**`szal_exec` signal-killed exit code**~~ — repaired at 2.4.0: a program that a signal ended has
   exit code `-1` and `success: false`, as Rust's `status.code()` gives. Through 2.3.3 it was 0 and
   `success: true` (`(status >> 8) & 0xFF` with no check how the child ended).

4. **A `path` that is no git repository** (`mcp_tools_git.cyr`): `szal_git_status` and `szal_git_branch` are an
   error with git's words from 2.4.1 (`fatal: not a git repository …`, `io_error`), as `szal_git_log` and
   `szal_git_blame` always were. Rust reads a failed `git status` as an empty one, so the answer there is
   `"clean": true` with no branch, and an empty list of branches; so did the port through 2.4.0.
5. **An empty `search` or `delimiter`** (`mcp_tools_template.cyr`; written down at 2.4.1, and so since the port): to
   `szal_text_replace` it is found nowhere, so the text comes back as it is, and to `szal_text_split` the text is
   one part. Rust finds an empty string at each character: `abc` with `y` for it is `yaybycy`, and its parts are
   `["", "a", "b", "c", ""]`.

**Why accepted:** none affect a tested assertion or a security boundary, and but for the last two no verdict; the
divergent text is the wording of a foreign parser/OS error. The audit
found **zero security gaps** against Rust (SSRF blocklist, no-shell exec, `..`/`/` rejection, `validate_git_ref`,
CR/LF header rejection, validate_path-on-every-file-op all confirmed exact; it passed over what
validate_path does with a symlink, which is not Rust's: §27, and over what gets past the blocklist in Rust and
port alike: §23) and **zero correctness
bugs** (the one flagged `file_stat` "readonly" item was a false positive — `0x92` = `0o222` is exactly
Rust's `mode & 0o222 == 0`).

## 25. JSON with a duplicate object key or a malformed number (stdlib bayan, from cyrius 6.7.18)

**What:** szal parses every JSON document with the stdlib's bayan: MCP tool arguments, the JSON a
tool is handed to inspect (`szal_json_validate` / `_path` / `_diff`), and step / flow / record JSON.
From bayan 1.11.1 (szal 2.3.1, cyrius 6.7.18) a document with a **duplicate object key** or a
**malformed number** (`01`, no digits; then also an integer past i64) does not parse. Before it, bayan answered
the FIRST of two duplicate keys and accepted `01`. A tool whose ARGUMENTS bayan refuses returns
`invalid arguments: <reason> at byte <n>` (`szal_args_parse` / `szal_args_error`, 2.3.1, ADR 0003).
From **bote 3.8.6** (vendored at szal 2.3.2) the dispatcher itself refuses a request that names a key
twice anywhere — `-32600 invalid request: a key named twice, or one that is no text` — before any
handler runs; through bote 3.8.5 it read the FIRST and handed the handler both.

**Rust:** `serde_json::from_str::<Value>` (and the `Value` a Rust tool receives its arguments as)
accepts a duplicate key and keeps the LAST value, reads an integer past u64 as an `f64`, and rejects
`01` ("invalid number") and `1e400` ("number out of range"); a serde-derived struct (`StepDef`, `FlowDef`, …) rejects a duplicate field.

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

**From szal 2.4.0 (bayan 1.11.7, bote 3.9.0, cyrius 6.7.24)** the same numbers parse as in Rust, and a
repeated key is what is left. Measured on both versions, through the handlers:

| input | Rust | szal 2.3.3 | szal 2.4.0 |
|---|---|---|---|
| `szal_uuid` with `"zz":99999999999999999999999` beside `"count":2` | 2 UUIDs | `invalid arguments: integer is out of range for i64…` | 2 UUIDs |
| `szal_template_render` of `[{{a}}]` with `a` = 18446744073709551615 | `[18446744073709551615]` | the same refusal | `[18446744073709551615]` |
| `szal_json_validate` of `18446744073709551616` | `valid: true` | `valid: false` | `valid: true` |
| `szal_step_create` with `"timeout_ms":18446744073709551615` | that number (`u64::MAX`) | the same refusal | 9223372036854775807 (§1) |
| `szal_step_create` with `"max_retries":4294967296` | 0 (`as u32`) | 4294967296 | 4294967295 (§1) |
| `szal_step_create` with `"timeout_ms":-1` | 30000, the default | -1, and the step times out at once | 30000 |
| `szal_step_create` with `"timeout_ms":1e400`, or any other argument written so | refused | the default, success | `invalid arguments: number out of range at byte <n>` |
| `szal_json_validate` of a string with a raw tab or another byte below 0x20 in it; the same in arguments | refused | `valid: true`; read as it is | `valid: false`, `"control character in string"`; `invalid arguments: …` |
| a document whose string holds bytes that are not UTF-8 | cannot arise (`String`) | read as it is | refused; in step / flow / record JSON that szal reads back, each bad sequence reads as U+FFFD |

The JSON szal writes is UTF-8 throughout from 2.4.0 (tool results, step / flow / record / tenant JSON, a
stream's `data` line, an event's JSON): a program's output, a file's name or a step's error may hold any
byte, and such a sequence is written as U+FFFD, as Rust's `String::from_utf8_lossy` does
(`_szal_json_build` and `_szal_utf8_lossy`, `src/json.cyr`). A float past 2^53 is the same number in other digits: bayan writes
`18446744073709552000.0`, serde_json `1.8446744073709552e19`.

**Net:** which JSON szal reads is Rust's choice but for a repeated key: arguments, or documents a tool
inspects, that repeat one are refused — explicitly — where Rust serves them. What a number then means in a field of szal's own
is Rust's within the field's range; past i64, past u32 and below 0 see §1, and for step / flow JSON §3.
Through bote 3.8.6+ szal and bote agree: a repeated key never reaches a handler.

**Why accepted (2.3.1, re-confirmed 2.3.2):** the refusal is the stdlib's, made deliberately upstream on
a security ground, and since bote 3.8.6 the dispatcher refuses repeated keys too — the whole stack
reads a request one way. Taking the last value would have acted on one bote's schema check never saw
(`{"count":3,"count":"x"}`: bote ≤ 3.8.5 checked `3`). The inputs are non-conforming JSON (RFC 8259:
object names SHOULD be unique). Restoring Rust's reading would mean a
JSON parser of szal's own. Decision and alternatives:
[ADR 0003](../adr/0003-refuse-json-the-stdlib-refuses.md). bote's issue, fixed at 3.8.6, is archived
in bote's repo (`bote/docs/development/issues/archive/2026-11-03-request-duplicate-keys-read-first-wins.md`);
szal's tracking note:
[`issues/archive/2026-11-03-bote-request-reader-first-wins-duplicate-keys.md`](issues/archive/2026-11-03-bote-request-reader-first-wins-duplicate-keys.md).

## 26. The agnos target: the MCP bundle built with `--agnos` (szal 2.3.3, path tools 2.4.0)

**What:** Rust's szal has no agnos target; the oracle says nothing about one. From 2.3.3
`dist/szal-mcp.cyr` compiles for agnos (`CYRIUS_TARGET_AGNOS`), because hoosh serves its tools there.
Through 2.3.2 it did not: `szal_exec`'s child setup is Linux's (`dup2`, `execve`, a 3-argument
`waitpid`). The rule for the agnos code is Rust's behaviour where agnos can give it. Where it cannot,
the tool fails closed with a stated reason. A Linux syscall number never reaches the agnos kernel.
Linux x86_64 behaviour did not change with it. Each raw number the bundle used now goes through the stdlib's
name for it, and on x86_64 that name has the same number: `sys_getpid` 39, `sys_getcwd` 79,
`sys_access` 21, `sys_chdir` 80, `sys_fstatat` 262.

**On agnos:**
1. **`szal_exec`** starts the program from disk through `spawn_path#43` (`SPAWN_F_ARGV` +
   `SPAWN_F_CLEANFD`), its fd 1 and 2 on two pipes (`exec_redirect#62`), both read without blocking,
   in turn, to EOF, then reaped. When `timeout_ms` is over, `kill#16` ends the program and what it started
   (2.4.1; §22). Same result shape as Linux.
   - argv[0] is the full path, which the kernel opens; Linux passes the bare name.
   - PATH is searched with a stat in place of `access(X_OK)`, since agnos's `sys_access` answers -1
     for every path and agnos has no permission bits.
   - An unset PATH reads as `/bin`. agnos's default environment holds only HOME and PWD, and agnsh runs
     a bare name as `/bin/<name>`. On Linux an unset PATH finds nothing.
   - The child's environment is `PATH=<$PATH>` alone, as on Linux. When PATH is unset it is the
     kernel's default one, since agnos cannot say "no environment".
   - A death by signal (or no status to reap) is `exit_code: -1, success: false`, which is Rust's
     answer.
   - Its fd 0 is a pipe that nobody can write to, so it reads EOF and does not take keys from the host
     (2.4.0; through 2.3.3 it had the host's).
   - The kernel's limits refuse a spawn and never truncate: 16 argv entries, 1,024 bytes of argv, and
     1,024 bytes of environment. szal reports the refusal as `command failed: <cmd> could not be
     started: <reason>`.
   - A `cwd` works from 2.4.0. A child inherits its creator's working directory, so szal enters `cwd`,
     spawns, and goes back; if it could not go back it does not go in. (Through 2.3.3 a `cwd` was
     refused: the cyrius agnos peer had no chdir until 6.7.22.)
2. **`szal_which`** looks the name up as `szal_exec` would, because agnos ships no `which`. A path
   form is never found, so it cannot probe for files outside PATH.
3. **`szal_system_info`** reports `"os": "agnos"`, compile-time like Rust's `consts::OS`, and
   `cpus: 0`, Rust's own "unknown". sched_getaffinity is Linux's #204, which is no agnos call.
4. **The path tools work from 2.4.0**, on an agnos 1.57.18 or later (`getcwd#113`, `chdir#112`; the
   stdlib names them since cyrius 6.7.22): the file tools, `szal_sha256` and word count given a file,
   `szal_cwd`, `szal_exec` with a `cwd`, and the git tools with a `path`, where there is a `git` to run.
   A file's path and a `cwd` are confined to the directory the program runs in, as on Linux; a git tool's
   `path` is not, as in Rust. Through 2.3.3 all of them were refused there.
   - **For a program that runs in `/` a file's path and a `cwd` are still refused**, on Linux as on agnos:
     `szal_validate_path` takes only the working directory itself and what starts with it and a `/`,
     which for `/` is `//`. Rust's `starts_with` compares components and lets everything through. szal
     keeps the refusal: `/` confines nothing, and agnos starts its services there.
   - On an older kernel there is no working directory to ask for, and they are refused as before.

**Why accepted:** a new target, not a departure from Rust on one Rust had. Every agnos answer is either
Rust's or a refusal. Verified on agnos 1.57.19 (2.3.3), 1.58.2 (2.4.0) and 1.58.4 (2.4.1) under QEMU by
`scripts/agnos-smoke.sh` (`tests/agnos/szal_agnos.cyr`). CI compiles the bundle for agnos.
The issue: [`issues/archive/2026-11-11-szal-mcp-does-not-build-for-agnos.md`](issues/archive/2026-11-11-szal-mcp-does-not-build-for-agnos.md).

## 27. Paths: a symlink is followed wherever it leads (`mcp.cyr`, szal_validate_path)

**What:** Rust's `validate_path` canonicalizes the path (`tokio::fs::canonicalize`), so symlinks and `..`
are resolved on the disk before the result is compared with the working directory. szal resolves `.` and
`..` in the text only, and never reads a link. This holds for all that goes through
`szal_validate_path`: `szal_file_read`, `szal_file_write`, `szal_dir_list`, `szal_file_stat`,
`szal_path_exists`, the `file` of `szal_sha256` and `szal_wc`, and the `cwd` of `szal_exec`.

**Divergence, security-relevant:** a symlink inside the working directory that leads out of it is followed,
where Rust refuses with `path '<path>' is outside working directory`. szal's column is measured, at 2.4.0,
in a directory with the links `f -> ../outside/secret.txt` and `dir -> ../outside`; Rust's is read from
its source:

| call | Rust | szal |
|---|---|---|
| `szal_file_read` / `szal_sha256` / `szal_wc` of `f` | refused | reads the file outside |
| `szal_file_write` to `dir/new.txt` | refused | writes the file outside |
| `szal_dir_list` of `dir`, `szal_file_stat` of `dir/secret.txt` | refused | answers for what is outside |
| `szal_exec` with `"cwd":"dir"` | refused | runs in the directory outside |

A recursive `szal_dir_list` does not enter a link it comes across, in either.

**Smaller ones, from the same cause:**
- The path in an answer is the one that was given, made absolute, not the link's target. So
  `szal_file_stat` of a link says `"type": "symlink"`, where Rust describes what the link leads to.
- `dir/..` is the directory that holds the link. In Rust it is the parent of the link's target.
- A path whose parent directory does not exist passes, and the tool then fails or answers by itself:
  `szal_file_read` with `failed to read <path>` (`io_error`), `szal_path_exists` with `"exists": false`.
  Rust refuses both (`failed to resolve parent path: …`, `permission_denied`).

**Why it is so:** Cyrius's stdlib has no canonicalize, and the lexical check was chosen for 2.0.0. It
stops a path that names a place outside; it does not stop a link somebody has put inside, and `szal_exec`
can put one there. Whether to resolve links (a walk over the components with `sys_readlink`) is an open
decision in the [roadmap](roadmap.md) ("`validate_path` symlink semantics").

## 28. Limits on what one call may take (`bounds.cyr`, every tool; from szal 2.4.1)

**What:** a tool runs in its host's process, on its host's thread. Rust's szal bounds what a tool reads and lists
(the 10,000 directory entries, 100 commits, 256 random bytes, …), and leaves the rest to the allocator, which
ends the process, and to tokio. The port has these as well, each an error of the tool. The names, the numbers and
the errors are in [`../guides/limits.md`](../guides/limits.md).

**Divergences:** where the port says no, and Rust answers or dies.
1. **An answer longer than 16 MiB** (`the answer would be longer than 16777216 bytes`). Its length is counted before
   it is written, or, for a template, while it is filled in: a document of 2 MB can print to 252 MB, and a text of 1 MB with 1 MB for each of its letters is
   a terabyte.
2. **A call that needs more than 512 MiB of memory**, and one that the system refuses memory (`out of memory`,
   where Rust aborts).
3. **More than 256 parentheses open at once** in `szal_math_eval` and in a step's `condition`, where `!` counts too.
   Rust's evaluators recurse as well, once for each, and a long enough row of `(` ends its process. The operands of
   a chain of `||` or `&&` are no nesting here.
4. **More than 10,000 steps** in the JSON of a flow or a step, sub-steps counted.
5. **A time limit of more than ten minutes** for `szal_exec`, `szal_port_check` and `szal_http`, and two minutes for
   `git`, `which` and `getent`, which Rust waits for without one.
6. **A named pipe, a device or a socket where a file is expected** (`szal_file_read`, `szal_file_write`,
   `szal_sha256`, `szal_wc`): `failed to read <path>` or `failed to write <path>`. The port looks at the path before
   it opens it. Rust opens it, which waits until somebody opens the other end, on a thread of tokio's pool.

**What did not change:** the verdicts of `flow_validate`. It peels steps off (Kahn) where Rust walks depth first, so
that a chain of steps takes no stack. Both say whether there is a cycle and name the flow, not the steps on it; a
dependency on an unknown step is reported after a cycle; and of two steps with one id the later one's dependencies
count, as in Rust's `HashMap`.

**Why accepted:** a call that ends the process it runs in ends every other caller's work with it. Each limit is far
past what a workflow, a formula or a page of text needs. The suites are `tests/szal_bounds.tcyr`,
`tests/szal_tool_limits.tcyr` and `tests/szal_tool_refused.tcyr`.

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
  rejection, and validate_path-on-every-file-op were all confirmed byte/branch-exact vs Rust (not so
  for symlinks: §27, written down at 2.4.0). Exact was not safe: the blocklist could be passed in Rust and port
  alike, and is stricter than Rust's since 2.4.0 (§23). **0
  correctness bugs**: the one flagged `file_stat` "readonly" item was a **false positive** (auditor
  misread Rust std — `readonly()` masks `0o222`, exactly the port's `0x92`). **3 minor, test-invisible
  error-detail/edge divergences** triaged to §24 (base_convert `: {e}` suffix omitted; `invalid JSON`
  serde-detail omitted; `exec` signal-killed exit code → 0 not -1). All previously-documented
  divergences (§12–§23) confirmed accurate. Net: the 54-tool surface ports faithfully; no fixes
  required, no oracle mutation.
