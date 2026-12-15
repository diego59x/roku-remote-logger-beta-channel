' Logs without end, for the hour-long resilience run: 5 entries a second from the render thread and
' 1 a second from a Task. Launch with remoteLog=<endpoint>. See docs/ARCHITECTURE.md#resilience-run.
sub Main(args as dynamic)
    screen = CreateObject("roSGScreen")
    port = CreateObject("roMessagePort")
    screen.setMessagePort(port)
    scene = screen.CreateScene("SoakScene")
    screen.show()
    scene.launchArgs = { remoteLog: args.remoteLog }
    while true
        msg = wait(0, port)
        if type(msg) = "roSGScreenEvent" and msg.isScreenClosed() then return
    end while
end sub
