# szal — Current State

> Refreshed every release. CLAUDE.md is preferences/process/procedures
> (durable); this file is **state** (volatile).

## Version

**2.4.1** (2026-12-27) — Rust→Cyrius port. Rust 1.2.0 (13172 lines) frozen at `rust-old/` (git tag
`1.2.0`) as the parity oracle. `VERSION` is the single source of truth; `cyrius.cyml` reads
`${file:VERSION}`, and `scripts/version-bump.sh` also writes the one derived copy, `var SZAL_VERSION`
in `src/mcp_tools_engine.cyr` (what `szal_server_info` reports; CI cross-checks the two).

## Toolchain

- **Cyrius pin**: `6.7.24` (`cyrius.cyml [package].cyrius`), the last release of cyrius 6.7. cyrius 6.8
  was out by the time of szal 2.4.0; szal has not moved to it. Suite at this pin: **3,685 assertions
  across 53 test files**, 5 fuzz harnesses (358,610 properties), 15 benchmarks, main — 0 failures. 2.4.0
  had 2,200 in 49 files. Three of those are not there as they were, because they asked for what 2.4.1
  repairs: `szal_git_status` and `szal_git_branch` without an error where git fails, and `szal_http`
  without a limit for a very large `timeout_secs`. History: 6.1.33 (M0) → 6.1.34 → 6.1.35 → 6.1.36 →
  6.1.37 → 6.2.2 → 6.5.2 → 6.5.35 → 6.6.2 → 6.6.6 → 6.6.20 → 6.7.9 → 6.7.18 → 6.7.24.
- **6.7.19–6.7.24, checked at 2.4.0.** What reached szal: the stdlib's `fs.cyr` has an `_fs_entry` of
  its own (szal gave up the name at 2.4.0); two files that define one public fn are an error under
  `--strict` (6.7.24); bayan reads integers up to `u64::MAX`, refuses `1e400`, and refuses a string that
  is not UTF-8 or has a raw control character in it (6.7.19); `alloc_push` lets a caller put szal's allocations in an arena of its own
  (6.7.19), so what szal keeps for good comes from the freelist (`mcp_pool`, `mcp_tenant`) or is static
  (the storage vtables; `tests/szal_alloc_scope.tcyr`). A map made there has to be grown there:
  `map_new_str_a(al)` with `map_set_a(al, ..)`, for the same `al`, because a rehash gives the old table
  back to `al` from 6.7.21 on; agnos has getcwd and chdir (6.7.22).
- **6.7 language changes, checked against szal's code at 2.3.0:** `!` is a real operator (6.7.3; it
  used to be dropped, so `!x` was `x`) — szal has no lone `!`; `trait` / `const` / `true` / `false` /
  `do` / `dyn` are reserved — szal uses none as a name; unary `-` / `~` on a constant binds tighter
  than a following literal operator (6.7.9) — szal writes `(0 - 1)`. 6.7.10–6.7.18 (checked at
  2.3.1) are typed-struct / vector / generic semantics szal's untyped code does not use, plus FA2-1
  (a statement that is only `load64(..)` etc. no longer compiles — none in szal). Re-check at the
  next language minor; the full list is cyrius's `docs/development/ecosystem-migration.md`.
- **bayan 1.11.1 (cyrius 6.7.18) refuses JSON with a duplicate object key or a malformed number**
  (`01`): such a document does not parse. A tool whose arguments bayan refuses returns
  `invalid arguments: <reason> at byte <n>` (2.3.1; before, handlers read them as `{}` and ran on
  defaults). Rust accepts duplicates (last wins); szal refuses because bote's schema check reads the
  FIRST — ADR 0003, parity-notes §25.
