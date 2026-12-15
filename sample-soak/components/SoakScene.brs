sub onLaunchArgs()
    args = m.top.launchArgs
    RemoteLogger_init({ enabled: args.remoteLog <> invalid, endpoint: args.remoteLog, level: "info" })
    m.log = RemoteLogger("SoakScene")
    m.count = 0
    m.task = CreateObject("roSGNode", "SoakTask")
    m.task.control = "run"
    timer = m.top.findNode("tick")
    timer.observeField("fire", "onTick")
    timer.control = "start"
end sub

sub onTick()
    m.count = m.count + 1
    m.log.info("tick", { n: m.count })
    if m.count mod 25 = 0 then m.top.findNode("status").text = "Render entries: " + m.count.toStr()
end sub
