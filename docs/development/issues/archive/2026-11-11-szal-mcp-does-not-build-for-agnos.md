# `dist/szal-mcp.cyr` does not build for AGNOS — `szal_exec` uses Linux process calls (consumer report: hoosh)

> ## 📦 CLOSED — archived 2026-11-11 at szal 2.3.3 (szal's side; hoosh drops its guards when it vendors 2.3.3)
>
> **Fixed as suggestion 1:** all 54 tools stay on both targets. `szal_exec` has an agnos path under
> `#ifdef CYRIUS_TARGET_AGNOS` (`src/mcp_tools_process.cyr`); the Linux fork / dup2 / execve path is
> unchanged and `#ifndef`'d out there. On agnos the child is started from disk with a real argv
> (`sys_spawn_argv`, `SPAWN_F_CLEANFD`). Its fd 1 and 2 are redirected onto two pipes
> (`sys_exec_redirect` + `_add`). Both pipes are read without blocking, in turn, to EOF (an agnos pipe
> holds 4080 B, so reading one to EOF first deadlocks on a child that fills the other). Then
> `WAIT_BLOCK` reaps it. PATH lookup uses a stat in place of `access` (agnos's always answers -1), with
> `/bin` when PATH is unset (agnos's default environment holds only HOME and PWD). A kernel refusal
> (`-SPAWN_E_*`) is a tool error that says why.
>
> **The re-check the note asked for turned up more:** no other group failed to compile, but the bundle
> made raw **Linux** syscalls that are other calls on agnos. `szal_pid`'s `syscall(39)` was agnos's
> framebuffer `blit#39`; `_mcp_getcwd`'s `syscall(79)` was `blk_info#79`; `_proc_try`'s `syscall(21)`
> was `epoll_wait#21`; `_fs_stat`'s `#262` and `_sys_cpu_count`'s `#204` are no agnos calls. Each now
> goes through the stdlib's per-target name, which is the same number on Linux x86_64: `sys_getpid`,
> `SYS_GETCWD`, `sys_access`, `sys_chdir`, `sys_fstatat(AT_FDCWD, …)`. Where agnos has no equivalent
> in the cyrius 6.7.18 peer, szal declines. `szal_which` looks the name up itself (agnos ships no
> `which`). `szal_system_info` says `"os": "agnos"` with `cpus` 0. Every tool that takes a path is
> refused, because the peer has no getcwd (agnos 1.57.18 added `getcwd#113`; the 6.7.18 stdlib does
> not wrap it). szal will not guess a root to confine to. A `cwd` / git `path` is refused too, never
> run in another directory. parity-notes §26.
>
> **Verified:** `cyrius build --agnos` of the repro below succeeds (the same 16 warnings as the host
> build, none undefined). CI now compiles `tests/szal_consumer_bundle.tcyr` and the two agnos programs
> with `--agnos`. `scripts/agnos-smoke.sh` (new) boots `tests/agnos/szal_agnos.cyr` as `/bin/agnsh`
> on a plain **agnos 1.57.19** kernel under QEMU (KVM). It passes 27 gates: 22 checks through bote's
> codec (exit code, argv with a space and an empty argument, stdout and stderr, 9,000 B on each pipe,
> not found, path refused, `cwd` refused, 17 argv entries refused and the next spawn clean, `which`,
> `pid`, `system_info`, and the path tools refused), plus `SZX-DONE fail=0`, `SZX-EXIT 0`, kybernet
> seeing it exit, and no fault. Mutation-checked: reading stderr only after stdout hangs the 9,000 B
> check. On Linux every suite passes unchanged (47 / 1,566).
>
> **Left for hoosh:** drop `#ifndef CYRIUS_TARGET_AGNOS` around the include and the `mcp_szal_built()`
> guards once it vendors szal 2.3.3's `dist/szal-mcp.cyr`. Until cyrius wraps `getcwd#113`, these
> answer a tool error on agnos: the file tools, `szal_sha256` / word count given a file, `szal_cwd`,
> `szal_exec` with a `cwd` and the git tools with a `path`. What is below is the note as filed.


**Status:** 🔴 open. Filed by hoosh 2.12.1 (2026-11-11), the bundle's first consumer.
**Severity:** high for any consumer that builds for AGNOS. The whole bundle fails to compile there, not only the
process group, so a consumer must leave all 54 tools out of its AGNOS build. hoosh serves on AGNOS since 2.10.1
(the `agnos/scripts/smoke/spine-turn-smoke.sh` turn runs through it).
**Checked against:** szal **2.3.2** (`dist/szal-mcp.cyr`, `# Version: 2.3.2`), cyrius **6.7.18**, bote-core
**3.8.15**, majra **2.13.0**, on Linux x86_64. `cyrius build --agnos`, the toolchain's own AGNOS target.

## What happens

The bundle compiles and runs on Linux x86_64 (54 tools) and does not compile for `--agnos`:

```
error:src/vendor/szal-mcp.cyr:6579: 'sys_waitpid' expects 1 argument, got 3
warning: undefined function 'sys_dup2'
warning: undefined function 'sys_execve'
warning: undefined function 'sys_dup2' (reachable call site)
warning: undefined function 'sys_execve' (reachable call site)
error: refusing to emit binary with 2 reachable undefined function(s) (pass --allow-undef to downgrade)
```

## Reproduce

A consumer with nothing but szal's documented requirements: the stdlib leaves, bote-core, majra, then the
bundle. Run it from a checkout whose `lib/` holds the 6.7.18 stdlib, with bote-core and majra beside the bundle:

```cyrius
include "lib/string.cyr"
include "lib/alloc.cyr"
include "lib/vec.cyr"
include "lib/str.cyr"
include "lib/io.cyr"
include "lib/hashmap.cyr"
include "lib/bayan.cyr"
include "lib/sakshi.cyr"
include "src/vendor/bote-core.cyr"
include "src/vendor/majra.cyr"
include "src/vendor/szal-mcp.cyr"
fn main() {
    alloc_init();
    var t = szal_all_tools();
    return vec_len(t) - 54;
}
var r = main();
sys_exit(r);
```

- `cyrius build repro.cyr build/r && ./build/r` → builds, exits 0 (54 tools).
- `cyrius build --agnos repro.cyr build/r` → the errors above.

## Why

All three come from `szal_exec`'s child setup in `src/mcp_tools_process.cyr`, which is the Linux shape:
- `sys_pipe` ×2 (:142-143);
- `sys_fork` (:149);
- `sys_dup2` onto 1 and 2 (:154-155);
- `sys_execve` (:159);
- `sys_waitpid(pid, stbuf, 0)` (:173).

AGNOS's syscall layer (`lib/syscalls_x86_64_agnos.cyr` at 6.7.18) has no `dup2` and no `execve`, and its waitpid is
`sys_waitpid(pid)`, one argument. It starts programs differently:
- `sys_spawn_argv(blob, len, env, envlen, flags)` and `sys_spawn_path_env`;
- `sys_exec_redirect(src_fd, dst_fd)` / `sys_exec_redirect_add` / `sys_exec_redirect_clear` for the child's
  descriptors;
- `sys_waitpid(pid)` / `sys_waitpid_block(pid)`.

It does have `sys_fork` and a pipe, which is why only these three names fail.

Nothing else in the bundle failed for `--agnos` (the file, net, git and system groups compile). That is from one
build, after the first error, so re-check once `szal_exec` is fixed.

## What hoosh does meanwhile

hoosh 2.12.1 vendors the bundle at `src/vendor/szal-mcp.cyr` and leaves it out of the AGNOS build:
- `#ifndef CYRIUS_TARGET_AGNOS` around the include in `src/main.cyr`;
- `mcp_szal_built()` and target guards in `src/lib/mcp.cyr`.

On AGNOS it serves `bote_echo` alone, and logs that `[mcp] tools` is ignored there. It will drop the guards when a
szal release builds for AGNOS.

## Suggested fix (szal's call)

Either of these would let the bundle compile for AGNOS:
1. **`szal_exec` on AGNOS through its spawn API.** Use `sys_spawn_argv` with the argv blob, `sys_exec_redirect` for
   stdout and stderr onto the pipes, then `sys_waitpid_block(pid)` for the status, under `#ifdef CYRIUS_TARGET_AGNOS`.
   The Linux path stays as it is. This keeps the 54 tools on both targets.
2. **Or `szal_exec` answers "not supported on this target" on AGNOS**, an `isError` result under
   `#ifdef CYRIUS_TARGET_AGNOS`, so the bundle compiles and the other 53 tools work. `szal_which` / `szal_pid` may
   need the same check.

Either way, a CI lane that builds `dist/szal-mcp.cyr` with `--agnos` (the repro above, or `tests/szal_consumer_bundle.tcyr`
compiled for the target) would keep it building. `scripts/consumer-check.sh` builds for the host only today.

## Closes when

`cyrius build --agnos` of the repro above succeeds on a szal release, and hoosh drops its AGNOS guards around the
bundle.
