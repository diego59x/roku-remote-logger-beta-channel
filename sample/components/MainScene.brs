sub init()
    m.ticks = 0
end sub

' Launch args arrive after init(), so the logger starts here.
sub onLaunchArgs()
    started = startLogging(m.top.launchArgs)
    m.log.info("sample started", { "remoteLogging": started })

    ticker = m.top.findNode("ticker")
    ticker.observeField("fire", "onTick")
    ticker.control = "start"

    m.worker = CreateObject("roSGNode", "WorkerTask")
    m.worker.control = "run"

    ' Code in a component library reaches the logger through m.global, so init stays in the channel.
    m.lib = CreateObject("roSGNode", "ComponentLibrary")
    m.lib.observeField("loadStatus", "onLibraryStatus")
    m.lib.uri = "pkg:/complib/RemoteLoggerLib.zip"
end sub

sub onLibraryStatus()
    if m.lib.loadStatus = "ready"
        m.top.createChild("RemoteLoggerLib:LibWidget") ' library name from its manifest, then the component
    else if m.lib.loadStatus = "failed"
        m.log.error("component library failed to load", { uri: m.lib.uri })
    end if
end sub

sub onTick()
    m.ticks = m.ticks + 1
    m.log.debug("tick", { count: m.ticks })
    m.log.info("heartbeat", { count: m.ticks, "uptimeSec": m.ticks * 5 })
    App_log("wrapper heartbeat", { count: m.ticks }) ' Flow B: existing calls to the helper need no change.
    m.hostLog.warning("host logger heartbeat", { count: m.ticks })
    m.fixedLog.info("fixed-output heartbeat")
    if m.ticks = 3 then m.log.error("simulated failure on third tick", { count: m.ticks })
end sub

' Instant Resume: Roku calls this on Home or Back. Send what is queued before the app is frozen.
sub customSuspend(arg as dynamic)
    m.log.info("suspend", { reason: arg.lastSuspendOrResumeReason })
    RemoteLogger_flush()
end sub

sub customResume(arg as dynamic)
    ' With Instant Resume, main() runs only for the first launch; a later launch arrives here.
    params = arg.launchParams
    if params <> invalid and params.remoteLog <> invalid and not m.global.hasField("remoteLogger")
        startLogging(params)
    end if
    m.log.info("resume", { reason: arg.lastSuspendOrResumeReason })
    ' Allowed again after each resume, for the next suspend.
    m.top.allowBackgroundTask = true
    m.top.signalBeacon("AppResumeComplete")
end sub

' Starts the logger from launch or resume parameters and builds this scene's loggers.
' They are built again on each call: one built before RemoteLogger_init stays silent.
' shortcut: WorkerTask and LibWidget keep the loggers they built at start-up, so after a
' start on resume they stay silent until the app starts cold.
function startLogging(params as object) as boolean
    started = RemoteLogger_init({
        enabled: params.remoteLog <> invalid,
        endpoint: params.remoteLog,
        level: params.remoteLogLevel,
        sessionTags: { app: "sample" }
    })
    status = m.top.findNode("status")
    if started
        status.text = "Remote logging: on, sending to " + params.remoteLog
    else
        status.text = "Remote logging: off (launch with remoteLog=<endpoint>)"
    end if

    m.log = RemoteLogger("MainScene")
    m.remoteLog = invalid ' Flow B builds its logger again on its next call

    ' Flow C: the host logger gets one more handler; its call sites stay as they are.
    m.hostLog = HostLogger("MainScene")
    m.hostLog.addHandler(RemoteLogHandler())

    ' Flow D: the fixed-output logger gets the wrapper in place of its output; call sites stay as they are.
    m.fixedLog = FixedOutputLogger("MainScene")
    m.fixedLog.setOutput(RemoteLogOutput(ConsoleLogOutput()))
    return started
end function
