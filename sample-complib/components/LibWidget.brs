' Runs inside the component library. It cannot call the channel's functions, so the library
' carries its own copy of the facade, which finds the logger Task on m.global.
sub init()
    m.ticks = 0
    m.log = RemoteLogger("LibWidget")
    m.log.info("component library loaded")
    ticker = m.top.findNode("ticker")
    ticker.observeField("fire", "onTick")
    ticker.control = "start"
end sub

sub onTick()
    m.ticks = m.ticks + 1
    m.log.info("library heartbeat", { count: m.ticks })
end sub