- **`cyrius build` writes `cyrius.lock`** (from 6.6.20): the hashes of the provisioned stdlib files
  plus a `cyrius <pin>` trailer. Deterministic, and committed (the siblings commit theirs).
  **On a pin move, `rm -rf lib cyrius.lock && cyrius lib sync` first:** a `lib sync` over the old
  pin's `lib/` keeps the files the old *build* pulled in (`mmap` / `boxed` / `sys` / `slice`) at their
  old content and hashes them into the new lock, and the build then refuses the lock ("DISAGREE
  under an unchanged pin"). CI starts from an empty `lib/`.
- **The pin now selects the compiler.** The 6.6.x wrapper re-execs `~/.cyrius/versions/<pin>/bin/
  cyrius` and that binary uses its SIBLING `cycc`, so plain `cyrius build` compiles with the pinned
  compiler (`cyrius --version` inside the repo prints the pin). The 2.1.1-era trap — a newer
  `~/.cyrius/current` silently compiling against the pinned `lib/` — is gone. `CYRIUS_HOME` now means
  the `~/.cyrius` ROOT; pointing it at `versions/<v>` breaks lookups.
- **`cyrius build` re-syncs `lib/` from the pinned snapshot before compiling** (the declared
  `[deps].stdlib` subset). A stale `lib/` can no longer shadow the pin — and an experiment that
  mutates a `lib/` file is silently undone, so the build "passes" against the real code. To test a
  mutated stdlib file, change a COPY and compile with `~/.cyrius/versions/<pin>/bin/cycc < file`.
- **stdlib provisioning:** `cyrius lib sync` provisions 61 files (the declared subset plus what they
  include), and the build pulls in 9 more (`lib/math.cyr`, which `main.cyr` includes and the manifest
  does not declare, is one). It prints a note that `chrono_tz` and `hashmap_fast` are "outside the
  declared footprint"; both are included by stdlib modules szal uses.
- **Both szal toolchain workarounds are retired** (2.2.0): `thread_join`'s lost wakeup was fixed in
  cyrius 6.5.8, and the bit-62 enum-constant fold in 6.5.36 (cyrius now names 6.5.31–6.5.35 as pins
  with a known Critical). History: `issues/archive/`.
- **A later same-named enum constant wins for EVERY read, including code compiled earlier** — at any
  var index, on 6.6.6, 6.6.20, 6.7.9, 6.7.18 and 6.7.24 alike (measured at 2.2.1–2.4.0). That is how two szal files each
  declaring `TOK_LPAREN` broke the condition parser in every build with the math tool (fixed 2.2.0).
  Through cyrius 6.6.7 a constant past var index 1024 was also not folded and its conflicting
  redeclaration printed nothing; from 6.6.8 it folds (so `var buf[ENUM]` works at any index) and the
  conflict warns. `scripts/scan-collisions.sh` flags any name two szal files both define, and every
  cross-kind clash `cyrius build --strict` is still silent on.
- **`cyrius distlib`'s sidecar verify read the stdlib snapshot in filesystem-listing order** on
  6.6.20: a name two leaves both declare went to whichever was listed first, so a sidecar could
  differ between hosts. szal's did (`O_WRONLY`: `io` vs the syscalls peers), fixed at 2.2.1 by
  `src/mcp_bundle.cyr`'s `include "lib/io.cyr"` seed. cyrius 6.7.7 sorts the snapshot; at 6.7.9 the
  bundle is order-independent with or without the seed (kept), and at 6.7.18 with it. To re-check: copy
  `~/.cyrius/versions/<pin>` into two `CYRIUS_HOME` roots on tmpfs, filling `lib/` in opposite orders,
  run `cyrius distlib mcp` in a scratch copy of the tree under each, and `cmp` the outputs.

## Milestone

> The per-module log below is the port record. Its API names are as-ported: 2.2.0 renamed
> szal's colliding and consumer-facing symbols (ADR 0002) — `result_ok` is now `szal_result_ok`,
> `validate_path` `szal_validate_path`, `all_tools` `szal_all_tools`, `mcp_tool_new`
> `szal_tool_new`, `uuid_generate` `szal_uuid_generate`, and so on; the full table is in
> CHANGELOG.md [2.2.0]. Of the helpers it names, 2.4.1 removed `_parse_args`, `_str_replace` and `_split_by_str`.

**M1 — Project wiring + foundation. ✅ COMPLETE (2026-06-11).** Wiring done; all 9 foundation
modules ported, tested, wired into `main`; adversarial parity audit run + both findings fixed.

- ✅ Wiring: `VERSION`→2.0.0, full `cyrius.cyml` ([package]/[build]/[deps]+ai-hwaccel block),
  GPL-3.0-only `LICENSE`, `/lib/` gitignored, `cyrius lib sync` (88 stdlib modules),
  `src/main.cyr` builds `--strict` green and runs.
- ✅ Foundation modules ported (port-plan §4 rows 0–7), each cross-checked vs `rust-old` and
  self-tested `--strict` green: `error` (30), `state` (61), `uuid` (33), `md5` (13), `bus` (65),
  `step` (142), `condition` (197), `flow` (49), `migration` (34) — **624 assertions, 0 failures**.
  Combined `tests/szal_core.tcyr` (24) proves single-pass composition. ~3,300 lines of Cyrius.
  (`step` grew +11 in M2: a `StepResult` deserializer `step_result_from_json`/`_step_result_from_v`
  was added to fill the to/from-json asymmetry — `engine_result.from_json` is its first consumer.)
- ✅ M1 exit gates green (re-verified under 6.1.35): `cyrius build --strict` clean · all tests
  pass · `cyrius lint` clean · `cyrius fmt <f> --check` clean · `cyrius doc --check` clean (0 undocumented).
- ✅ Foundation wired into `src/main.cyr`: full single-pass include order (proven by
  `tests/szal_core.tcyr`) + a smoke `main()` that builds a 2-step DAG and `flow_validate`s it.
  `cyrius build --strict` green, `./build/szal` prints `szal ready`, fmt+lint clean.
  (`cyrius.cyml` `[lib]`/`[lib.core]` dist-bundle lists stay deferred to M5 `cyrius distlib`
  per the manifest comment.) bus's majra `EventBus` deferred to M3.
- ✅ Adversarial parity audit vs `rust-old` (7 module auditors + per-finding skeptic verify):
  5 modules clean (error/migration/flow/step/condition); **2 confirmed divergences, both fixed
  Cyrius-side** (oracle untouched):
  - **state (critical, json-shape):** Rust `WorkflowState` derives `Serialize` with no
    `rename_all`, so serde emits PascalCase (`"RollingBack"`) — distinct from the Display
    snake_case (`"rolling_back"`). The port had only the snake_case form and mislabeled it
    "serde". Fix: added `state_json_name`/`state_from_json` (PascalCase serde wire form) alongside
    `state_name`/`state_from_name` (Display); +8 assertions. Unblocks `storage.cyr` (M2).
  - **bus (major, json-shape):** `duration_ms` Some(0) rendered `null` (a 0-sentinel can't tell
    Some(0) from None; Rust struct has no `skip_serializing_if`, so serde emits `0`). Fix: added
    `WE_DURATION_SET` presence flag (mirrors the existing `WE_ATTEMPT_SET`); WE_SIZE 72→80; +3 assertions.

**M2 — Engine core + executors. ✅ COMPLETE (2026-06-13).** All §4 rows 8–21 ported in topological
order, each cross-checked vs `rust-old` and self-tested `--strict` green. **Q9, Q10, Q11 all
RESOLVED.** Q10 (concurrency) + Q11 (logging) shipped in practice on the cooperative-cancel +
thread-safe-`alloc` model (parity-notes §8). **Q9 (`registry_new` collision) resolved 2026-06-13** by
the bote 2.7.5 re-sync (`registry_new`→`tool_registry_new`), which unblocked and shipped **row 17
`engine_hardware`** (below). The `Engine` (row 20) drives all six modes end-to-end, `sub_flow_handler`
(row 21) runs nested flows, and `engine_hardware` (row 17) gates execution on accelerator
availability — **M2 is feature-complete.**

**M3 — Streaming, persistence, MCP. ✅ COMPLETE (2026-06-13).** Streaming (`stream.cyr`) + persistence
(`sql_store.cyr`, patra) + MCP core (`mcp.cyr` validate_path/result/registration) + MCP pool/tenant +
**ALL 15 tool groups / 54 tools** (encoding, hash, system, json, template, conversion, math, state,
step, flow, engine, file, process, git, net) + `all_tools()`/`szal_register_tools()` aggregator —
ported, tested (per-group + full-stack), security-audited (validate_path / no-shell exec / SSRF guard
/ rate limits), and wired into `main()`. bote-core 2.7.5 + full majra 2.4.6 + ai-hwaccel vendored.
- ✅ **row 22 `src/stream.cyr`** — `ProgressHub` + SSE encoding. Rust's `tokio::broadcast` →
  **per-subscriber bounded channels** (port-plan's documented alternative): `hub_new(cap≥1)`/
  `hub_subscribe`(→`chan_new(cap)`)/`hub_sink`(ProgressSink cb pair fanning to every subscriber)/
  `hub_subscriber_count`. `sse_frame(event/0, id/0, data)` (multi-line `data` → multiple `data:`
  lines + blank-line terminator), `progress_to_sse` (event=`SSE_EVENT_NAME`, id=step id, data=
  serialized StepProgress), `SSE_EVENT_NAME="step_progress"`. ONE lag-semantics divergence
  (parity-notes §9): `chan_send` blocks when a subscriber is full vs tokio drop-oldest (no
  `chan_try_send` in stdlib). `tests/szal_stream.tcyr` (14). lint/fmt/doc clean.
- ✅ **row 23 `src/sql_store.cyr`** — patra-backed `ExecutionStore`. Schema
  `execution_id STR, flow_name STR, data TEXT` (patra TEXT isn't WHERE-matchable + no PRIMARY KEY →
  keyed/filtered cols are 256-byte STR; only the JSON record is TEXT). Upsert = DELETE-then-INSERT
  (no `ON CONFLICT`; only INSERT writes TEXT). `sqlite_store_connect/migrate/save/get/list/remove/
  engine_sink/close`; `engine_sink` is a **synchronous** ExecutionStore vtable (no SpawnSink mirror/
  writer — patra writes synchronously, so ADR-0001 ordering holds trivially). Postgres dropped (Q6).
  Divergences in parity-notes §10. `tests/szal_sql_store.tcyr` (20, incl. a real `engine_run`
  persistence check through `engine_sink`). lint/fmt/doc clean. **First functional use of stdlib patra.**
- ✅ **bote-core vendored** `src/vendor/bote-core.cyr` (bote **2.7.5** `dist/bote-core.cyr`, 2,025
  lines) via `scripts/sync-bote.sh`, with a 1-symbol rename `compiled_compile`→`bote_compiled_compile`
  (vs szal's condition compiler; full fn/var collision scan otherwise clean). hoosh pattern (no
  `[deps.bote]` block → no recursive bloat). **Re-synced 2.7.3→2.7.5 (2026-06-13):** bote renamed its
  tool-registry ctor `registry_new`→`tool_registry_new` upstream; szal's sole caller
  (`mcp.cyr register_tools_with`) updated to match. This **dissolves Q9** — bote no longer owns the
  `registry_new` symbol, so the bote×ai-hwaccel collision that gated row 17 is gone. Full suite green
  on 2.7.5 (27 files / 1026 assertions).
- ✅ **row 24 (core) `src/mcp.cyr`** — `result_ok/ok_json/error/error_typed` (JSON `{content,isError}`
  + `_meta.error_code/retryable`), `McpErrorCode` (6; Timeout/IoError/Internal retryable),
  **`validate_path`** (the SECURITY boundary: lexical component-walk resolving `.`/`..` + CWD
  confinement to the working directory — no fs canonicalize in Cyrius; symlink resolution is the
  roadmap open Q, lexical is the 2.0.0 choice), `mcp_tool_def`/`mcp_tool_new` (Tool = (ToolDef,
  handler_fp) pair), `register_tools[_with]` over the bote-core dispatcher. Handler ABI
  `fn(args_cstr, claims) → result_cstr`. `tests/szal_mcp.tcyr` (26: result builders, error codes,
  validate_path traversal rejection `/etc/passwd` + `../../`, dispatcher registration). lint/fmt/doc
  clean. The 54-tool `all_tools()`/`szal_register_tools()` aggregator is deferred to the last tool
  file (single-pass: no forward ref).
- ✅ **row 24 (pool) `src/mcp_pool.cyr`** (2026-06-13) — `NetworkPool` = 3 majra `ratelimit_new`
  buckets (HTTP 10/s b50, DNS 100/s b200, Port 50/s b100; fixed-point ×1000, cstr-content-keyed so
  hosts get independent buckets). `network_pool_new`/`pool_check_http`/`_dns`/`_port` + lazy global
  `pool()` (Rust `NETWORK_POOL` LazyLock). **First functional use of vendored majra `ratelimit_*`.**
- ✅ **row 24 (tenant) `src/mcp_tenant.cyr`** (2026-06-13) — `TenantQuota` (rate f64 + max_flows),
  `TenantCtx` (id/display_name?/quota/allowed_tools set?), `TenantRegistry` (mutex-guarded
  `map_new_str`; RwLock→mutex per parity-notes §7). `tenant_register`/`get`/`deregister`,
  `check_tenant_quota` (unknown→permissive Ok; shared `tenant_limiter()` 100/s b500 keyed by id) +
  `check_tenant_tool_access` (allowlist membership; exact `tenant <id> is not permitted to use tool
  <tool>` msg). `tenant_ctx_to/from_json` serde (rate as JSON float via `bayan_json_v_float*`;
  allowed_tools as array). Shared `tests/szal_mcp_pool_tenant.tcyr` (32) ports all pool.rs + tenant.rs
  tests (incl. burst exhaustion, time-based refill, serde round-trip). lint/fmt/doc clean.
- ✅ **MCP tools group 1/15 `src/mcp_tools_encoding.cyr`** (2026-06-13) — `szal_uuid` (count default
  1, cap 100; 1→bare string, N→JSON array) + `szal_base64` (encode/decode; missing-input + bad-op
  Validation errors). Handlers follow the reusable pattern above (`_parse_args` Str-wrap,
  `base64_decode` `{ptr,len}`). `encoding_tools()` returns the group's 2 Tool pairs.
  `tests/szal_mcp_tools_encoding.tcyr` (19) ports all encoding_tools.rs tests + registration. One
  accepted divergence then (parity-notes §12, repaired at 2.4.0). lint/fmt/doc clean.
- ✅ **MCP tools group 2/15 `src/mcp_tools_hash.cyr`** (2026-06-13) — `szal_sha256` (string `input` or
  `file` via validate_path → IoError/PermissionDenied; `{algorithm,hash,input_bytes}`), `szal_md5`
  (required string), `szal_random_token` (default 32 / cap 256 bytes → 2× hex via `random_bytes` +
  `hex_encode`). Uses sigil `sha256_hex` + szal `md5_hex`. `tests/szal_mcp_tools_hash.tcyr` (19) ports
  all hash_tools.rs tests (known SHA-256 vector, file hashing, validation errors, token lengths) +
  registration. One accepted divergence (parity-notes §13: sha256 file read capped at 1 MiB).
  Surfaced the **sigil/`ERR_NONE` include-ordering trap** (see the pattern notes above — resolved on
  both sides at 2.1.0). lint/fmt/doc clean.
- ✅ **MCP tools group 3/15 `src/mcp_tools_system.cyr`** (2026-06-13) — `szal_system_info`
  (hostname from /etc/hostname, os/arch literals, cpus via `sched_getaffinity` popcount, uptime float
  from /proc/uptime), `szal_cwd` (`_mcp_getcwd`), `szal_env_get` (`getenv`; unset → NotFound),
  `szal_timestamp` (iso8601 + unix secs/ms). `tests/szal_mcp_tools_system.tcyr` (20) ports all
  system_tools.rs tests + registration. One accepted divergence (parity-notes §14: hardcoded
  os/arch + second-precision timestamp). lint/fmt/doc clean.
- ✅ **MCP tools group 4/15 `src/mcp_tools_json.cyr`** (2026-06-13) — `szal_json_path` (dot-path walk;
  numeric segs index arrays, others key objects; NotFound on miss), `szal_json_diff` (structural
  `_json_eq` — order-independent objects, INT≠FLOAT like serde — + both type names), `szal_json_validate`
  (`{valid,type,size_bytes}` or `{valid:false,error,position}`). `tests/szal_mcp_tools_json.tcyr` (20)
  ports all json_tools.rs tests + key-order/int-vs-float equality edges + registration. One accepted
  divergence (parity-notes §15: validate reports byte position, not line/column). lint/fmt/doc clean.
- ✅ **MCP tools group 5/15 `src/mcp_tools_template.cyr`** (2026-06-13) — `szal_template_render`
  (reuses szal's `condition.cond_render_template`), `szal_wc` (lines/words/chars/bytes of text or
  file), `szal_text_replace` (all/first via a ported `_str_replace`), `szal_text_split` (string
  delimiter → JSON array via `_split_by_str`), `szal_text_join`. `tests/szal_mcp_tools_template.tcyr`
  (25) ports all template_tools.rs tests + missing-field validations + registration. One accepted
  divergence (parity-notes §16: wc file read capped at 1 MiB). lint/fmt/doc clean.
- ✅ **MCP tools group 6/15 `src/mcp_tools_conversion.cyr`** (2026-06-13) — `szal_base_convert`
  (2/8/10/16, prefix-strip, i64), `szal_byte_format` (KB/MB/GB/TB; `fmt_float_buf` 2-decimal), 
  `szal_duration_format` (Xd Xh Xm Xs). `tests/szal_mcp_tools_conversion.tcyr` (20) ports all
  conversion_tools.rs tests + validation + registration. One accepted divergence (parity-notes §17:
  base_convert i64 not u128). lint/fmt/doc clean.
- ✅ **MCP tools group 7/15 `src/mcp_tools_math.cyr`** (2026-06-13) — `szal_math_eval`: a
  recursive-descent f64 evaluator (tokenize → add/sub → mul/div/mod → atom; unary minus, parens;
  `+ - * / %`; char-allowlist injection guard; div/mod-by-zero errors). Uses `lib/math.cyr`
  (f64_parse_ok/trunc/fract). Token helpers renamed `_mev_*` to avoid condition.cyr's `_tok_new`
  collision. `tests/szal_mcp_tools_math.tcyr` (26) ports math_tools.rs tests + precedence/parens/unary/
  mod/div-zero/unbalanced/missing. One accepted divergence (parity-notes §18: non-integer float
  formatting; `^` omitted as in Rust). lint/fmt/doc clean.
- ✅ **MCP tools group 8/15 `src/mcp_tools_state.cyr`** (2026-06-13) — `szal_state_check`
  (terminal-ness + valid transitions), `szal_state_transition` (from→to validity), `szal_state_lifecycle`
  (full FSM as an 8-element array). All three reuse szal's own `state.cyr` FSM (`state_name`/
  `state_from_name`/`state_is_terminal`/`state_valid_transition`), so state semantics are inherited
  exactly — **no parity divergence**. `tests/szal_mcp_tools_state.tcyr` (21) ports all state_tools.rs
  tests + validation + registration. lint/fmt/doc clean.
- ✅ **MCP tools group 9/15 `src/mcp_tools_step.cyr`** (2026-06-13) — `szal_step_create` (builds a
  StepDef from optional fields; depends_on UUIDs parsed via uuid_parse → invalid-UUID validation),
  `szal_step_validate` (parse + empty-name/zero-timeout checks → `valid: step '<name>' (id=<uuid>)`),
  `szal_step_inspect` (structured config + dependency list). All reuse szal's own `step.cyr` builders
  + `step_to_json`/`step_from_json` — **no parity divergence**. `tests/szal_mcp_tools_step.tcyr` (24)
  ports all step_tools.rs tests + bad-dep/missing-field + registration (step JSON built via
  step.cyr+bayan for correct escaping). lint/fmt/doc clean.
- ✅ **MCP tools group 10/15 `src/mcp_tools_flow.cyr`** (2026-06-13) — `szal_flow_create` (name/mode +
  rollback/timeout + inline steps), `szal_flow_validate` (reuses `flow_validate` → DAG cycle/missing-dep
  detection), `szal_flow_from_json` (structured summary + steps), `szal_flow_list_modes` (4 modes),
  `szal_flow_add_step`. All reuse szal's own `flow.cyr`/`step.cyr` — flow/step serde + cycle validation
  inherited exactly. `tests/szal_mcp_tools_flow.tcyr` (29) ports all flow_tools.rs tests (incl. the DAG
  cycle case) + validation + registration. One minor divergence (parity-notes §19: inline-step lenient
  deserialization, §3 family). lint/fmt/doc clean.
- ✅ **MCP tools group 11/15 `src/mcp_tools_engine.cyr`** (2026-06-13) — `szal_engine_create` (config
  echo, default concurrency 16), `szal_result_inspect` (FlowResult summary + Completed/Failed step
  counts), `szal_step_status_list` / `szal_error_list` / `szal_server_info` (static JSON). Pure
  JSON-shaping — no szal core module needed. `tests/szal_mcp_tools_engine.tcyr` (28) ports all
  engine_tools.rs tests + result counting + validation + registration. One accepted divergence
  (parity-notes §20: server version hardcoded — keep in sync with VERSION). lint/fmt/doc clean.
- ✅ **MCP tools group 12/15 `src/mcp_tools_file.cyr`** (2026-06-13) — `szal_file_read` (max_bytes cap),
  `szal_file_write` (create/append), `szal_dir_list` (recursive, depth-20/max-entries bounded),
  `szal_file_stat`, `szal_path_exists`. **EVERY op routed through validate_path** (CWD confinement);
  stat via `newfstatat` (syscall 262, x86_64-stable). `tests/szal_mcp_tools_file.tcyr` (28) ports all
  file_tools.rs tests **including the path-traversal/outside-cwd rejections** + round-trip/append/
  dir-list/stat + registration (cwd-relative paths, self-cleaning). Two divergences (parity-notes §21:
  byte-boundary read truncation; second-precision stat mtime). lint/fmt/doc clean.
- ✅ **MCP tools group 13/15 `src/mcp_tools_process.cyr`** (2026-06-13) — `szal_exec` (fork/execve, **no
  shell**, manual PATH lookup via getenv+access, stdout/stderr/exit capture; rejects `..`/`/` command
  names → PermissionDenied; cwd validate_path'd), `szal_pid` (getpid syscall 39), `szal_which`. Did NOT
  use lib/process.cyr's exec_capture (no PATH lookup / exit code / stderr) — implemented the fork/exec
  directly. `tests/szal_mcp_tools_process.tcyr` (20) ports all process_tools.rs tests **incl. the
  traversal/absolute-path rejections** + echo/false/nonexistent/which. Divergences (parity-notes §22:
  64 KiB output cap, minimal child env; the timeout was not enforced until 2.4.1). lint/fmt/doc clean.
- ✅ **MCP tools group 14/15 `src/mcp_tools_git.cyr`** (2026-06-13) — `szal_git_status` (porcelain
  modified/staged/untracked counts), `szal_git_log` (commit records, `%H|%h|…` parse), `szal_git_diff`
  (staged/stat/refs; **validate_git_ref rejects leading `-`** → PermissionDenied), `szal_git_branch`,
  `szal_git_blame` (per-author line counts; **rejects `-`-prefix + `..`**). Reuses the process module's
  `_proc_run` (no-shell `git <subcmd>`). `tests/szal_mcp_tools_git.tcyr` (26) ports all git_tools.rs
  tests against the live repo + the ref-injection/`..` rejections + registration. No new divergence
  (process exec limits §22 apply; git commands are small/fast). lint/fmt/doc clean.
- ✅ **MCP tools group 15/15 `src/mcp_tools_net.cyr`** (2026-06-13) — `szal_http` (curl via no-shell
  `_proc_run`; **`is_safe_url` SSRF guard** — metadata/localhost/0.0.0.0/RFC1918 blocked, from 2.4.0 in every
  way curl reads such an address, a name's address not looked up (parity-notes §23); http(s)-only;
  CR/LF header-injection rejected, from 2.4.0 a header name or method that is no HTTP token too;
  **`pool()` HTTP rate limit**), `szal_dns_lookup` (getent + DNS rate
  limit), `szal_port_check` (`net_connect_nb` poll-timeout TCP connect + port rate limit; 0-65535
  validation), `szal_url_encode` (percent encode/decode). **Defines `all_tools()` (all 15 groups in
  mod.rs order) + `szal_register_tools()`.** `tests/szal_mcp_tools_net.tcyr` (34, full stack) ports all
  net_tools.rs tests **incl. every SSRF rejection** + the **54-tool aggregator registration**.
  Divergences in parity-notes §23. lint/fmt/doc clean.
- ✅ **🎉 M3 MCP TOOL SURFACE COMPLETE — all 15 groups / 54 tools** (encoding, hash, system, json,
  template, conversion, math, state, step, flow, engine, file, process, git, net), aggregated by
  `all_tools()`/`szal_register_tools()`. `main()` registers all 54 at startup (`./build/szal` →
  `szal ready`). Per-group tests + the full-stack aggregator test all green.
  `mcp_tool_new(mcp_tool_def(...), &handler)` + a `<group>_tools()` accumulator; the LAST file defines
  `all_tools()`/`szal_register_tools()`. **Security checks must not regress**: the limits of
  `src/bounds.cyr` (2.4.1: every tool; [`limits.md`](../guides/limits.md)); validate_path on all
  file ops, 1 MiB read cap / 10k dir entries / depth 20; process: no shell, reject `..`/`/`, 30s
  timeout (enforced since 2.4.1); git: `validate_git_ref` rejects leading `-`, log cap 100; net: the host check of `szal_http`
  (`_net_refusal`: metadata, loopback, link-local and private addresses, however written) + the `pool()`
  rate-limit checks. Follow the handler pattern above.

- ✅ **row 8 `src/engine_result.cyr` (`FlowResult`)** — ported + wired into `main`, cross-checked
  vs `engine/result.rs`. `FlowResult {flow_name, steps vec, total_duration_ms, success,
  rolled_back}` + `completed/failed/skipped_count` + `to_json/from_json` (serde shape, no skips).
  `tests/szal_engine_result.tcyr` (27) ports `flow_result_counts` + `flow_result_serde_roundtrip`.
  Prereq landed in `step.cyr` (StepResult deserializer, see above). **Unblocks `storage.cyr`.**
- ✅ Adversarial parity-verify of the new surface (3 diverse-lens auditors + skeptic verify, oracle
  guarded read-only): serde wire-shape lens **clean**; 9 "confirmed" findings triaged to **0
  behavioral changes** — all are accepted, codebase-wide idioms (§1 u64→i64 width, §3 lenient
  serde-default deserializers). Recorded in the new **`docs/development/parity-notes.md`** (which
  also resolved 5 dangling `see parity_notes` references from M1 modules). Audit "fixes" that
  proposed editing `rust-old/` were rejected (parity = match Rust, never mutate the oracle).
- ✅ **row 9 `src/storage.cyr`** — ported + wired. `WorkflowStorage` (3-slot vtable
  {get_by_name,get_by_id,list}) + `InMemoryStorage` (insert/remove); `ExecutionRecord`
  {execution_id, flow_name, state, result `Option<FlowResult>`, started_at, finished_at} +
  serde to/from_json; `ExecutionStore` (4-slot vtable {save,get,list(filter),remove}) +
  in-memory impl. `dyn Trait` → fat-pointer vtables via `lib/trait.cyr` (`trait_obj_new`/
  `trait_call0/1`); maps are `map_new_str` (Str content keys). `tests/szal_storage.tcyr` (38)
  ports all 6 Rust storage tests + an `ExecutionRecord` round-trip. Locking deferred to the M2
  parallel rows (parity-notes §7); get/remove return the stored ptr not a deep clone (§6).
- ✅ Adversarial parity-verify of storage (3 lenses, auditors primed with the parity-notes
  accepted-idioms list, oracle read-only): **0 findings, 0 changes** — full behavioral + serde
  parity. Disposition logged in parity-notes.
- ✅ **row 10 `src/metrics.cyr`** — ported + wired. 5 fire-and-forget wrappers (`metric_run_started/
  completed/failed`, `metric_step_started/finished`) over majra's 22-slot metrics vtable; sink is
  the vtable ptr with `0 = None` (no-op guard). `MetricsSink = Option<Arc<dyn MajraMetrics>>` →
  vtable-ptr handle (AGNOS "hand the consumer the vtable" model). `tests/szal_metrics.tcyr` (13)
  mirrors the Rust none/noop tests + a dispatch proof (wrapper reaches vtable slot 136).
- ✅ **Full majra vendored** `src/vendor/majra.cyr` (majra **2.4.6**, 3,131 lines) via
  `scripts/sync-majra.sh`, with the 9-symbol szal-collision rename (`MJ_ERR_`/`MJ_STEP_`/
  `MJ_TRIGGER_` + `majra_uuid_generate`/`majra_step_result_new`). The earlier "blockers" dissolved:
  the core dist references **no** `bigint`/`tls`/`sandhi`/`patra`, so the only stdlib addition was
  `lib/thread.cyr`. Full main (all szal modules + full majra) builds `--strict` with **0 undefined
  fns, 0 duplicate-symbol warnings**. The interim metrics shim was **retired** (deleted; `metrics.cyr`
  repointed — drop-in). This unblocks the majra-heavy rows (`engine_queue_runner`,
  `engine_distributed`, M3 `stream`/`mcp_pool`). cyrius.cyml pin still reads 2.4.5 → reconcile at
  M5 (dist byte-identical). Spec/maintenance record: `docs/development/majra-vendoring.md`.
- ✅ **row 11 `src/engine_core.cyr`** — `engine/mod.rs` minus `sub_flow_handler`. The shared engine
  infra: `FlowCtx`/`ExecCtx`, `EngineConfig` (11 fields + default `max_concurrency`=16 + accessors/
  setters), `StepProgress`/`ProgressReporter`+report, `emit`/`emit_step_type_metric`/`check_condition`.
  Central ABI: every `Option<Arc<dyn Fn → BoxFuture>>` → a **(fn_ptr, ctx_ptr) callback pair** (0 =
  None; handlers synchronous — no async, port-plan §1.7). `tests/szal_engine_core.tcyr` (38) covers
  config/setters, handler_invoke, emit None-guard+dispatch, the `"default"` step-type fallback,
  check_condition (no-cond/met/not-met/parse-err), FlowCtx/ExecCtx, ProgressReporter dispatch.
  Adversarial parity-verify (3 lenses, oracle read-only): **0 findings** — field-for-field parity.
- ✅ **row 12 `src/engine_step_exec.cyr`** — `execute_step_with_handler` (retry/backoff/per-attempt
  timeout). The first module that actually **runs handlers on threads**. Timeout = worker thread +
  `chan_try_recv` deadline poll (port-plan §1.7; `async_timeout` forks → loses step side effects).
  **Q10 clarified, not a blocker:** Cyrius *does* have async (`lib/async.cyr`) + an exact-parity
  `CancellationToken` (`cancel_token_*`); the only residual is the cooperative-cancel timeout delta
  (an orphaned wedged handler runs on — inherent to OS threads; even `std::thread`/`tokio` share it),
  documented in parity-notes **§8**. Handler ABI: `Ok(json_v)` | `Err(message_Str)`. Exact error
  strings (`step timeout: …`, `retry exhausted: …`). `tests/szal_engine_step_exec.tcyr` (27) covers
  success/attempts/output, retry-then-succeed, RetryExhausted, last-error, and the real worker-thread
  timeout. Adversarial parity-verify (3 lenses): **0 findings**.
- ✅ **row 13 `src/engine_sequential.cyr`** — `run_sequential`: in-order loop; skip on cancel /
  `prior step failed` / `flow timeout exceeded` / `condition not met` (exact strings, exact check
  order), else `execute_step_with_handler`; a Failed result cascades; a condition PARSE error is
  logged-and-run (not skipped). `tests/szal_engine_sequential.tcyr` (17) covers all five paths +
  the cancel token + the Skipped result shape. **The engine now runs a sequential flow end-to-end.**
  Adversarial parity-verify (single-lens): **0 findings**.
- ✅ **row 16 `src/engine_hierarchical.cyr`** — `run_hierarchical`: recursive pre-order tree walk
  (plain recursion, no boxed futures); sequential siblings; a successful step recurses into its
  `sub_steps`; a failed step skips its whole subtree (`parent step failed`) and cascades
  (`prior step failed`) to later siblings; cancel/timeout/condition skip the step + its subtree.
  Mutually-recursive skip helpers (Cyrius allows forward/mutual fn refs — proven by the condition
  parser). `tests/szal_engine_hierarchical.tcyr` (21) covers all cascades + pre-order. Parity-verify
  **running**. **The engine now runs sequential + hierarchical flows end-to-end.**
- ✅ **row 14 `src/engine_parallel.cyr`** — `run_parallel`: real bounded thread fan-out. Each step on
  a `thread_create` worker; concurrency capped by a counting semaphore (bounded `chan` pre-filled
  with N tokens; acquire=`chan_recv`, release=`chan_send`); join in spawn order; condition pre-pass
  collects `pre_skipped` FIRST; final order = pre_skipped ++ spawned. `thread_join` returns no value
  so each worker publishes its StepResult into a per-worker slot (§8); cancel/timeout at join Skips +
  orphans (cooperative). `tests/szal_engine_parallel.tcyr` (20) covers concurrent completion (spawn
  order via id), pre-skip-first ordering, no-cascade failure, cancel, flow-timeout. Parity-verify
  **running**. **The engine now runs sequential + hierarchical + parallel flows.**
- ✅ **row 15 `src/engine_dag.cyr`** — `run_dag`: Kahn wavefront, each ready wave run as a parallel
  batch (reuses engine_parallel's `_par_worker`/semaphore/slot), `unlock_dependents` (decrement
  in-degree → ready at 0, `STEP_I64_MAX` sentinel prevents re-queue), transitive failure via a
  `failed` set, `dependency failed` skips. Ordinal-indexed i64 arenas + one id→ordinal map (CLAUDE.md
  vec-arena-over-hashmap). `tests/szal_engine_dag.tcyr` (19): linear, diamond (d runs once), transitive
  failure, condition skip, cancellation (locked steps get no result), TriggerMode::Any-runs-once.
  Parity-verify **running**. **ALL FIVE execution modes are now ported** (sequential/parallel/dag/
  hierarchical + step_exec + core).
- ✅ **row 18 `src/engine_queue_runner.cyr`** — `run_queued`: enqueue all steps at `PRIORITY_NORMAL`
  into a majra `ManagedQueue`, single worker loop dequeues → `execute_step_with_handler` →
  `mq_complete`/`mq_fail` → collect; exits when all processed or drained. **First functional use of
  the vendored majra** (`mq_*` + `queue_item_payload`). ResourcePool arg dropped (port-plan §3.2).
  `tests/szal_engine_queue_runner.tcyr` (14). Parity-verify **running**.
- ✅ **row 19 `src/engine_distributed.cyr`** — `run_distributed_dag`: multi-node coordinator over a
  majra `FleetQueue`. One worker thread per registered node (`fleet_node_queue` via `map_keys`)
  loops {`done` cancel-check → `mq_dequeue` → `execute_step_with_handler` → `mq_complete`/`mq_fail`
  → report StepResult over a result `chan`}; the coordinator submits ready steps via `fleet_submit`
  (0 → Failed `no fleet node available`), `chan_try_recv`-polls completions, `_dag_unlock`s
  dependents, and `fleet_rebalance`s per completion. **Reuses engine_dag's bookkeeping wholesale**
  (`_dag_lookup`/`_dag_unlock`/`_dag_skip` + the id→ordinal map / ordinal in_degree[]·failed[] /
  vec-of-vecs dependents). Rust's two `select!{biased}` → poll loops (parity-notes §8). Skip reasons
  exact: `dependency failed`, `condition not met`, `no fleet node available` (Failed), post-loop
  `cancelled`/`flow timeout exceeded`/`not scheduled`. Safety: result `chan` cap = total+1 ⇒
  `chan_send` never blocks ⇒ workers always reach `done` ⇒ `thread_join` can't deadlock.
  `tests/szal_engine_distributed.tcyr` (14): diamond/2-node, 13-step fan-out/3-node, dependency-
  failure (1 Failed + 2 Skipped), condition-false skip, no-nodes-all-Failed — **stable across 20
  concurrent runs**. lint/fmt/doc clean. Self-parity-checked branch-for-branch vs `distributed.rs`
  (oracle pristine); the `rejects_non_dag_mode` Rust test guards the Engine wrapper → deferred to
  row 20. **The engine now runs sequential/parallel/dag/hierarchical/queue/distributed.**
- ✅ **row 20 `src/engine_runner.cyr`** — the heart: `Engine {config, handler, rollback_handler/0,
  event_sink/0, condition_cache}` + 10 mutate-and-return builders (`engine_new` +
  `engine_with_rollback/event_sink/storage/metrics/heartbeat/queue/execution_store/progress_sink/
  step_type_metrics`). `engine_run` EXACT sequence: `flow_validate?` → flow_started → save Running
  `ExecutionRecord` → metric_run_started → heartbeat register → resolve timeout (global‖flow‖i64max)
  → **queue path OR mode dispatch** (`run_sequential`/`parallel`/`dag`/`hierarchical`) → rollback
  completed+rollbackable steps in REVERSE on failure (emit `step_rollback` each; no handler→false) →
  terminal `flow_rolled_back`/`flow_failed`/`flow_completed` + metric → build `FlowResult` → save
  final record → deregister heartbeat. Plus `engine_run_with_cancellation` (was_cancelled = signalled
  && any Skipped-"cancelled"; **never persists**) and `engine_run_distributed` (Dag-only, else
  `Err(SZAL_ERR_FLOW_INVALID)`; calls `run_distributed_dag`). Returns `Ok(FlowResult*)` or the validate
  Err. **Faithful divergences (runner.rs):** (a) the **queue path** does NOT persist a final record
  and always passes `"failed"` (never `"rolled_back"`) to flow_failed; (b) **hardware check** deferred
  to row 17 (config.hardware stays 0); (c) **heartbeat** registers/deregisters but omits the 10s
  ticker (observably identical sub-10s; "can no-op"); (d) `engine_with_event_bus` omitted — majra
  `EventBus` deferred to M3. `tests/szal_engine_runner.tcyr` (54) ports the mod.rs Engine integration
  suite: mode dispatch, retry success/exhaust, transitive DAG failure, rollback ok/fail, fail-fast,
  invalid-flow rejection, cancellation (pre/partial/uncancelled), event-sink ordering + rollback
  events, execution-store persistence + the cancel-no-persist + queue-Running-only divergences,
  distributed dispatch + non-Dag rejection — **stable across 15 runs** (incl. the concurrent
  distributed path). lint/fmt/doc clean. Self-parity-checked branch-for-branch vs runner.rs (oracle
  pristine). **The engine is now fully wired end-to-end.**
- ✅ **row 21 `src/engine_subflow.cyr`** — `sub_flow_handler(storage, inner)`: a higher-order
  StepHandler. Cyrius closures capture nothing, so it returns a `cb_new(&_sub_flow_dispatch, ctx)`
  pair over a `{storage_vt, inner_handler}` ctx. `_sub_flow_dispatch`: non-`sub_flow` steps (incl.
  step_type None) delegate to `inner`; a `sub_flow` step reads `config.flow_name`, resolves it via
  `workflow_storage_get_by_name`, runs that FlowDef on a FRESH `engine_new(engine_config_default(),
  inner)` child, and returns the child `FlowResult` as the step's json_v output (`flow_result_to_json`
  → reparse). Exact error strings (mod.rs): `sub_flow step requires config.flow_name`,
  `sub-flow '<name>' not found in storage`, `sub-flow '<name>' failed: <detail>` (child validate Err,
  detail = `szal_get_err_msg`), `sub-flow '<name>' failed: <n> step(s) failed`. ABI is the standard
  `fn(step, ctx) → Result<json_v, Str>`. `tests/szal_engine_subflow.tcyr` (14) ports
  sub_flow_execution (output FlowResult shape) + delegation + missing-flow_name + not-found. lint/fmt/
  doc clean; self-parity-checked vs mod.rs (oracle pristine). **All engine modules are ported.**
- ✅ **row 17 `src/engine_hardware.cyr`** (2026-06-13) — `engine/hardware.rs`. `HardwareContext` = the
  ai-hwaccel `CachedRegistry` handle (`hw_detect`=`cached_registry_new(300)`, `hw_with_ttl`,
  `hw_registry`=`cached_get`); `hw_check_requirements(ctx, steps)` (skip `REQ_NONE`; first
  unsatisfiable → `Err(SZAL_ERR_HW_UNAVAILABLE)` via `count_satisfying`, exact `hardware unavailable: step
  '<name>' requires <req>…` message); `hw_effective_concurrency(ctx, steps, base)` (GPU/TPU cap, floor
  1 — latent, never called by the engine); `hw_debug`; `engine_config_with_hardware` (mirrors
  `EngineConfig::with_hardware`). **Wired into `engine_runner`** at all three entry points
  (`engine_run`/`_with_cancellation`/`_distributed`) via `_engine_check_hardware` — runs after
  `flow_validate`, no-op when `config.hardware==0`, mirroring the Rust `#[cfg(feature="hardware")]`
  blocks. ai-hwaccel overlaid into the build (`lib/ai-hwaccel.cyr` + its `lib/fs`/`lib/process` deps);
  **Q9 dissolved** by the bote 2.7.5 re-sync (no more `registry_new` clash; collision scan clean).
  Two accepted divergences (parity-notes §11: flattened `min_chips`=1; `requirement_name` token).
  `tests/szal_engine_hardware.tcyr` (10) ports all five `hardware.rs` tests (accelerator-guarded like
  Rust) + szal runner-wiring (hw-pass / hw-reject / no-ctx-noop). Self-parity-checked branch-for-branch
  (oracle pristine). lint/fmt/doc clean. **M2 is now feature-complete (rows 8–21 all done).**
- ⏳ **Next: continue M3 — MCP pool/tenant + the 54 tools** (see below). No engine rows remain.

## Toolchain gotchas found during the port (for docs/cyrius-feedback.md)

- **✅ `thread_join` lost-wakeup deadlock — fixed in cyrius 6.5.8; szal's shim retired at 2.2.0.**
  `lib/thread.cyr`'s `thread_join` used to load the tid word twice (loop condition + `FUTEX_WAIT`
  expected value); a worker exiting between the loads parked its joiner forever (~1 per 2,000
  parallel `engine_run` calls). All join sites now call the fixed stdlib `thread_join`;
  `tests/szal_engine_parallel_stress.tcyr` guards it (mutation-checked at 2.2.0). Write-up:
  [`issues/archive/2026-07-29-thread-join-lost-wakeup-deadlock.md`](issues/archive/2026-07-29-thread-join-lost-wakeup-deadlock.md).
  *Diagnosing a hang without a debugger:* `ptrace_scope=1` blocks `cat /proc/<pid>/syscall`, but the
  tracee's **parent shell** may read it — `read -r line < /proc/$pid/task/$tid/syscall` in the shell
  that launched it (not a subshell, not `cat`). Field 3 is the futex op (`0x0` = `FUTEX_WAIT` without
  `FUTEX_PRIVATE_FLAG` = a join; `0x80` = mutex/chan), field 4 the expected value.
