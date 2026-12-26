# A program run by `szal_exec` inherits every open descriptor of its host, and its signal mask

> ## CLOSED — archived 2026-12-24 at szal 2.4.0 (szal's side; hoosh has it when it vendors 2.4.0)
>
> Everything asked for is in the child now (`_proc_child`, `src/mcp_tools_process.cyr`), between fork
> and execve:
>
> - **Descriptors.** 1 and 2 are the capture pipes, 0 is `/dev/null`, and every other one is closed:
>   `close_range`, or a walk over `/proc/self/fd` where the kernel has none, or a counted loop up to
>   the descriptor limit where `/proc` is not mounted. The walk and the loop are tested too, by calling
>   them. The one descriptor left until execve is close-on-exec: the child tells szal on it that it
>   could not start, and why.
> - **Signals.** No signal is blocked, and SIGPIPE has its default action. Any other signal the host
>   ignores stays ignored, as `nohup` needs SIGHUP to.
>
> `szal_which`, the git tools, `szal_http` and `szal_dns_lookup` start their programs through the same
> function.
>
> **On agnos** the kernel already kept the child from the host's descriptors (`SPAWN_F_CLEANFD`), but
> its fd 0 was the host's keyboard. It is a pipe at its end now. A program that agnos spawns starts with
> no signal blocked (from reading the kernel, which clears the mask of a new process; not measured).
>
> **Reproduced first** on 2.3.3, with a host that holds a file, a socket pair and a descriptor past
> 200, blocks SIGHUP, SIGINT and SIGTERM, and ignores SIGPIPE: the program had all four descriptors
> open, read the host's stdin, and had the host's mask and its ignored SIGPIPE. `t_child_stdin`,
> `t_child_descriptors` and `t_child_signals` in `tests/szal_mcp_tools_process.tcyr` are that host;
> they fail on 2.3.3's code.
>
> **The same function had more wrong with it,** repaired in the same release (CHANGELOG 2.4.0): a
> program that wrote more than a pipe holds to stderr hung the host for good, one that a signal ended
> was reported as a success, a `cwd` that could not be entered was ignored and the program ran in the
> host's own directory, and an argument with a NUL byte was cut there after it had been checked.
>
> What is below is the note as filed.

**Filed:** 2026-12-23
**Reporter:** hoosh 2.15.5, which hosts the tools over MCP
**Severity:** medium for a server that hosts the tools. None for a command-line program.
**Where:** `_proc_run_posix`, `src/mcp_tools_process.cyr`: the child, from `sys_fork` (`:212`) to `sys_execve` (`:222`)
**Version checked:** szál 2.3.3 (`ac67858`). hoosh's vendored bundle has the same function.
**Status:** CLOSED at szál 2.4.0.

Between fork and exec the child points descriptors 1 and 2 at its pipes and closes those. Everything else stays open in it.

## Descriptors

In a server the child holds the listener, and every client's and provider's socket. Seen in hoosh with `szal_exec sleep 6`:

- another client's stream was sent its `[DONE]` at 1.0 s and its end of file at 6.4 s, because the child still held the socket;
- after the gateway was killed, a new one could not bind its port until the program had ended.

The program can also read and write those sockets, if it looks for them. And it has its host's standard input.

hoosh 2.15.5 marks its own sockets close-on-exec, but a socket that a library opens has a moment between `socket` and `fcntl` in which another
thread may fork. The child is the one place without a race.

**Asked:** in the child, before `sys_execve`, close every descriptor above 2: `close_range(3, ~0, 0)` on Linux 5.9 and later, else a loop up to the
descriptor limit or over `/proc/self/fd`. And open `/dev/null` as descriptor 0.

## Signals

The child also keeps its host's signal mask and its ignored signals. hoosh blocks SIGHUP, SIGINT and SIGTERM in every thread, to read them from a
`signalfd`, and ignores SIGPIPE. A program started by `szal_exec` in it therefore cannot be stopped with SIGTERM, and a pipeline in it does not end when
its reader does.

**Asked:** before `sys_execve`, unblock all signals and set SIGPIPE back to its default. POSIX's `posix_spawn` has `POSIX_SPAWN_SETSIGMASK` and
`POSIX_SPAWN_SETSIGDEF` for the same reason.
