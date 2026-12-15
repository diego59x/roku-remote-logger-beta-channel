' Measures what one log call costs the caller. Launch with remoteLog=<endpoint> to time the
' enabled logger, or without it to time the disabled one. Results go to the debug console.
sub Main(args as dynamic)
    screen = CreateObject("roSGScreen")
    port = CreateObject("roMessagePort")
    screen.setMessagePort(port)
    scene = screen.CreateScene("BenchScene")
    screen.show()
    scene.launchArgs = { remoteLog: args.remoteLog }
    while true
        msg = wait(0, port)
        if type(msg) = "roSGScreenEvent" and msg.isScreenClosed() then return
    end while
end sub