- **✅ Bit-62 enum-constant fold — fixed in cyrius 6.5.36.** cycc 6.5.31–6.5.35 folded
  `enum { K = 0x7FFFFFFFFFFFFFFF }` to -1. `STEP_I64_MAX` is an enum again, and `tests/szal_step.tcyr`
  compares it with inline literals. Write-up:
  [`issues/archive/2026-08-26-cycc-enum-bit62-sign-extension.md`](issues/archive/2026-08-26-cycc-enum-bit62-sign-extension.md).
- **Enum-constant redeclaration** — see the Toolchain section: the last declaration wins everywhere,
  at any var index. Never declare a name another szal file declares.
- **`var buf[N]` sizing:** N must be an integer literal or ONE enum constant. Through cyrius 6.6.7 an
  enum constant was only honoured below var index 1024, so whether it compiled depended on how many
  globals the preceding includes declared — the real cause of the old "full-deps `cyrius build`
  breaks `var buf[ENUM_CONST]`" note. 6.6.8 lifted that (verified at 6.6.20). szal still sizes with a
  literal and keeps the enum as the documented name (`src/error.cyr`, `src/md5.cyr`) — harmless, and
  it keeps a consumer on an older stdlib building. Per-call buffers: `alloc(N)`.
- **Two old miscompiles are gone, and their workarounds with them (2.4.0):** a Str- or cstr-returning
  helper as the sole argument of a call (CO-01; fixed in cyrius 6.3.5), and `bayan_json_v_parse` called
  inline in `main()` with several szal modules included, which read stale parser globals on 6.1.34. On
  6.7.24 a program with the encoding suite's includes does both, the parse 1,000 times, with no wrong
  answer.
