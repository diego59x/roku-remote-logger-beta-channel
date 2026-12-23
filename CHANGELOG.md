# Changelog

All notable changes to this library. Versions follow [Semantic Versioning](https://semver.org): the [public API](docs/ARCHITECTURE.md#public-api) changes only in a major version.

## [1.1.3] - 2026-12-23

### Fixed
- `redactKeys` sent a quoted secret that itself starts with the same quote and a space, as in `'password=' abc'`. This came with 1.1.2.

## [1.1.2] - 2026-12-23

### Fixed
- `redactKeys` masked the rest of the text after an empty quoted header: in `-H 'x-api-key: ' -d '{...}'` the body was lost. The empty value is now left alone and the text after it is kept.
- `redactKeys` sent the end of an unquoted secret that has a backslash right before a `|` or an `&name=`.

## [1.1.1] - 2026-12-23

### Fixed
- `redactKeys` sent part of a secret when the value held a quote. In `key=value` and `key: value` text the mask stopped at the quote, so `password=ab'cd` arrived as `password=***'cd`. Update if you use `redactKeys` with 1.1.0.
- `redactKeys` did not mask a JSON text value that ends in a backslash or whose text is cut off before the closing quote.

## [1.1.0] - 2026-12-23

### Added
- `redactKeys` and `redactPatterns` in the `RemoteLogger_init` configuration mask secrets before an entry leaves the device: by key name, in data and in text, and by regular expression. Both are off by default. The masking runs on the logger's own thread, so it costs the calling thread nothing. See [Integration: mask secrets](docs/INTEGRATION.md#mask-secrets).

### Documentation
- What a disabled logger costs in a Task: `RemoteLogger(tag)` reads `m.global`, which waits for the render thread. A build that never turns the logger on should skip the call. See [Integration: builds that never log](docs/INTEGRATION.md#builds-that-never-log).

### Upgrading
- When installed by copy, copy every file in `src/`: there is a new one, `source/RemoteLoggerRedact.brs`, and the Task does not compile without it.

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

[1.1.3]: https://github.com/diego59x/roku-remote-logger-beta-channel/releases/tag/v1.1.3
[1.1.2]: https://github.com/diego59x/roku-remote-logger-beta-channel/releases/tag/v1.1.2
[1.1.1]: https://github.com/diego59x/roku-remote-logger-beta-channel/releases/tag/v1.1.1
[1.1.0]: https://github.com/diego59x/roku-remote-logger-beta-channel/releases/tag/v1.1.0
[1.0.0]: https://github.com/diego59x/roku-remote-logger-beta-channel/releases/tag/v1.0.0
