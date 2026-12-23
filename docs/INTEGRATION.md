# Integration

How to add the library to a channel and connect it to the logging the channel already has. The API shown is frozen: see [Architecture: public API](ARCHITECTURE.md#public-api).

## The steps in short

1. [Install](#1-install) the files.
2. [Initialise](#2-initialise) once at start-up.
3. [Connect](#3-connect) through the flow that matches the app.
4. [Decide who gets it](#4-decide-who-gets-it).
5. [Verify](#5-verify) on a device.

## 1. Install

The library is a handful of plain `.brs` files and one Task component, with no dependencies. Pick the method the channel already uses for third-party code.

| Method | How |
|---|---|
| Copy | Copy the files in `src/source/` into the channel's `source/`, and the files in `src/components/` into its `components/`. Simplest, and works with any build, including a plain zip. |
| `ropm` | `ropm install roku-remote-logger@github:diego59x/roku-remote-logger-beta-channel`, or `ropm install roku-remote-logger` from npm. Function and component names get a prefix: see [With ropm](#with-ropm). |
| Git submodule | Add this repository as a submodule and map its `src/` to the package root in the build's file list: see [With a submodule](#with-a-submodule). |

Each component that logs must include the facade script in its XML. It is one self-contained file:

```xml
<script type="text/brightscript" uri="pkg:/source/RemoteLogger.brs" />
```

The library compiles in a BrighterScript project with no diagnostics. It passes `bslint`'s default rules, with every check that warns by default raised to an error; CI runs that check (`npm run lint:library`). Two kinds of rule still flag it:

- Style options other than the default, such as `condition-style: group` or `block-if-style: then`.
- The opt-in `no-assocarray-component-field-type`, on the Task's `config` and `entry` fields.

If the channel lints with either kind, exclude the library's folder the same way it excludes other vendored code.

Keep the library's `source` files at the top of `source/`, not in a subfolder: the Task's XML loads them by their full `pkg:/source/...` path. The Task's own files can go in any folder under `components/`.

### With a submodule

Put the submodule outside `source/` and `components/`, for example in `lib/remote-logger`, so the build does not pick up the repository's sample channels and tests. Then map only its `src/` to the package root. With BrighterScript or `roku-deploy`:

```json
"files": [
    "manifest",
    "source/**/*",
    "components/**/*",
    { "src": "lib/remote-logger/src/**/*", "dest": "" }
]
```

The paths and names are the same as with a copy.

### With ropm

`ropm` copies the library into `source/roku_modules/rokuremotelogger/` and `components/roku_modules/rokuremotelogger/`, and prefixes every function and component name with `rokuremotelogger_`. Use the prefixed names everywhere this guide shows the plain ones:

```xml
<script type="text/brightscript" uri="pkg:/source/roku_modules/rokuremotelogger/RemoteLogger.brs" />
```

```brightscript
rokuremotelogger_RemoteLogger_init({ enabled: true, endpoint: endpoint, level: level })
m.log = rokuremotelogger_RemoteLogger("HomeScreen")
m.log.info("row loaded")
```

The facade's methods (`info`, `warn` and so on) and the `remoteLogger` field on `m.global` keep their names. The prefix is the name the package is installed under. To pick a shorter one, install under an alias: `ropm install logger@npm:roku-remote-logger` gives `logger_RemoteLogger` and `logger_RemoteLoggerTask`. To install from the repository instead: `ropm install logger@github:diego59x/roku-remote-logger-beta-channel`.

## 2. Initialise

Call `RemoteLogger_init` once, as early as the values are known. It creates the Task node and stores it on `m.global`. It works on the render thread, and from `main()` once `screen.show()` has run, but not before: until then the Task component cannot be created. `main()` has no `m.global` of its own, so set it first; without it `RemoteLogger_init` returns `false` and the loggers stay silent:

```brightscript
' main(), after screen.show()
m.global = screen.getGlobalNode()
RemoteLogger_init(settings)
```

Do not fix the endpoint or the level in the build. One beta build serves every tester, and each one sends to their own server at the level they choose. Pass the values in from where the tester sets them (see [section 4](#4-decide-who-gets-it)):

```brightscript
' settings: read from a deep link, the registry or a remote flag
RemoteLogger_init({
    enabled: settings.endpoint <> invalid
    endpoint: settings.endpoint            ' this tester's server
    level: settings.level                  ' "info" when absent
})
```

A facade looks for the Task once, when it is built. A facade built before this call, or an adapter that holds one, stays silent for its whole life, even after the Task starts. Build loggers and adapters after `RemoteLogger_init`; if start-up logs matter, initialise before anything else in the scene.

All options are listed in [Architecture: configuration](ARCHITECTURE.md#configuration).

### Several channels and devices at once

One server can take logs from many channels and devices at the same time. Each launch is a session with its own random id, and the server writes each session to its own file. The first line of the file holds the session: the channel's id, title, version and build from the manifest, the device model and OS, the tags, and the address the logs came from.

Every sideloaded channel has the id `dev`, and two devices of the same model look alike, so give each build a title of its own in the manifest. To label the device or the tester as well, pass `sessionTags`:

```brightscript
RemoteLogger_init({
    enabled: settings.endpoint <> invalid
    endpoint: settings.endpoint
    sessionTags: { device: CreateObject("roDeviceInfo").GetFriendlyName(), tester: settings.tester }
})
```

The device's friendly name is the one its owner gave it and can include a person's name; it goes only to the server in `endpoint`.

To find a channel's sessions, search the first lines, for example `jq -r 'select(.session.app.title == "My Channel Beta") | input_filename' server/logs/*.jsonl`.

### Mask secrets

Name what must not leave the device, and the library masks it before sending:

```brightscript
RemoteLogger_init({
    enabled: settings.endpoint <> invalid
    endpoint: settings.endpoint
    redactKeys: ["email", "password", "refreshToken", "x-api-key"]
    redactPatterns: [
        "eyJ[\w-]+\.[\w-]+\.[\w-]*"                 ' JSON Web Tokens
        "(?i)(?<=bearer )[^\s'"",}\\]+"             ' the token after "Bearer "
    ]
})
```

**`redactKeys`** takes key names, in any letter case.

- In data, the value of a field with exactly that name becomes `***`, whatever its type and however deep it is.
- In text (the message, the tag, and strings in the data), the value after the name becomes `***` in these forms: `"key":"value"` and `"key":123` in JSON, also when the JSON is nested in a JSON string; `key=value`; `key: value`. In the last two the value runs up to a `|`, a line end, the next query parameter, or the quote that closes the text around it, so in `email: a@b.com sent` the word `sent` is masked too. A quote inside a value is masked with it, as in `password=ab'cd`. Where a quote could close the text or belong to the value, a quote followed by a space counts as the closing one, and so does a `"` followed by `,`, `:`, `}` or `]`: the rest of a secret that holds such a pair is sent. In a data field the whole value is always masked, so log secrets-prone values as data, not inside the message.
- In text a name also matches at the end of a longer one: `token` masks `accessToken=abc`. Avoid very short names such as `id`.

**`redactPatterns`** takes regular expressions (PCRE), and each match becomes `***`. The whole match is replaced; to keep a prefix, use a lookbehind as in the second pattern above. Start a pattern with `(?i)` to ignore letter case. An invalid pattern masks all text, so a mistake shows at once and leaks nothing.

Not masked: a secret on its own, with no listed name next to it and no pattern that matches it (`log.info("password", value)` with a plain string as the data); an object or array under a listed name inside JSON *text*; the names of data fields; and `sessionTags`. Check the server's output for the app's own secrets before giving a build to testers.

Mask here and not in an adapter. A `roRegex` works only on the thread that made it: an adapter that keeps one in `m` crashes with `Interface not a member of BrightScript Component` when a node built in a Task is later called from the render thread, or when a Task runs a second time. The library builds and uses its own on one thread.

### Suspend and exit

The library sends entries every `flushIntervalMs`, and `error` entries at once. When the app is suspended or ends itself, entries that are still queued go nowhere unless the app asks for them. `RemoteLogger_flush()` sends everything queued now, and logging carries on afterwards.

With Instant Resume (`sdk_instant_resume=1` and `run_as_process=1` in the manifest), Roku calls the scene's suspend handler on Home, on Back (Roku OS 12 and later) and when the screensaver starts. The scene names its handlers in its XML, one element each: `<customization suspendhandler="customSuspend" />` and `<customization resumehandler="customResume" />`, as in `sample/components/MainScene.xml`. A sub with that name alone is never called. Tasks stop with the app unless the scene allows background tasks; with them allowed, the requests have 5 seconds to finish. The screensaver gives no such time. Without Instant Resume, the app also pauses while the screensaver shows (measured on a Premiere, Roku OS 16.1.4): it makes no entries then. Whether entries queued before it are sent after it ends was not tested.

```brightscript
' main(), after CreateScene
scene.allowBackgroundTask = true

' the scene's suspend handler
sub customSuspend(arg as dynamic)
    RemoteLogger_flush()
end sub

' the scene's resume handler: allow background tasks again for the next suspend
sub customResume(arg as dynamic)
    m.top.allowBackgroundTask = true
end sub
```

A logger that is already running needs nothing on resume: the Task carries on, and a request cut off by the suspend is retried.

With Instant Resume, `main()` runs only for the first launch. A later launch, including one with a deep link, resumes the app, and its parameters arrive in `customResume` as `arg.launchParams`. A sideload starts the app without parameters, and every launch after that is a resume. If the logger settings come from launch parameters, read them in `customResume` too, and start the logger there when it is not running:

```brightscript
sub customResume(arg as dynamic)
    params = arg.launchParams
    if params <> invalid and params.remoteLog <> invalid and not m.global.hasField("remoteLogger")
        RemoteLogger_init({ enabled: true, endpoint: params.remoteLog, level: params.remoteLogLevel })
        m.log = RemoteLogger("MainScene") ' build the scene's loggers again
    end if
    m.top.allowBackgroundTask = true
end sub
```

Like the launch parameters in `main()`, these come from anyone on the device's network, so only a beta or QA build may read them (see [section 4](#4-decide-who-gets-it)).

A logger built before `RemoteLogger_init` stays silent (see [section 2](#2-initialise)), so build the scene's loggers again after the call. Loggers in other components and Tasks keep the one they built, and stay silent until the app starts cold. The settings of a running logger do not change on resume. The sample channel does all of this; see `sample/components/MainScene.brs`.

Without Instant Resume, a user exit through Home, or a Back the app does not handle, ends the app at once: no code runs after it, so entries still queued are lost. Entries go out every `flushIntervalMs` and `error` entries at once, so a shorter interval leaves less behind.

When the app ends itself, for example after an exit dialog or a Back it handles on its root screen, flush first and end about 1.5 s later, so the requests can finish:

```brightscript
' the scene, when the app decides to exit
sub exitAfterFlush()
    if m.global.remoteLogger = invalid
        m.top.exitApp = true ' logger off: nothing to wait for
        return
    end if
    RemoteLogger_flush()
    timer = CreateObject("roSGNode", "Timer")
    timer.duration = 1.5 ' measured on a low-end device: enough for the last batch on a local network
    timer.observeField("fire", "onExitTimer")
    timer.control = "start"
    m.exitTimer = timer
end sub

sub onExitTimer()
    m.top.exitApp = true ' an interface field main() observes; main() returns when it changes
end sub

' main(), before the event loop: scene.observeField("exitApp", port)
' in the loop: if type(msg) = "roSGNodeEvent" and msg.getField() = "exitApp" then return
```

If `main()` itself ends the app, call `RemoteLogger_flush()` and `sleep(1500)` before it returns, after `m.global = screen.getGlobalNode()` (see [section 2](#2-initialise)).

Measured on a Roku Premiere with 10 entries queued: Home and an unhandled Back delivered none; a handled Back that closed 1.5 s after the flush delivered all 10; `main()` returning right after a flush delivered none, and after `sleep(1500)` all 10.

After a crash nothing is kept: entries still queued are gone. Roku passes the reason the app last ended to the next launch, in `lastExitOrTerminationReason`: in `main()`'s arguments, or in `arg.launchParams` on resume. Log it once the logger has started:

```brightscript
log.info("launched", { "lastExit": args.lastExitOrTerminationReason })
```

## 3. Connect

Choose one flow. The right one depends on what the app has today.

```mermaid
flowchart TD
    Q1{"Does the app have<br/>its own logger?"} -->|No| A["Flow A<br/>use the facade directly"]
    Q1 -->|"Yes, one wrapper function<br/>around print"| B["Flow B<br/>forward from the wrapper"]
    Q1 -->|"Yes, with pluggable<br/>handlers or sinks"| C["Flow C<br/>register a handler"]
    Q1 -->|"Yes, with one fixed<br/>output"| D["Flow D<br/>wrap the output"]
```

### Flow A: no logger yet

Use the facade as the app's logger.

```brightscript
sub init()
    m.log = RemoteLogger("PlayerScreen")
end sub

sub onStateChange(event as object)
    m.log.info("state changed", { state: event.getData() })
end sub
```

### Flow B: one wrapper function around `print`

Many apps route every log through a single helper. Forward from inside it, and every existing call site is covered.

```brightscript
sub App_log(message as string, data = invalid as dynamic)
    if m.remoteLog = invalid then m.remoteLog = RemoteLogger("app")
    m.remoteLog.info(message, data)           ' added: runs in every build

    if CreateObject("roAppInfo").isDev()      ' existing gate stays on print only
        print message; data
    end if
end sub
```

The facade is built on the helper's first call in each component. A component whose first call comes before `RemoteLogger_init` keeps a silent facade, so start the library before the first log. The sample channel runs this recipe in [`sample/source/flows/`](../sample/source/flows/).

Check whether the wrapper is gated on a developer-build test such as `roAppInfo.isDev()`. Such a gate silences exactly the builds this library is for. Keep the gate on `print` and put the remote call outside it, as above.

Two common variations:

- **The wrapper takes several loose arguments** in place of one message. Pass them as the data, in an array, with a fixed message: `m.remoteLog.info("log", [a, b, c])`. The server prints them in order.
- **The wrapper has no levels.** Everything is sent as `info`, so the library's level can only be `info` or off. That is acceptable to start with; add a level argument to the wrapper when the volume becomes a problem.

### Flow C: a logger with pluggable handlers

If the host logger accepts handlers (also called sinks, appenders or transports), write one that forwards to the facade. Call sites and the host logger stay untouched.

```brightscript
function RemoteLogHandler() as object
    return {
        log: RemoteLogger("host")
        levels: { warning: "warn", verbose: "debug" }   ' host names that differ
        emit: sub(entry as object)
            level = entry.levelName
            if m.levels.doesExist(level) then level = m.levels[level]
            m.log.write(level, entry.name, entry.message, entry.extra)
        end sub
    }
end function
```

`write(level, tag, message, data)` is the single sink entry point; the level methods are shortcuts for it. The handler's method name and the fields of `entry` are whatever the host logger defines; only the body is fixed. The sample channel runs this recipe against a small host logger in [`sample/source/flows/`](../sample/source/flows/).

Register it next to the handlers the logger already has:

```brightscript
logger.addHandler(ConsoleLogHandler())    ' existing
logger.addHandler(RemoteLogHandler())     ' added
```

If handlers are registered per logger instance, add the remote handler in the place where the host creates its loggers, usually the logger's constructor, so that every instance gets it.

### Flow D: a logger with one fixed output

Some loggers call a single output object and offer no list. Build an output with the same methods that calls the original and then the facade:

```brightscript
function RemoteLogOutput(inner as object) as object
    return {
        inner: inner                                    ' the host's existing output
        remote: RemoteLogger("host")
        levels: ["", "error", "warn", "info", "debug"]  ' index = the host's numeric level
        noParams: invalid

        handleLog: sub(message as string, level as integer, context as string, params as dynamic)
            m.inner.handleLog(message, level, context, params)          ' print as before
            if GetInterface(params, "ifString") <> invalid and params = m.noParams then params = invalid
            m.remote.write(m.levels[level], context, message, params)   ' and send
        end sub

        ' Forward every other method the host logger calls on its output.
        init: sub(level as integer, noParams as dynamic)
            m.noParams = noParams                       ' the host's "no params" marker
            m.inner.init(level, noParams)
        end sub
        setContext: sub(context as string)
            m.inner.setContext(context)
        end sub
    }
end function
```

Then give the logger the wrapper in place of the original, in the one place where the logger creates its output:

```brightscript
m.setOutput(RemoteLogOutput(ConsoleLogOutput()))    ' was ConsoleLogOutput()
```

The wrapper must copy the original's method names and signatures exactly, because the logger calls them without checking. The sample channel runs this recipe against a small fixed-output logger in [`sample/source/flows/`](../sample/source/flows/).

If the logger builds its output internally and offers no way to replace it, that one line is a change to the host logger itself. This is the only flow that may need a change outside the adapter.

### Levels: the host's and the library's

Every app names and orders its levels in its own way. The library does not try to know them. It has five fixed levels, and the adapter translates.

| Host level | Maps to |
|---|---|
| Same name as a library level | That level |
| `verbose`, `fine`, or another name for detailed output | `debug` |
| A level between two library levels | The more verbose of the two |
| A "silent" or "off" level | Nothing; it is a setting, not a level of an entry |
| No levels at all (a plain wrapper) | `info` for everything |

The translation is a lookup in the adapter, a few lines per app. Three schemes cover most host loggers:

| Library level | Host with four levels | Host with the same five | Host with no levels |
|---|---|---|---|
| `error` | `ERROR` | `error` | |
| `warn` | `WARN` | `warn` | |
| `info` | `INFO` | `info` | every call |
| `debug` | `VERBOSE` | `debug` | |
| `trace` | | `trace` | |

- **Numeric host levels:** index an array of library names, as in Flow D.
- **Named host levels that match:** pass the name through.
- **Named host levels that differ:** use a small lookup object for those only, for example `{ verbose: "debug", fatal: "error" }`, as in Flow C.

An unknown level name is sent as `info`, so a mapping mistake shows up in the output and loses nothing.

**Data can be any type.** Host loggers pass an object, an array, a string, a number or `invalid` as the extra argument. The adapter hands it over unchanged; the library accepts all of them and serialises what it can. One exception: some host loggers pass a marker value, such as a fixed string, when the call had no extra argument. Turn that marker into `invalid` in the adapter, or every entry carries it as data.

**Quote camelCase keys in data literals.** BrightScript stores unquoted keys of an AA literal in lower case, so `{ uptimeSec: 5 }` reaches the server as `uptimesec`. Write `{ "uptimeSec": 5 }` to keep the case.

There are then **two filters in a row**, and an entry must pass both:

1. The host logger's own level decides whether the adapter is called at all.
2. The library's `level` decides whether the entry is sent.

The first one causes most "nothing arrives" reports. A host logger that is silent outside developer builds never calls the adapter, whatever the library's level is. When remote logging is on, the host app must also raise its own logger's level, normally to the same value it passes to `RemoteLogger_init`.

### Code that runs in a component library

Code loaded as a component library cannot call the host app's source functions, and the host cannot call the library's. Both sides can see `m.global`. Include the facade script inside the component library as well; it finds the Task node on `m.global` that the host app created. Initialise in the host app, not in the component library.

- **Copy the facade into the library.** Put `RemoteLogger.brs` in the library package and include it from each library component that logs. Inside a library, `pkg:/` names the library's own package, so `pkg:/source/RemoteLogger.brs` is the library's copy.
- **Start the library after `RemoteLogger_init`.** A library component builds its facade in `init()`, like any other component, so create it once the host has started the logger.
- **Create library components by their qualified name:** the library name from its manifest's `sg_component_libs_provided`, a colon, then the component name, for example `createChild("RemoteLoggerLib:LibWidget")`.
- **BrighterScript builds of the library report `BS1128: Unknown roSGNode 'RemoteLoggerTask'`** for `RemoteLogger.brs`, because the Task component lives in the host. `RemoteLogger_init` never runs in the library, so filter that code for that file:

  ```json
  "diagnosticFilters": [{ "src": "**/RemoteLogger.brs", "codes": [1128] }]
  ```

The sample channel loads a library built from [`sample-complib/`](../sample-complib/), packaged inside the channel, and its component logs through the host's logger.

### Logging from Task threads

It works the same way, with one cost to know about: a log call from a Task thread crosses to the render thread. Measured, an enabled call costs about 420 µs from a Task on a low-end device (about 200 µs on a mid-range one) and 60–75 µs on the render thread; with the logger off, about 4 µs. Creating the facade in a Task costs more, even with the logger off: see [Builds that never log](#builds-that-never-log). Keep logging out of tight loops in Tasks, or raise the level for them. See [Architecture: measured cost](ARCHITECTURE.md#measured-cost).

## 4. Decide who gets it

The library has a switch but no opinion on who flips it. Common choices:

| Source | Fits when |
|---|---|
| Build-time constant | Separate beta and public builds |
| Remote flag or experiment | One build, enabled for a list of devices or testers |
| Registry value set by a hidden screen or key sequence | A tester needs to turn it on in the field |
| Deep link parameter | Automated runs and one-off sessions |

The endpoint comes from the same place. For a tester at home, a registry value or a deep link carrying the endpoint avoids a rebuild.

Read the value before `RemoteLogger_init` and pass `enabled: false` when in doubt.

The level travels with the endpoint, from the same source, so a tester chooses both at launch without a new build. With a deep link, for example:

```bash
curl -d '' 'http://<roku-ip>:8060/launch/<channel-id>?remoteLog=http%3A%2F%2F192.168.1.20%3A8085%2Fv1%2Flogs&remoteLogLevel=debug'
```

Encode the endpoint as above. The device answers `404` to a launch whose parameter holds an unencoded URL, and the channel does not start.

The host app reads both parameters from its launch arguments and passes them on:

```brightscript
RemoteLogger_init({
    enabled: args.remoteLog <> invalid
    endpoint: args.remoteLog
    level: args.remoteLogLevel          ' falls back to "info" when absent
})
```

The parameter names are the host app's choice. To log at another level, relaunch with another value. With Instant Resume, a launch usually resumes the app, so `main()` does not see the parameters: see [Suspend and exit](#suspend-and-exit).

**A public build must ignore these parameters.** Anyone on the device's network can send a deep link through ECP, and so could point the channel's logs at a server of their own. Read the parameters only in a beta or QA build, or behind a flag that the public audience never gets.

The same applies to `headers`: they go to whatever endpoint the logger is given. When the endpoint comes from launch parameters, do not put a secret such as an auth token in `headers`, or a deep link can send it to someone else's server.

### Builds that never log

With the logger off, a log call costs 2–3 µs, but creating a facade reads `m.global`. From a Task that read waits for the render thread: about 0.1 ms when the render thread is idle, longer when it is busy (see [Architecture: measured cost](ARCHITECTURE.md#measured-cost)). It happens once per facade, in every component and Task that logs.

A public build that can never turn the logger on should skip the call. Decide it from something local to the thread, such as the channel id, and not from a field on `m.global`, which has the same cost:

```brightscript
sub App_log(message as string, data = invalid as dynamic)
    if m.remoteLogOff = invalid then m.remoteLogOff = CreateObject("roAppInfo").getID() = "<public channel id>"
    if m.remoteLogOff then return
    if m.remoteLog = invalid then m.remoteLog = RemoteLogger("app")
    m.remoteLog.info(message, data)
end sub
```

An app that calls the facade directly can put the same check in one function that creates its loggers, and return an object whose methods do nothing.

## 5. Verify

1. Start the server and note the address it prints.
2. Launch the channel with the logger enabled and that address as the endpoint.
3. The server prints a session header, then entries. An entry logged in the scene's `init()` should appear within the flush interval.
4. Disconnect the server for a minute, reconnect, and check that the next batch reports dropped entries instead of the app stalling.

## End-to-end flow

```mermaid
sequenceDiagram
    participant Host as Host app
    participant Cfg as Flags or config
    participant Lib as RemoteLogger
    participant Srv as Log server

    Host->>Cfg: who gets remote logs?
    Cfg-->>Host: enabled, endpoint, level
    Host->>Lib: RemoteLogger_init(config)
    Lib->>Srv: POST /v1/logs (session envelope, first batch)
    loop while the app runs
        Host->>Lib: log calls, direct or through an adapter
        Lib->>Srv: POST /v1/logs (batch)
    end
    Host->>Lib: RemoteLogger_flush() on suspend, or before an exit the app makes
    Lib->>Srv: final batch, best effort
```

## Running next to a monitoring vendor

The library and a monitoring agent can run together. They share nothing but the network.

- Do not send the same entries to both unless that is the aim. Remote logging is for a developer watching one device; the vendor is for fleet-wide numbers.
- Both use `roUrlTransfer` from their own Tasks. Keep the remote logger's batch size and interval modest on low-end devices.

## Checklist

- [ ] Library files are in the build, and the facade script is included in every component that logs.
- [ ] `RemoteLogger_init` runs once, before the first log that matters.
- [ ] `RemoteLogger_flush()` runs on suspend, and before an exit the app makes itself, which then waits about 1.5 s (see [Suspend and exit](#suspend-and-exit)).
- [ ] The switch is off in public builds, and a build that can never turn it on does not call `RemoteLogger(tag)`.
- [ ] No developer-build gate sits in front of the remote call.
- [ ] The host logger's own level is raised when remote logging is on.
- [ ] Public builds ignore the launch parameters that enable it.
- [ ] Nothing personal is logged at the enabled level, and `redactKeys` and `redactPatterns` cover the app's secrets.
- [ ] Entries reach the server from the render thread and from at least one Task.