- **A Result reached through a fn pointer is ONE value to the compiler.** `return fncall2(...)` or
  `return handler_invoke(...)` from a fn whose other paths `return Ok/Err` carries the payload only
  if rdx happens to survive (the pair-return check warns). Bind both halves and re-wrap
  (`src/engine_subflow.cyr` `_sub_flow_delegate`, 2.2.0). Still so on 6.7.24 for a pointer held in a
  variable; `fncallN(&known_fn, …)` is a full pair since 6.7.17.
- LSP/editor diagnostics over-approximate (false `undefined function` / `array size` errors, and
  whole-file checks of a single module); only `cyrius build` verdicts count.

### MCP tool-handler porting pattern (reusable across all `mcp_tools_*.cyr`)

- **Handler ABI:** `fn _x_handler(args, claims)`, where `args` is a **cstr** and the answer one too. From
  2.4.1 it is one line, `return _ans_call(args, &_x_run);` (`src/mcp.cyr`), and the tool is
  `fn _x_run(al, o)`: `o` is the parsed arguments, `al` the call's own memory. `_ans_call` refuses
  arguments that do not parse (ADR 0003), calls `run`, turns a refused allocation or an answer that is
  too long into the error it is, and gives the memory back. A tool without arguments uses
  `_ans_plain(&_x_run)`, and goes in the `_takes_no_args` list of `t_args_refused_everywhere`
  (`tests/szal_mcp_tools_net.tcyr`), which fails a tool that reads fields off a refused parse.
