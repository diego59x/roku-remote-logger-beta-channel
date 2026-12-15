sub Main(args as dynamic)
    screen = CreateObject("roSGScreen")
    m.port = CreateObject("roMessagePort")
    screen.setMessagePort(m.port)

    m.scene = screen.CreateScene("MainScene")
    ' Lets Tasks run for 5 s after a suspend, so the logger can send what it holds.
    m.scene.allowBackgroundTask = true
    screen.getGlobalNode().addFields({ mainscene: m.scene })
    screen.show()

    ' Dev tool only: a public build must ignore these parameters.
    m.scene.launchArgs = { remoteLog: args.remoteLog, remoteLogLevel: args.remoteLogLevel }

    m.scene.signalBeacon("AppLaunchComplete")
    while true
        msg = wait(0, m.port)
        if type(msg) = "roSGScreenEvent" and msg.isScreenClosed() then return
    end while
end sub
