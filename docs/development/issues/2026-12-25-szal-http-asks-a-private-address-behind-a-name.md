# `szal_http` asks a private address when a name leads to it

**Status:** 🟡 open — the check reads the host in the URL and does not look a name up.
**Severity:** medium where the caller of the tools is not trusted with the host's network; none otherwise.
**Seen on:** szal 2.4.0 and 2.3.3 (2026-12-25), cyrius 6.7.24 and 6.7.18, curl 8.24, Linux x86_64. Rust's szal
lets the same URL through (`is_safe_url` of `rust-old/src/mcp/tools/net_tools.rs`, compiled from a copy).
**At szal 2.4.1 (2026-12-27):** unchanged. The release limits what a call may take; which addresses a host lets it
ask is still the maintainer's decision.

## What happens

`szal_http` refuses a URL whose host is a loopback, link-local or private address, in every way curl reads one
(parity-notes §23). A host that is a name is refused only when the name itself says where it leads: `localhost`,
`*.localhost`, the two cloud-metadata names, and names that begin like a private address (`10.example.com`).

`localtest.me` is a public name whose address is 127.0.0.1. With a server on port 38471 of the machine,

```
szal_http {"url": "http://localtest.me:38471/i.txt"}
```

answers with that server's file. Anyone who controls a DNS zone can make such a name, for a metadata service too.

## What a repair takes

1. Look the name up (`getent ahosts`, as `szal_dns_lookup` does) and put every address through the check that
   an address in the URL gets (`_net_host_kind`).
2. Give curl the address that was checked (`--resolve <host>:<port>:<address>`). Without that, curl looks the
   name up again and may get another answer.

It was not done at 2.4.0 because it is more than a repair: a host that asks its own services by name
(`http://ollama:11434/`, a name in `/etc/hosts` or in a company's DNS) would be refused from then on. Whether
szal refuses those, or a consumer says which it allows, is the maintainer's decision.

**Closing condition:** a name that leads to an address of the refused ranges is refused, or allowed by a
setting that says so, and a test covers it.