- **Allocate through `al` only**: the stdlib's `_a` forms and `_sj_*` (`src/json.cyr`). The forms without
  an allocator keep what they take on the host's heap for good, and str_builder's and vec's end the
  thread when they are refused. Answer with `_ans_ok` / `_ans_json` / `_ans_err*`, or return 0 after a
  refusal. After one, small requests are still served from a reserve, so not every call needs a check;
  a block that can be large does, and so does what goes to a library that does not check.
- **Nothing recurses with the length of its input, or loops over it twice.** Know the length of an answer
  before writing it (`_sj_len`, `_szal_text_len`). A new limit gets a name in `SzalLimits`
  (`src/bounds.cyr`), a row in `docs/guides/limits.md`, and a test on both sides of it in
  `tests/szal_tool_limits.tcyr`; a new tool gets a sweep in `tests/szal_tool_refused.tcyr`.
- **`bayan_json_v_parse` takes a `Str`, not a cstr** — wrap first (`str_from`). Passing the raw cstr
  segfaults. A tool parses a document it is given with `_szal_json_parse_a(al, text)`.
- **`base64_decode` returns a `{ptr, len}` pair**, not a cstr → `str_new(load64(p), load64(p+8))`, or 0
  for malformed input (the reason is `bayan_base64_last_error()`): test it before reading through it.
