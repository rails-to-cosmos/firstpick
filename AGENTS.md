# Firstpick

Keep the core independent of completion frontends and candidate sources.
Put frontend-specific behavior in integration tests.
Keep asynchronous producers outside the minibuffer's synchronous work.

## Performance review

Before changing a hot path, record the starting revision and affected workloads.
For each change, run `make test check` and inspect the benchmark output.
When a change affects runtime work, compare `make bench BASE=REV` and
`make bench` with the same driver, Emacs executable and fixture sizes.
Repeat noisy measurements on an idle host. Record candidate counts, ordering,
latency and garbage collection in the review. Resolve unexplained regressions
before release. Update a work contract only when its intended behavior changes.

See [the development guide](docs/guide.org#development) and [roadmap](docs/roadmap.org).
