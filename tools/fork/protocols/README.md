# Protocol suites on stackful tasks

`../suites.sh` runs Blood's own suites of `pkg/tls`, `pkg/http` (h1, h2, the reactors) and `std/ws` beside std's, against the same
lists `../failing-on-*.txt`. The suites are not edited: on schedulers the empty loops in which a test waits for a gate give way, in the
workspace's copies only.

| File | Does |
|---|---|
| `packages.sh <workspace> [threads\|fibers]` | copies the packages into the workspace, without `pkg/http/h3` (it needs a C library). `suites.sh` calls it |
| `yield-in-gates.awk` | the edit to those loops |
| `gateway.sh <blood> <workspace>` | builds `examples/llm-gateway` and runs its self-test with 1,024 streams, three times on each layer. Not part of `suites.sh` |
