# Architecture

This document describes the design. Milestones M1 to M3 are done, and the M4 server features are built but not yet checked with two devices. Of the parts the [roadmap](ROADMAP.md) assigns to M5, only redaction is built.

## Goals

1. **See logs from builds without a console.** Entries reach a developer's machine within a few seconds.
2. **Fit any channel.** Plain BrightScript or BrighterScript, any build tool, with or without an existing logger.
3. **Stay out of the way.** A log call must never block the render thread, and a disabled logger must cost nothing.
4. **Lose logs before harming the app.** When the network or the server fails, the library drops entries and counts them. It never grows without bound, retries forever or delays the app.

## Design constraints

These come from how real channels are built, and they shape every decision below.

| Constraint | Consequence |
|---|---|
| Many channels are plain BrightScript with no compile step for third-party code | The library is written in plain `.brs`. No classes, namespaces or imports. Names carry a `RemoteLogger_` prefix. |
| Channels vendor code in different ways: copied source, `ropm`, git submodule, component library | The library is a small set of files with no dependencies, so every method works. |
| Each SceneGraph component and each Task has its own scope and its own `m` | There is no shared logger object. Each component builds a light facade; the facades all feed one node. |
| Some host code runs inside a component library, where source functions of the host are not visible | The pipeline is reached through a node on `m.global`, never through shared source functions alone. |
| Host apps already have loggers, with different shapes | The library exposes one sink entry point. Adapters map a host logger onto it. |
| Host apps choose who gets diagnostics through their own flags or remote config | The library takes a plain configuration object. It does not fetch configuration itself. |
| Performance teams measure allocations and rendezvous | See [Performance rules](#performance-rules). |

## Components

```mermaid
flowchart LR
    subgraph Device["Roku channel"]
        A["Component or Task<br/>(host code)"] -->|"info / warn / error"| F["Facade<br/>RemoteLogger(tag)"]
        H["Host logger<br/>(optional)"] --> AD["Adapter"] --> F
        F -->|"one field write"| T["RemoteLoggerTask<br/>(single instance on m.global)"]
        T --> Q["Bounded queue"]
        Q --> B["Batcher"]
        B --> X["HTTP transport<br/>roUrlTransfer"]
    end
    X -->|"POST /v1/logs"| S["Log server"]
    S --> O["Console and log files"]
```

### Facade

A small object created per component with `RemoteLogger(tag)`. It holds the tag, the cached level and a reference to the Task node.

- Checks the level first. A filtered call returns before it builds anything.
- Stamps the entry with a timestamp and a sequence number at call time, so the server can restore order.
- Hands the entry to the Task node and returns. It never waits for a result.
- When the library is disabled or was never initialised, every method is a no-op.

### Adapter

Optional glue owned by the host app or supplied as a recipe. It turns the host logger's call into a facade call. See [Integration](INTEGRATION.md). Adapters keep the library free of knowledge about any one app.

### RemoteLoggerTask

One Task node, created by `RemoteLogger_init` and stored on `m.global`. It owns everything slow or stateful:

- **Bounded queue.** A ring buffer with a fixed capacity. When it is full the oldest entries are dropped and a counter goes up. The next batch reports that counter.
- **Redaction.** Masks the secrets named in `redactKeys` and `redactPatterns` as entries leave the queue, before they are cut or serialised. It lives here and not in the facade for two reasons: the caller's thread does not pay for it, and a `roRegex` stops working on any thread but the one that made it.
- **Batcher.** Sends when the batch reaches its size limit, when the flush interval expires, or at once for an entry at `error` level.
- **Transport.** One `roUrlTransfer` per request, asynchronous with a timeout. On a timeout or a 5xx reply it backs off and retries; on a 4xx reply it drops the batch.
- **Session envelope.** Device model, OS version, channel version and a session id, collected once at start.

The Task loop reads its configuration once at start and keeps working state in locals. It does not read `m.top` fields per entry.

### Log server

Receives batches and makes them readable. Today it is one Python file using only the standard library; it prints each entry and writes one file per session: a first line with the session (channel, device, tags and sender address), then a JSON entry per line. It stays that small on purpose: reading is left to `tail`, `grep` and `jq`. Any server that implements [the protocol](PROTOCOL.md) can replace it.

## Threading model

```mermaid
sequenceDiagram
    participant R as Render thread
    participant W as Host Task thread
    participant L as RemoteLoggerTask thread
    participant S as Server

    R->>R: RemoteLogger_init(config)
    Note over R,L: creates the Task node, stores it on m.global, starts it
    R->>L: field write (entry)
    Note over R: returns at once
    W->>L: field write (entry)
    L->>L: enqueue, batch
    L->>S: POST batch
    S-->>L: 204
```

- The render thread owns the Task node, so a write from the render thread is cheap.
- A write from another Task thread to a render-owned node is a rendezvous. This is the main cost risk in the design, and it is why the write strategy is an [open question](#open-questions).
- All network work happens on the logger's own thread.
- A facade can change threads: a node built in a Task keeps its `m`, and with it the facade, when the render thread uses it later, and so does a Task that runs again. The facade holds an `roDateTime`, which keeps working after such a move, with correct times (Streaming Stick 4K, Roku OS 16.0.4). A `roRegex` in the same `m` does not, so the facade must never hold one.

## Performance rules

A log call on a hot path must stay cheap. These rules are requirements, and M3 checked them with `sample-bench/`: see [Measured cost](#measured-cost).

1. Filter by level before any allocation.
2. Cache the level and the node reference when the facade is created. Do not read configuration per call.
3. One field write per entry at most. No `callFunc`, no field reads once the Task is ready (until then the facade reads `ready` and buffers), no `observeField` round trip.
4. Do not format on the caller's thread. The facade passes the message and the data object as given (a non-string message is converted to a string); the Task serialises them.
5. Disabled means absent. No Task node is created and facades hold nothing. Creating a facade still reads `m.global` once.

### Measured cost

What one log call costs the thread that makes it, in microseconds. Measured with `sample-bench/`: 5000 calls per case, three launches per row, range over the launches. Level `info`. Two devices: a low-end Roku Premiere (3920MX, Roku OS 16.1.4) and a mid-range Roku Streaming Stick 4K (3820X2, Roku OS 16.0.4).

| Device | Logger | Thread | Below the level | No data | Small data (2 keys) | Larger data (20 keys) |
|---|---|---|---|---|---|---|
| Premiere | Disabled | Render | 4.2–4.8 | 4.0–4.2 | 4.2–4.4 | 4.0–4.4 |
| Premiere | Disabled | Task | 4.2 | 4.2–4.4 | 4.2–4.6 | 4.2–4.8 |
| Premiere | Enabled | Render | 10.8–11.6 | 71–75 | 74–76 | 105–108 |
| Premiere | Enabled | Task | 11.0–14.4 | 408–429 | 410–431 | 462–484 |
| Stick 4K | Disabled | Render | 3.8–4.6 | 3.2–4.0 | 3.2 | 3.2 |
| Stick 4K | Disabled | Task | 3.2 | 3.0–3.2 | 3.2 | 3.2 |
| Stick 4K | Enabled | Render | 8.2–8.6 | 59–60 | 61–62 | 85–86 |
| Stick 4K | Enabled | Task | 7.6–7.8 | 189–201 | 198–209 | 232–265 |

The loop itself costs 1.4–2.2 µs per call on the Premiere and 1.0–1.4 µs on the Stick 4K (a no-op method with the same arguments), so the library adds 2–3 µs when it is disabled.

- **Disabled and filtered calls are cheap on both devices.** A public build with the logger off pays 2–3 µs per call; an enabled logger pays 7–12 µs for a call below its level.
- **An enabled call from a Task is the expensive case,** because the field write crosses to the render thread. On the Premiere it costs about 420 µs, almost six times a render-thread call; on the Stick 4K about 200 µs, three times. On the Premiere, 10 calls from a Task cost 4 ms of that Task's time: it matters in a loop, not for a few calls a second.
- **Creating a facade in a Task is not free, even when the logger is off.** `RemoteLogger(tag)` reads `m.global`, and from a Task that read waits for the render thread. Measured on a Streaming Stick 4K (3820MX2, Roku OS 16.0.4), with nothing else running on the render thread; a busy render thread makes the Task wait longer:

  | Logger | `RemoteLogger(tag)` on the render thread | `RemoteLogger(tag)` in a Task |
  |---|---|---|
  | Disabled | 11 µs | 97–99 µs |
  | Enabled | 54 µs | 355 µs |

  The disabled row is three launches, the enabled row one. Create one facade per component or Task and keep it. A build that never turns the logger on should not create facades at all: see [Integration: builds that never log](INTEGRATION.md#builds-that-never-log).
- **Data size adds to the copy.** Twenty string values add 25–30 µs on the render thread and 30–60 µs from a Task.
- **Masking costs the caller nothing.** It runs on the logger's Task. Measured on a Streaming Stick 4K (3820MX2, Roku OS 16.0.4) with four `redactKeys` and two `redactPatterns`: 0.1 ms per entry without data, 0.15 ms with two keys, 1 ms with twenty string values.
- These numbers include the logger Task working at the same time: each launch logs 30,000 entries, far more than the queue holds, so the Task is busy throughout. They are an upper bound for steady logging.

To repeat: `npm run build:bench`, sideload `out/sample-bench.zip`, and read the `BENCH` lines on the debug console. Launch it with `remoteLog=<endpoint>` for the enabled rows and without for the disabled ones.

### Long run

One hour on the Premiere (3920MX, Roku OS 16.1.4) with `sample-soak/`: the scene logs every 0.2 s and a Task every second, about six entries a second, with the default settings (`maxQueue` 500). The server ran for the first 30 minutes, was off for about 15, and ran again to the end. Memory is the `anon` value of ECP `query/chanperf`, read every minute.

- 21,885 entries were made: 17,249 received, 4,636 counted as dropped, none received twice. The dropped entries were exactly those between the last batch before the outage and the newest ones, which the queue (500) and the batch being retried kept.
- The first batch after the server returned arrived 1.2 s later and carried the drop report. Outside the outage, the longest wait between deliveries was 5.2 s.
- Memory was 3.5–3.6 MB until the outage and rose to 3.8 MB while the queue filled to `maxQueue`. It stayed at 3.8 MB for the last 25 minutes, with no further growth.
- With no remote input, the screensaver starts after the device's screensaver wait (30 minutes on the test device), and the app makes no entries on either thread while it shows, even without Instant Resume. A control run with no input saw the screensaver in ECP `query/active-app` in the same minute the entries stopped; nothing made was lost. The measured run pressed a key the app ignores once a minute, and a long test needs the same, or a longer screensaver wait.

To repeat: `npm run build:soak`, sideload `out/sample-soak.zip`, launch it with `remoteLog=<endpoint>`, send a key the app ignores once a minute (`curl -d '' http://<device-ip>:8060/keypress/Right`), and stop and restart the server on the schedule above. The highest `seq` received should equal the entries received plus the `dropped` counts.

## Public API

Frozen at the end of M2. A change to anything in this section breaks host apps, and is made only in a release that says so. Additions do not break host apps.

| Name | Kind | Contract |
|---|---|---|
| `RemoteLogger_init(config)` | Function | Starts the logger once. Returns `true` when it started the Task. |
| `RemoteLogger(tag)` | Function | Returns a facade for one component. |
| `RemoteLogger_flush()` | Function | Sends every queued entry now. Added in M3, for suspend and exit. |
| `error`, `warn`, `info`, `debug`, `trace` `(message, data)` | Facade methods | Log at that level. `data` is optional. |
| `write(level, tag, message, data)` | Facade method | Log at a level given by name, under any tag. For adapters. |
| `error`, `warn`, `info`, `debug`, `trace` | Level names | Accepted in any letter case. An unknown name counts as `info`. |
| The keys in [Configuration](#configuration) | Config keys | Names, meanings and defaults as listed. |
| `RemoteLoggerTask` | Component | Must be in the package; host code does not create it. |

Everything else is internal and may change: every other `RemoteLogger_` function, the facade's other fields, and the fields of the Task node on `m.global`. With `ropm`, every name in the table gets the install prefix; see [Integration: with ropm](INTEGRATION.md#with-ropm).

## Configuration

The host app passes one object to `RemoteLogger_init`. Where the values come from (a remote flag, the registry, a deep link, a build constant) is the host app's choice.

| Key | Meaning | Default |
|---|---|---|
| `enabled` | Master switch | `false` |
| `endpoint` | Full URL of the server's log route | none; required when enabled |
| `level` | Minimum level for the session: `error`, `warn`, `info`, `debug`, `trace` | `info` |
| `batchSize` | Entries per request, at most 1,000 | 20 |
| `flushIntervalMs` | Longest wait before a partial batch is sent, at most 3,600,000 (an hour) | 2000 |
| `maxQueue` | Ring buffer capacity, at most 10,000 | 500 |
| `headers` | Extra HTTP headers, for example an auth token | none |
| `sessionTags` | Free-form labels added to the envelope, for example tester name or build flavour. Up to 8 KiB as JSON; larger tags are left out | none |
| `redactKeys` | Array of key names whose values are sent as `***`, in data and inside text. See [Integration: mask secrets](INTEGRATION.md#mask-secrets) | none |
| `redactPatterns` | Array of regular expressions; every match in a message, tag or data string is sent as `***` | none |

The level is chosen at launch, not at build time. It reaches the app the same way the endpoint does (a deep link parameter, a registry value, a remote flag), so a tester picks the level for a session without a new build. See [Integration: decide who gets it](INTEGRATION.md#4-decide-who-gets-it).

All values are fixed once `RemoteLogger_init` has run. To log at another level, relaunch with another value.

## Lifecycle

- **Start.** `RemoteLogger_init` runs once, on the render thread or in `main()` after `screen.show()` and `m.global = screen.getGlobalNode()`. Calling it again is a no-op.
- **Suspend and resume.** With Instant Resume, the host calls `RemoteLogger_flush()` from the scene's `customSuspend`, and sets `allowBackgroundTask` so the requests have 5 seconds to finish. Resume needs no call and nothing in it waits on the logger: the Task carries on, and a request cut off by the suspend times out and is retried. See [Integration: suspend and exit](INTEGRATION.md#suspend-and-exit).
- **Exit.** A user exit (Home, or a Back the app does not handle) ends the app at once, and entries still queued are lost. When the app ends itself, the host calls `RemoteLogger_flush()` and ends about 1.5 s later. Requests that have not finished when the app ends are lost. Nothing is kept for the next launch (see [Open questions](#open-questions)).
- **Stop.** The Task watches an internal cancel field that it reads itself, so it can stop without being interrupted mid-request. It is not public API: the logger runs until the app ends, and `RemoteLogger_init` does not start it again after a stop.

## Failure behaviour

| Failure | Behaviour |
|---|---|
| Server unreachable or timeout | Back off, retry the batch a limited number of times, then drop it and count the entries |
| 4xx reply | Drop the batch; do not retry |
| Queue full | Drop the oldest entries and count them |
| More than 50 entries in one facade before the Task is ready | The facade keeps the last 50 and counts the rest |
| Entry too large | Truncate the message; if the full request still exceeds 256 KiB, split at entry boundaries. Omit `data`, shorten an oversized tag, and mark `truncated` if one entry alone cannot fit |
| Data object cannot be serialised | Replace the values it cannot hold with their type name (or, if it still fails, send the entry without the data) and mark it |
| Invalid regular expression in `redactPatterns` | All text is masked, and the console says which pattern is wrong |
| Library not initialised | Facade calls do nothing |

Dropped counts travel in the next successful batch, so the reader knows the log has gaps.

## Security

- **Personal data.** The library cannot tell what is sensitive. The host app is responsible for what it logs, and names what to mask in `redactKeys` and `redactPatterns`. Masking covers each entry's message, tag and data, not `sessionTags`. It happens in the Task, just before sending: inside the app, the last entry written is readable unmasked on the Task node.
- **Transport.** The bundled server speaks plain HTTP and is for a trusted local network. For HTTPS endpoints the library calls `SetCertificatesFile` alone, not `InitClientCertificates`, which Roku has deprecated; HTTPS is not yet tested end to end (M5).
- **Access.** The `headers` option lets a deployment require a token. The bundled server does not check one until M5. A token goes to whatever endpoint the logger is given, so it must not travel with an endpoint taken from launch parameters. Any code in the app can read the configuration, `headers` included, from the Task on `m.global`, and that includes component libraries loaded at run time.
- **Exposure.** The master switch defaults to off. A public build should not be able to turn the logger on without a deliberate act by the host app.

## Open questions

Each is settled by measurement on a device in the milestone named.

1. **Write strategy from Task threads (M3).** Direct write per entry is simplest but costs one rendezvous each time a non-render thread logs. The alternative is a small buffer in the facade that is flushed in groups, which cuts rendezvous but can hold entries back in a quiet component. Measured in M3 (see [Measured cost](#measured-cost)): an enabled call from a Task costs about 420 µs on a low-end Premiere and about 200 µs on a Stick 4K. Decided: direct write stays. The cost falls only on enabled builds and only on Tasks that log often; a buffer would hold entries back and lose them when a Task ends without flushing. A Task that logs in a loop should log a summary after the loop, or use a higher level.
2. **Entry hand-off field type (M3).** An `assocarray` field with `alwaysNotify`, or a node child per entry. M1 ships the `assocarray` field. Measured in M3: twenty string values add about 25 µs on the render thread and 30–60 µs from a Task. The `assocarray` field stays; a node child per entry was not measured.
3. **Persisted tail (M3).** Decided: no persisted tail. A typical entry is about 100 bytes as sent (119 for an `error` entry; measured over 125 entries from the sample), so ten would fit. It is still left out:
   - A crash gives no chance to write, so the tail would have to be written and flushed on every `error` entry. Roku calls a registry flush time-consuming and asks apps to flush rarely.
   - The registry is the host app's: 32 KB compressed per developer ID, shared with its own settings.
   - `error` entries are already sent at once, so a crash loses only what is still in flight.
   - Roku passes the reason for the last exit to the next launch (`lastExitOrTerminationReason`), and the host can log it; see [Integration: suspend and exit](INTEGRATION.md#suspend-and-exit).
4. **Capturing system events (later).** Whether to forward `roSystemLog` events (HTTP errors, bandwidth) as entries, or leave that to monitoring vendors.
