# Changelog

All notable changes to this library. Versions follow [Semantic Versioning](https://semver.org): the [public API](docs/ARCHITECTURE.md#public-api) changes only in a major version.

## [1.0.0] - 2026-12-15

First release.

### Added
- `RemoteLogger_init(config)` starts one background Task that batches entries and POSTs them to a log server (protocol v1, see [Protocol](docs/PROTOCOL.md)). The eight configuration keys: `enabled`, `endpoint`, `level`, `batchSize`, `flushIntervalMs`, `maxQueue`, `headers`, `sessionTags`.
- `RemoteLogger(tag)` returns a logger for one component, with `error`, `warn`, `info`, `debug`, `trace` and `write`. With the logger off, a call costs about 2–3 µs and nothing is created.
- `RemoteLogger_flush()` sends every queued entry now, for an Instant Resume `customSuspend` handler and for exit.
- Delivery: retry with backoff, a bounded queue that drops the oldest entries, and a `dropped` count sent with the next batch, including entries a logger had to drop before the Task was ready. `error` entries are sent at once.
- Requests stay under 256 KiB: a batch is split at entry boundaries, and an entry too large for one request loses its data and is marked `truncated`.
- Installs by copy, `ropm`, git submodule, or inside a component library. Adapter recipes for four kinds of existing host logger.
- `server/LogLocalServer.py`, a receiver on the Python standard library that prints entries and writes one file per session. The first line of each file names the channel (id, title, version, build), the device, the tags and the sender address, so logs from several channels and devices at once stay apart.
- In the repository, not in the npm package: the receiver above, and `sample-bench/`, which measures what one log call costs; results for a low-end and a mid-range device are in [Architecture: measured cost](docs/ARCHITECTURE.md#measured-cost). Also `sample-soak/`, for long-run tests; an hour with a 15-minute server outage is in [Architecture: long run](docs/ARCHITECTURE.md#long-run).

[1.0.0]: https://github.com/diego59x/roku-remote-logger-beta-channel/releases/tag/v1.0.0
