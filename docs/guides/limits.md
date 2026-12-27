# What one tool call may take

A host such as hoosh serves szal's 54 MCP tools in its own process, one call at a time, on a heap that never gives
memory back. So no single call may end that process, fill its memory or hold it up without end (szal 2.4.1).

A call past a limit is an ordinary error of the tool: `"isError": true`, with the text below and an `error_code`. The
code of every limit is `validation`, which is not to be tried again, except where the table says otherwise. A call
within the limits answers as it did without them.

## The limits

They stand in one place, the enum `SzalLimits` in [`src/bounds.cyr`](../../src/bounds.cyr).

| Limit | Name | What is past it | The error's text |
|---|---|---|---|
| 16,777,216 bytes (16 MiB) of answer | `SZAL_MAX_ANSWER` | any tool whose answer, the whole JSON text it returns, would be longer. No more than that is written: its length is counted first, or, for `szal_template_render`, while the template is filled in. | `the answer would be longer than 16777216 bytes` |
| 536,870,912 bytes (512 MiB) of memory | `SZAL_MAX_CALL_MEMORY` | any tool that needs more to work in | `the call would need more than 536870912 bytes of memory` |
| 256 levels | `SZAL_MAX_NESTING` | `szal_math_eval`: more parentheses open at once. A step's `condition`: more `(` and `!` | `expression is nested deeper than 256 levels` |
| 10,000 steps | `SZAL_MAX_FLOW_STEPS` | the flow and step tools: more steps in the JSON they are given, sub-steps counted, and in the flow that `szal_flow_add_step` would answer with | `more than 10000 steps, sub-steps included` |
| 600,000 ms (10 minutes) | `SZAL_MAX_TIMEOUT_MS` | `szal_exec`, `szal_port_check`: a larger `timeout_ms` | `timeout_ms must be at most 600000` |
| 600 s (10 minutes) | `SZAL_MAX_TIMEOUT_SECS` | `szal_http`: a larger `timeout_secs`. 0, which is "no limit" to curl, counts as 600 | `timeout_secs must be at most 600` |
| 120,000 ms (2 minutes) | `SZAL_HELPER_TIMEOUT_MS` | a program that a tool starts for itself and that takes longer: `git`, `which`, `getent` | `git timed out after 120000ms`; the code is `timeout` |

Memory that the system refuses is an error too, `out of memory` with the code `internal`, at whatever point of the call
that happens.

JSON nests 128 levels at most, in arguments and in the documents a tool is given: that limit is the stdlib's parser's,
and its error is `invalid JSON`, or `nesting too deep` where the tool names the reason.

Other limits are older and belong to one tool. They shorten its answer and are no error: 100 UUIDs, 256 random bytes,
100 commits, 10,000 directory entries on 20 levels, the first 1 MiB of a file for `szal_sha256` and `szal_wc` (and for
`szal_file_read`, unless `max_bytes` says more), and 64 KiB for each stream of a program.

## Time

`szal_exec` runs a program for `timeout_ms`, 30,000 when none is given. When that has passed, the program is killed, and
so is every process it started: its process group, and on Linux whatever descends from it in `/proc`, also in a session of
its own. The answer is an error with the code `timeout`, and has what was written until then:

```json
{
  "exit_code": -1,
  "stdout": "begun\n",
  "stderr": "",
  "success": false,
  "error": "command timed out after 200ms"
}
```

Two kinds of process are out of reach: a daemon that has left the program's tree (its parent has ended, and it has a
session of its own), and one that the host's user may not signal.

`szal_port_check` waits 3,000 ms for a connection and `szal_http` 30 s for the whole exchange unless they are told
otherwise.

A tool that takes a file looks at the path before it opens it, and opens regular files only. A named pipe or a device,
where it could wait for ever, is `failed to read <path>` or `failed to write <path>`, and a program that waits at the
other end of the pipe goes on waiting. (A pipe that takes a file's place between the look and the open is opened without
waiting, and closed again.)

## Memory

A call works in memory of its own and gives it back when it ends. What stays on the host's heap is the answer: about as
many bytes as it has, and nothing for the arguments, the documents parsed, the files read or the programs run. Two things
stay beside it, a few dozen bytes each: a time as text (`szal_timestamp`, `szal_file_stat`), and the reason why a program
did not start. The rate limiters of `szal_http`, `szal_dns_lookup` and `szal_port_check` keep a record of about 100 bytes
for every host they have seen, with 253 bytes of its name at most.

This does not cover what the host itself keeps of a request and its answer. bote, which hands a request to szal and wraps
the answer, works on the host's heap: bote-core 3.9.0 keeps about three bytes for each byte of a request.

## For a tool of your own

`szal_result_ok`, `szal_result_ok_json`, `szal_result_error` and `szal_result_error_typed` hold to the length of an answer
as well, and take a text of 0, a refused one, for "out of memory". They return a `Str` and never 0.
