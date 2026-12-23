# RemoteLogger

A BrightScript/SceneGraph library that ships logs from a running Roku channel to a log server in near real time.

It exists for the builds where the debug console is out of reach: beta channels, QA builds on retail devices, and field devices on someone else's network. Those builds have no telnet on port 8085, so a problem that only reproduces there leaves no trace.

> **Status: M3 done, M4 in progress. Latest release: [v1.1.1](CHANGELOG.md).** The core pipeline works end to end on a device, an app with its own logger connects through one adapter, and the library installs by copy, `ropm`, git submodule or inside a component library. The public API and configuration keys are frozen: see [Architecture: public API](docs/ARCHITECTURE.md#public-api).

## What it does

- Gives each component a small logger object (`info`, `warn`, `error`, ...).
- Hands every entry to one background Task, which batches entries and POSTs them over HTTP.
- Costs almost nothing when disabled: no Task, no network, no allocation per call. A build that never logs can skip even [the setup cost](docs/INTEGRATION.md#builds-that-never-log).
- Plugs into a logger the host app already has, through a thin adapter, so call sites do not change.
- Comes with a receiver that needs only the Python standard library. It lives in this repository, not in the npm package: take `server/LogLocalServer.py` from the release tag.

## What it is not

- Not an analytics or APM product. It does not replace a monitoring vendor and should run next to one without interfering.
- Not meant to be on for the general public. It is a diagnostic tool for beta and QA audiences, behind a switch the host app controls.

## Quick start

One beta build serves every tester. Nothing about the logger is fixed in the build: each tester runs the server on their own machine and launches the channel with that machine's address and the level they want. Launched without an address, the logger stays off.

1. Start the receiver on a machine the Roku can reach:

   ```bash
   python3 server/LogLocalServer.py                  # options: --port 8085 --log-dir server/logs
   # Log server listening. Device endpoint: http://192.168.1.20:8085/v1/logs
   ```

   Each session is written to its own file in `server/logs/`: a first line that names the channel and the device, then one JSON entry per line: follow it with `tail -f server/logs/*.jsonl` and filter it with `jq`, for example `jq -c 'select(.lvl == "error")' server/logs/*.jsonl`, or search them with `grep`, for example `grep -l '"title": "My Channel Beta"' server/logs/*.jsonl`.

2. Start the library once, with the values the tester chose at launch. The sample reads them from deep-link parameters: `main()` hands them to the scene after `screen.show()`, and the scene starts the library when they arrive:

   ```brightscript
   ' main(), after screen.show(). Beta builds only: a public build must ignore these parameters.
   scene.launchArgs = { remoteLog: args.remoteLog, remoteLogLevel: args.remoteLogLevel }

   ' The scene, observing launchArgs:
   sub onLaunchArgs()
       args = m.top.launchArgs
       RemoteLogger_init({
           enabled: args.remoteLog <> invalid
           endpoint: args.remoteLog
           level: args.remoteLogLevel          ' "info" when absent
       })
   end sub
   ```

   A deep link is one source. A registry value or a remote flag works the same way: see [Integration: decide who gets it](docs/INTEGRATION.md#4-decide-who-gets-it).

3. Log from any component or Task:

   ```brightscript
   sub init()
       m.log = RemoteLogger("HomeScreen")
       m.log.info("row loaded", { rowId: 3, items: 20 })
   end sub
   ```

4. Each tester launches the channel with their own server's endpoint, URL-encoded, and a level. The device answers `404` to an unencoded URL:

   ```bash
   curl -d '' 'http://<roku-ip>:8060/launch/<channel-id>?remoteLog=http%3A%2F%2F<laptop-ip>%3A8085%2Fv1%2Flogs&remoteLogLevel=debug'
   ```

   To log at another level, relaunch with another value.

To try it with the sample channel, sideload `out/channel.zip` (see [Build](#build)) and launch it as in step 4, with `dev` as the channel id. The sample shows on screen whether remote logging is on, then logs from its scene every 5 seconds and from a Task.

If the host app already has a logger, do not add call sites. Write an adapter instead: see [Integration](docs/INTEGRATION.md).

## Using it in an app

**It is ready to integrate.** The public API is frozen, and the work left in the roadmap adds to it without breaking it. Install a released version, from npm (`ropm install roku-remote-logger`) or a `v*` tag, and update when the [changelog](CHANGELOG.md) says why.

**Exit and Instant Resume.** Without Instant Resume, Home ends the app at once and the last queued entries are lost; when the app ends itself, call `RemoteLogger_flush()` and end about 1.5 s later. With it, call `RemoteLogger_flush()` in the scene's `customSuspend` and set `allowBackgroundTask`, or queued entries wait until the app resumes. A launch after the first resumes the app, so read the logger settings in `customResume` as well as in `main()`. See [Integration: suspend and exit](docs/INTEGRATION.md#suspend-and-exit).

**Component libraries.** The library needs no hosting of its own:

- The channel package holds the Task component and calls `RemoteLogger_init`. That part sends the logs.
- Each component library that logs carries a copy of the facade file, `RemoteLogger.brs`. It reaches the channel's logger through `m.global`, so it ships wherever that library is already hosted. Create the library's components after `RemoteLogger_init`, or their loggers stay silent.

Shipping the logger itself as a remote component library is not supported: whoever controls that URL would run code in every app that loads it. A demo library, like the sample's, can be hosted for free on GitHub Pages or through jsDelivr from a release tag. See [Integration: code that runs in a component library](docs/INTEGRATION.md#code-that-runs-in-a-component-library).

## Documentation

| Document | Read it to learn |
|---|---|
| [Architecture](docs/ARCHITECTURE.md) | The parts, the threading model, the performance rules and the reasons behind them |
| [Integration](docs/INTEGRATION.md) | How to install the library and connect it to an app, with one flow per kind of host app |
| [Protocol](docs/PROTOCOL.md) | The HTTP contract between the device and the server |
| [Roadmap](docs/ROADMAP.md) | Milestones, their exit criteria, and what is out of scope |

## Repository layout

```
src/          the library (plain BrightScript)
sample/       a channel that exercises the library on a device
sample-sequence/ a separate channel that starts logging after a five-Right-key sequence and endpoint entry
sample-bench/ a channel that measures what one log call costs
sample-soak/  a channel that logs steadily for long-run tests
server/       log receiver
docs/         these documents
```

The production build combines `src/` and `sample/` into one sideloadable channel. `sample-sequence/` is a second channel variant that asks the tester for an endpoint after a five-Right-key sequence. Rooibos tests live in `tests/` and use a separate build configuration.

## Build

Requires Node.js (tested with v22.22.1).

```bash
npm ci
npm run build
```

The build first packages `sample-complib/` as a component library (`out/complib/RemoteLoggerLib.zip`), then compiles `src/` and `sample/` with BrighterScript (`bsc`) into one package, with the library inside, and writes it to `out/channel.zip`. Sideload that zip through the device's developer installer (open `http://<device-ip>` in a browser with developer mode enabled).

Build the sequence-gated channel separately with `npm run build:sequence`; it writes `out/sample-sequence.zip`. Enter the logger endpoint as a URL, for example `http://192.168.1.25:8085/v1/logs`.

Build the cost measurement channel with `npm run build:bench`; it writes `out/sample-bench.zip`. See [Architecture: measured cost](docs/ARCHITECTURE.md#measured-cost).

Build the long-run channel with `npm run build:soak`; it writes `out/sample-soak.zip`. See [Architecture: long run](docs/ARCHITECTURE.md#long-run).

Lint and format (`bslint.json`, `bsfmt.json`):

```bash
npm run lint           # bslint, fails on errors
npm run format         # rewrite .brs and .bs files in place
npm run format:check   # fails if any .brs or .bs file is not formatted
```

Run the unit-test build:

```bash
npm test
```

This compiles the Rooibos test suite for CI. The test package holds the library (`src/`) and the specs (`tests/`, placed under `source/tests`), but not the sample channel: Rooibos generates its own `main` for it. To execute it on a Roku device, configure `ROKU_HOST` (and `ROKU_PASSWORD` if needed), then run `npm run test:device`. For a Roku Cloud Emulator, set `ROKU_RCE_TOKEN` and pass either `--esn <ESN>` or `--instance-url <URL>` to the script.

## Releases

Releases follow [Semantic Versioning](https://semver.org): the [public API](docs/ARCHITECTURE.md#public-api) changes only in a major version. Each release has a `vX.Y.Z` tag, a GitHub release with its notes from [CHANGELOG.md](CHANGELOG.md), and the same version on npm as `roku-remote-logger`.

To release:

1. In a pull request, set `version` in `package.json` and add a section for it at the top of `CHANGELOG.md`. CI checks that the two match (`npm run check:version`).
2. After the merge, tag `main` and push the tag: `git tag vX.Y.Z && git push origin vX.Y.Z`.

The tag starts the [release workflow](.github/workflows/release.yml). It checks that the tagged commit is on `main` and matches `package.json`, and runs every check. Then a separate job, the only one allowed to publish, puts the tagged commit on npm with provenance and creates the GitHub release with that version's changelog section as its notes. A version already on npm, or a release that already exists, is skipped, so a failed run can be re-run from the Actions tab. Prerelease tags such as `v1.1.0-beta.1` do not start it.

The workflow publishes through npm trusted publishing, with no token stored in the repository. npm requires the package to exist before the workflow can be connected, so the first version goes in this order:

1. Merge the release pull request.
2. From a clean checkout of the merged commit on `main` (no stray files under `src/`, which would ship for good): `npm login`, then `npm publish --access public`. The package holds `src/`, `README.md`, `LICENSE`, `CHANGELOG.md` and `package.json`; check with `npm pack --dry-run`.
3. On npmjs.com, in the package's settings, add a trusted publisher: GitHub Actions, repository `diego59x/roku-remote-logger-beta-channel`, workflow `release.yml`.
4. Push the tag. The workflow finds the version on npm, skips publishing, and creates the GitHub release.

## Safety

- **Do not log personal data.** No emails, user tokens, account identifiers or full request URLs that carry credentials. For what an app already logs, `redactKeys` and `redactPatterns` mask it before it is sent: see [Integration: mask secrets](docs/INTEGRATION.md#mask-secrets).
- **Leave it off by default.** The host app turns it on for a beta or QA audience; a public build should ship with `enabled: false`.
- **Launch parameters are open to the network.** Anyone on the device's network can send a deep link through ECP, in `main()` or in `customResume`. Read the logger settings from them only in a beta or QA build, and never put a secret in `headers` when the endpoint comes from them.
- **The bundled server is for a trusted network.** It has no authentication and no TLS. See [Architecture: security](docs/ARCHITECTURE.md#security) before pointing a device at anything else.

## Contributing

1. Branch from `main`: `git checkout -b feature/<name>`.
2. Keep the library in plain BrightScript (see [Architecture: constraints](docs/ARCHITECTURE.md#design-constraints)).
3. Open a pull request and ask for review. A change to the wire format also updates [Protocol](docs/PROTOCOL.md).

## License

MIT. See [LICENSE](LICENSE).
