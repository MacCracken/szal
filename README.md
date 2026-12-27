# Szál

> Szál (Hungarian: thread) — a workflow engine, written in [Cyrius](https://github.com/MacCracken/cyrius)

[![CI](https://github.com/MacCracken/szal/actions/workflows/ci.yml/badge.svg)](https://github.com/MacCracken/szal/actions/workflows/ci.yml)
[![License: GPL-3.0-only](https://img.shields.io/badge/license-GPL--3.0--only-blue.svg)](LICENSE)

Define steps, wire them into flows with branching, retry, and rollback — then execute sequentially, in parallel, or as a
DAG. Part of the [AGNOS](https://github.com/MacCracken) ecosystem.

szal was a Rust crate through 1.2.0. From 2.0.0 it is a port of that crate to Cyrius: the Rust source is kept unchanged
at `rust-old/` (git tag `1.2.0`), and the known differences in behaviour are written down in
[`docs/development/parity-notes.md`](docs/development/parity-notes.md).

## What a consumer takes

**`dist/szal-mcp.cyr`** — szal's 54 MCP tools (files, processes, git, HTTP, JSON, hashing, text, steps and flows) for a
program that already has a [bote](https://github.com/MacCracken/bote) dispatcher. Its header lists what must be included
before it. One call registers them all:

```
szal_register_into(dispatcher);    # 0 on success
```

The tools act on the host. A file's path must stay in the working directory (but a symlink inside it is followed,
wherever it leads, for reading and for writing: parity-notes §27), programs run without a shell and get none of the host's descriptors, and `szal_http` refuses a URL whose host is
a loopback, link-local, private or cloud-metadata address (but a name is not looked up, so one that leads to such
an address is asked: parity-notes §23).

No single call ends its host, fills its memory or holds it up without end: an answer has 16 MiB at most, a call works in
512 MiB at most and gives them back, a flow has 10,000 steps at most, and `szal_exec` ends its program at `timeout_ms`,
30 seconds unless it is given and ten minutes at most. What is past a limit is an error of the tool.
[`docs/guides/limits.md`](docs/guides/limits.md) has every limit with its name and its error.

The bundle builds for Linux and for AGNOS (`cyrius build --agnos`).
[hoosh](https://github.com/MacCracken/hoosh) vendors it.

The engine has no bundle of its own yet
([roadmap](docs/development/roadmap.md), M5); `src/main.cyr` shows the modules it needs, in order.

## A flow

`szal_core.tcyr` and `szal_engine_runner.tcyr` in `tests/` hold more of these.

```
fn run_step(step, ctx) {
    var name: Str = step_name(step);
    println(name);
    return Ok(bayan_json_v_str_new(str_from("done")));
}

fn release() {
    var build = step_new(str_from("build"));
    var unit = step_new(str_from("unit-test"));
    var integ = step_new(str_from("integ-test"));
    var deploy = step_with_rollback(step_new(str_from("deploy")));
    step_with_retries(unit, 2, 1000);
    step_depends_on_add(unit, step_id_hi(build), step_id_lo(build));
    step_depends_on_add(integ, step_id_hi(build), step_id_lo(build));
    step_depends_on_add(deploy, step_id_hi(unit), step_id_lo(unit));
    step_depends_on_add(deploy, step_id_hi(integ), step_id_lo(integ));

    var flow = flow_new(str_from("ci-cd"), FLOW_DAG);
    flow_add_step(flow, build);
    flow_add_step(flow, unit);
    flow_add_step(flow, integ);
    flow_add_step(flow, deploy);

    # engine_run validates the flow first: a cycle or an unknown dependency is an Err.
    var r_t, r_v = engine_run(engine_new(engine_config_default(), cb_new(&run_step, 0)), flow);
    if (is_ok(r_t) == 0) { return 1; }
    if (flow_result_success(result_unwrap(r_t, r_v)) == 0) { return 1; }
    return 0;
}
```

## Execution modes

| Mode | Description |
|------|-------------|
| `FLOW_SEQUENTIAL` | Steps run one after another |
| `FLOW_PARALLEL` | Steps run concurrently (no dependencies) |
| `FLOW_DAG` | Dependency graph with cycle detection |
| `FLOW_HIERARCHICAL` | A manager step delegates to its sub-steps |

A flow can also run through a majra work queue (`engine_with_queue`), and a DAG across the workers of a fleet
(`engine_run_distributed`).

## Modules

| Module | Description |
|--------|-------------|
| `step` | Atomic workflow steps — timeout, retry, rollback, DAG dependencies |
| `flow` | Flow composition — sequential, parallel, DAG, hierarchical; versioned |
| `engine_*` | The engine: one module for each way to run a flow, hardware checks, sub-flows, results |
| `state` | Workflow state machine with validated transitions |
| `condition` | Condition DSL evaluator with compiled-AST caching |
| `migration` | Flow versioning and schema migration across definition versions |
| `storage` | `WorkflowStorage` + in-memory `ExecutionStore` |
| `sql_store` | Durable `ExecutionStore` over patra |
| `stream` | Stream step progress to SSE clients via a broadcast hub |
| `bus`, `metrics` | Workflow events, and majra's metrics hooks |
| `mcp`, `mcp_tools_*` | The MCP tools, their argument checks, rate limits and tenants |
| `bounds` | What one tool call may take, and the memory it works in |

## Build and test

```sh
cyrius lib sync                                              # the pinned stdlib, into lib/
cyrius build --strict --no-deps src/main.cyr build/szal
./build/szal                                                 # prints "szal ready"
cyrius build --strict --no-deps tests/szal_flow.tcyr build/szal_flow && ./build/szal_flow
```

The toolchain version is the `cyrius` field in `cyrius.cyml`. The full recipe, the current counts and the state of the
port are in [`docs/development/state.md`](docs/development/state.md); what comes next is in
[`docs/development/roadmap.md`](docs/development/roadmap.md).

## License

GPL-3.0-only — version 3 of the License only. See [LICENSE](LICENSE). (The Rust crate through 1.2.0 was AGPL-3.0-only.)
