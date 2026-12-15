sub init()
    m.top.functionName = "logForever"
end sub

sub logForever()
    log = RemoteLogger("SoakTask")
    n = 0
    while true
        n = n + 1
        log.info("task tick", { n: n })
        sleep(1000)
    end while
end sub