- **Outside the tools, build JSON with `_szal_json_build`, not `bayan_json_v_build`** (`src/json.cyr`,
  2.4.0): a value may hold bytes that are not UTF-8, and no JSON reader has to take those. Read an
  integer field with `_szal_json_is_int` / `_szal_json_int`: bayan's own `is_int` is 0 for a number
  past i64.
- **A cstr made from an argument ends at its first NUL byte.** Refuse the argument (`_mcp_args_nul`)
  before it reaches execve or a syscall, or what was checked is not what is used.
- **The result envelope's `content` is always a JSON array** — in tests, inspect `content[0].text`.
- **Long schema-prop cstrs** can exceed the 120-col lint — assemble them in two pieces.
- **A tool is `szal_tool_new(szal_tool_def(name, desc, props, required), &handler)`**; each group
  exposes `szal_<group>_tools()`; tests register one with `szal_register_tool_vec(szal_<group>_tools())`
  and invoke a handler with `fncall2(fp, args, 0)`.
- **Every public name is szal-prefixed** (ADR 0002). Tool-file helpers use a group prefix
  (`_math_*`, `_mev_*`, `_proc_*`), and constants a module-owned prefix (`MEV_TOK_*`) — never a bare
  name another szal file might also declare.
- **Read a JSON field with `bayan_json_v_obj_get_by_cstr(o, "key")`** (or `_by_str` for a Str key).
  The old `bayan_json_v_obj_get` is deprecated since bayan 1.5.10 and warns at every call; szal moved
  off it at 2.2.1.
