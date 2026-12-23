' Times n calls per case and returns microseconds per call. The loop itself is timed as
' "baseline" with a no-op method of the same shape, so a case's own cost is case - baseline.
function Bench_run(n as integer) as object
    logger = RemoteLogger("Bench")
    noop = { info: Bench_noop }
    small = { state: "playing", position: 12 }
    large = {}
    for i = 1 to 20
        large["key" + i.toStr()] = "value " + i.toStr()
    end for

    clock = CreateObject("roTimespan")
    out = {}
    clock.mark()
    for i = 1 to n
        noop.info("message", small)
    end for
    out.baseline = Bench_perCall(clock, n)
    clock.mark()
    for i = 1 to n
        logger.debug("message", small) ' below the "info" level: filtered out
    end for
    out.filtered = Bench_perCall(clock, n)
    clock.mark()
    for i = 1 to n
        logger.info("message")
    end for
    out.noData = Bench_perCall(clock, n)
    clock.mark()
    for i = 1 to n
        logger.info("message", small)
    end for
    out.smallData = Bench_perCall(clock, n)
    clock.mark()
    for i = 1 to n
        logger.info("message", large)
    end for
    out.largeData = Bench_perCall(clock, n)
    clock.mark()
    for i = 1 to n
        RemoteLogger("Bench")
    end for
    out.create = Bench_perCall(clock, n)
    return out
end function

' Microseconds per call, to one decimal.
function Bench_perCall(clock as object, n as integer) as float
    return Int(clock.totalMilliseconds() * 10000.0 / n + 0.5) / 10.0
end function

sub Bench_noop(message as dynamic, data = invalid as dynamic)
end sub
