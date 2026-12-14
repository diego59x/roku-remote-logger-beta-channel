sub onLaunchArgs()
    args = m.top.launchArgs
    m.enabled = RemoteLogger_init({ enabled: args.remoteLog <> invalid, endpoint: args.remoteLog, level: "info" })
    ' Waits for the Task to be ready, so the facade's start-up buffer is not what gets timed.
    timer = m.top.findNode("start")
    timer.observeField("fire", "onStart")
    timer.control = "start"
end sub

sub onStart()
    report("render", Bench_run(5000))
    m.task = CreateObject("roSGNode", "BenchTask")
    m.task.observeField("result", "onTaskResult")
    m.task.control = "run"
end sub

sub onTaskResult()
    report("task", m.task.result)
    print "BENCH-DONE"
    m.top.findNode("status").text = "Done: see the debug console"
end sub

sub report(thread as string, result as object)
    result.thread = thread
    result.enabled = m.enabled
    print "BENCH " + FormatJson(result)
end sub