- sigil needs `lib/ct.cyr` + `lib/thread_local.cyr` before it. Its `shake256` / `_keccak_*` /
  `sys_uname` undefined-function warnings are gone at cyrius 6.6.20 (sigil 3.13.10 brings its leaves).

## Build/test recipe (validated)

```
cyrius lib sync                                              # provision ./lib/ (gitignored)
cyrius build --strict --no-deps src/main.cyr build/szal      # entry build
cyrius build --strict --no-deps tests/szal_<mod>.tcyr build/test_<mod> && ./build/test_<mod>
cyrius distlib mcp                                           # regenerate dist/szal-mcp.cyr + .deps
scripts/scan-collisions.sh --check                           # cross-kind + intra-szal collisions
scripts/consumer-check.sh [../hoosh]                         # the bundle against a consumer
scripts/agnos-smoke.sh [../agnos]                            # the bundle on agnos, under QEMU (local)
```

szal has zero git deps (all three libraries vendored at `src/vendor/`), so `cyrius lib sync` +
`--no-deps` is complete; `cyrius deps` has nothing to resolve. `cyrius build` (re)writes
`cyrius.lock` — commit it when the pin changes.
**CI (`.github/workflows/ci.yml`)**: harness manifest → install the pin → verify toolchain == pin →
`cyrius lib sync` → build → collision scan → consumer bundle (regenerate + no drift + generic
consumer scan) → the bundle and `tests/agnos/*.cyr` compiled with `--agnos` → lint, `fmt --check` and `doc --check` over `src/*.cyr` → the 53 suites
(`timeout 300` each) → fuzz → benchmarks `--dry-run`; a docs job checks `VERSION` =
`cyrius.cyml` = `SZAL_VERSION`.

## Dependencies

All three pin cyrius 6.7.24, szal's pin, and szal has **zero git deps**. majra and bote-core are at their
latest release; ai-hwaccel is one behind, because 2.6.0 cannot be linked beside patra (below).

- **stdlib** — `cyrius lib sync` at the 6.7.24 snapshot (61 files, plus 9 the build pulls in;
  bayan 1.11.7, sigil 3.14.9, patra 1.17.3, sakshi 2.7.1).
- **majra 2.13.1**, **bote-core 3.9.0**, **ai-hwaccel 2.5.7** — vendored at `src/vendor/`
  **byte-for-byte** from their release tags (`scripts/sync-{majra,bote,ai-hwaccel}.sh <checkout>
  <tag>` use `git show <tag>:…` and check the dist's `# Version:` line). bote-core 3.8.6+ refuses a
  request that names a JSON key twice (`-32600`) before dispatch. szal renames nothing inside them —
  szal renames its own side (ADR 0002). bote-core 3.4+ calls sakshi without including it, so `sakshi`
  must stay in `[deps].stdlib`; 3.9.0 needs cyrius ≥ 6.7.21. Maintenance record:
  [`majra-vendoring.md`](majra-vendoring.md).
- **ai-hwaccel 2.6.0 waits on a rename there:** it defines `_hex_digit(c)`, which reads a digit, and
  patra 1.17.3 defines `_hex_digit(v)`, which writes one. `cyrius build --strict` refuses the build
  that holds both.
- **Collision status:** `scripts/scan-collisions.sh` reports ONE intersection anywhere in szal's
  build — `REQ_NONE`, shared with ai-hwaccel on purpose and allow-listed only while both values are
  0. The scanner is the authority, not the compiler: `cyrius build --strict` is silent on `fn` x data,
  `fn` x enum-constant and enum-type clashes and on equal-value duplicates (6.6.20+ does warn on a
  struct redefined with another layout, and on enum conflicts past var index 1024, and 6.7.24 refuses
  a fn that two files define; re-measured on 6.7.9, 6.7.18 and 6.7.24).
- **Known, harmless warnings in the main build (11; 20 at 2.4.0):** all of the "assigning non-pointer to typed
  pointer" family. The `large static data` one is gone at 6.7.24.

## Consumers

- **hoosh** — vendors `dist/szal-mcp.cyr` since 2.12.1 (`src/vendor/szal-mcp.cyr`, at szal 2.4.0) and
  registers the 54 MCP tools into its own dispatcher. Checked at 2.4.1 against **hoosh 3.0.3** (cyrius
  6.7.24): `scripts/consumer-check.sh ../hoosh` puts this bundle in that file's place and passes — nothing
  collides, it adds no duplicate warning, `tools/list` = 55, and hoosh has to add no stdlib leaf. A copy of
  hoosh with this bundle passes its unit suites and the `tools` and `programs` groups of its wire smoke as
  they are. Taking 2.4.1 matters to it: with 2.4.0 a formula of 3,000 parentheses ends the gateway, a call
  can take all of its memory, and a program it starts runs for as long as it likes (CHANGELOG 2.4.1).
  **On agnos** CI compiles the bundle, and `scripts/agnos-smoke.sh [../agnos]` boots it on a real agnos
  kernel under QEMU (passes on agnos 1.58.2 to 1.58.4). The path tools and `cwd` work there from 2.4.0, unless the
  host runs in `/` (parity-notes §26).
  The bundle needs cyrius ≥ 6.7.22 (`sys_getcwd`); bote-core 3.9.0 needs ≥ 6.7.21, and `sakshi`.
  Through bote 3.4.8+ the dispatcher checks each `tools/call`'s arguments against the tool's schema
  before szal's handler sees them. A consumer should take bote-core ≥ 3.8.6, which refuses a repeated
  key before dispatch; through 3.8.5 bote read the first of two and handed the handler both, which szal
  2.3.1+ refuses (ADR 0003, parity-notes §25).
- daimon, sutra, samay — planned; `dist/szal-mcp.cyr` is the shape a tool-only consumer takes, the
  full `dist/szal.cyr` is M5 (roadmap).

## Next — ▶ START HERE (handoff)

**Where it stands (2.4.1):** M1 ✅, M2 ✅, M3 ✅ — 43 ported modules, `src/json.cyr` and `src/bounds.cyr`, the six
execution modes, the 54-tool MCP surface, and the MCP bundle on agnos as well as Linux; 53 test files /
3,685 assertions, 5 fuzz harnesses, 15 benchmarks, all green on cyrius 6.7.24; the agnos smoke green
on agnos 1.58.4; `rust-old/` untouched. Two open issues.
[`issues/2026-12-25-szal-http-asks-a-private-address-behind-a-name.md`](issues/2026-12-25-szal-http-asks-a-private-address-behind-a-name.md)
waits on a decision: whether `szal_http` looks a name up, and refuses a host's own services by name with it.
The other is information only:
[`issues/2026-10-05-cyrius-6616-channels-block-on-macos-and-windows.md`](issues/2026-10-05-cyrius-6616-channels-block-on-macos-and-windows.md)
— it closes once the stream / parallel suites run on arm64 macOS and Windows; at 2.4.1 those suites
still do not compile for `--win`, because the vendored majra 2.13.1 calls futex there. (hoosh's report
of what an exec child inherits was fixed at 2.4.0 and is archived.) Release history is CHANGELOG.md;
this section is only what to do next.

1. **M4 — verification** (roadmap): port the remaining Rust assertions across the split suites;
   `cyrius audit` + `cyrius capacity --check`; `docs/benchmarks-rust-v-cyrius.md` (the prerequisite
   for retiring `rust-old/`).
2. **M5 — distribution:** the full `dist/szal.cyr` / `dist/szal-core.cyr`. Their engine modules name
   majra's and ai-hwaccel's enum constants, which `cyrius distlib`'s standalone compile check refuses
   while those libraries are vendored rather than declared — decide that before adding `[lib]`.
3. **Open parity item:** parity-notes §9 (ProgressHub blocks instead of dropping the oldest) could
   be retired with the stdlib's `chan_try_send` (`-2` when full) or majra's `PUBSUB_LAG_*` — a
   behavioural change for its own release.
4. **Next pin move:** szal is on cyrius 6.7.24. For the next one, the same procedure as 2.4.0
   (majra-vendoring.md §16): re-provision `lib/` from empty, read cyrius's ecosystem-migration notes
   from 6.8.0 on, re-check what bote-core needs from a consumer, take ai-hwaccel's latest once its
   `_hex_digit` is renamed, and re-measure parity-notes §25 if bayan's JSON parser changes again.
5. **A choice the stdlib no longer makes for szal** (a change of behaviour, so for a release of its own):
   sub-second timestamps (parity-notes §4; `rfc3339_fmt` since cyrius 6.7.22).
6. **Open perf finding:** `engine_sequential_10` costs ~11.5 ms vs ~116 µs without a timeout — the
   `sleep_ms(1)` poll in `_run_attempt` (`engine_step_exec.cyr`) dominates per-step cost.

See [`roadmap.md`](roadmap.md), [`port-plan.md`](port-plan.md) (per-module spec),
[`parity-notes.md`](parity-notes.md) (accepted divergences + audit log), and
[`majra-vendoring.md`](majra-vendoring.md) (vendoring record).
