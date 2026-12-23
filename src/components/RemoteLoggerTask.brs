sub init()
    m.top.functionName = "RemoteLogger_taskRun"
end sub

' Queues entries and sends them in batches, one request at a time.
' Config is read once; all working state stays in locals.
sub RemoteLogger_taskRun()
    config = m.top.config
    queue = RemoteLogger_queueNew(config.maxQueue)
    port = CreateObject("roMessagePort")
    m.top.observeField("entry", port)
    m.top.observeField("cancel", port)
    m.top.observeField("flush", port)
    ' Until now an entry write produced no event; facades buffer until they see this.
    m.top.ready = true
    session = RemoteLogger_sessionEnvelope(config)
    redactor = RemoteLogger_redactorNew(config)
    clock = CreateObject("roTimespan")

    nextSeq = 1
    flushAt = config.flushIntervalMs
    urgent = false ' an error entry or a flush request is waiting
    batch = invalid ' the batch in flight or waiting to retry
    pending = [] ' size-limited chunks waiting behind the current request
    batchLost = 0 ' entries in dropped batches
    facadeLost = 0 ' entries facades dropped before this Task was ready
    reported = 0 ' lost entries the server has been told about
    sent = 0
    queued = 0
    dropped = 0
    ' A cancel written before observeField sends no event, so read it once here.
    running = not m.top.cancel
    while running
        due = flushAt
        if batch <> invalid then due = batch.due
        timeout = due - clock.totalMilliseconds()
        if timeout < 1 then timeout = 1 ' wait(0) would block forever
        msg = wait(timeout, port)
        now = clock.totalMilliseconds()

        code = invalid
        entryEvent = false
        if type(msg) = "roSGNodeEvent"
            field = msg.getField()
            if field = "entry"
                entryEvent = true
                entry = msg.getData()
                ' Numbered on arrival, so entries lost to queue overflow leave a gap in seq.
                nextSeq = RemoteLogger_resequence([entry], nextSeq)
                facadeLost = facadeLost + RemoteLogger_entryDropped(entry)
                RemoteLogger_queuePush(queue, entry)
                if entry.lvl = "error" then urgent = true
            else if field = "flush"
                urgent = true
                ' A batch waiting out its backoff goes now.
                if batch <> invalid and batch.xfer = invalid then batch.due = now
            else if msg.getData() = true
                running = false
            end if
        else if batch <> invalid and RemoteLogger_isReply(msg, batch.xfer)
            code = msg.getResponseCode()
        end if

        if batch <> invalid and now >= batch.due
            if batch.xfer = invalid
                RemoteLogger_batchSend(batch, config, port, now)
            else if code = invalid
                batch.xfer.asyncCancel()
                code = -28 ' curl's timeout code
            end if
        end if
        if code <> invalid
            result = RemoteLogger_batchResult(batch, code, now)
            if result = "ok"
                sent = sent + batch.entries.count()
                reported = reported + batch.dropped
                m.top.sent = sent
                batch = invalid
            else if result = "drop"
                batchLost = batchLost + batch.entries.count()
                batch = invalid
            end if
        end if

        lost = queue.dropped + batchLost + facadeLost
        queueCount = RemoteLogger_queueCount(queue)
        pendingCount = 0
        for each waiting in pending
            pendingCount = pendingCount + waiting.entries.count()
        end for
        count = queueCount + pendingCount
        if running and batch = invalid and (pending.count() > 0 or queueCount >= config.batchSize or urgent or now >= flushAt)
            flushAt = now + config.flushIntervalMs
            selected = invalid
            if pending.count() > 0
                ' Already sized with room for a larger dropped count, so it is sent as split.
                selected = pending.shift()
                selected.dropped = lost - reported
            else if queueCount > 0
                entries = RemoteLogger_takeEntries(queue, config.batchSize, redactor)
                chunks = RemoteLogger_splitEntries(session, entries, lost - reported, config.batchSize)
                selected = chunks.shift()
                pending = chunks
            end if
            if selected <> invalid
                body = RemoteLogger_bodyFromParts(selected.session, selected.parts, selected.dropped)
                batch = { entries: selected.entries, dropped: selected.dropped, retries: 0, body: body }
                RemoteLogger_batchSend(batch, config, port, now)
            end if
            queueCount = RemoteLogger_queueCount(queue)
            pendingCount = 0
            for each waiting in pending
                pendingCount = pendingCount + waiting.entries.count()
            end for
            count = queueCount + pendingCount
            urgent = urgent and count > 0
        end if

        ' A status field write waits for the render thread, so skip it on entry events, the busy path.
        if not entryEvent and count <> queued
            queued = count
            m.top.queued = queued
        end if
        if not entryEvent and lost <> dropped
            dropped = lost
            m.top.dropped = dropped
        end if
    end while

    ' Last try: split the in-flight batch and queued entries into requests, without retries.
    entries = []
    if batch <> invalid
        if batch.xfer <> invalid then batch.xfer.asyncCancel()
        entries = batch.entries
    end if
    for each chunk in pending
        entries.append(chunk.entries)
    end for
    entries.append(RemoteLogger_takeEntries(queue, RemoteLogger_queueCount(queue), redactor))
    sent = sent + RemoteLogger_finalFlush(config, port, session, entries, queue.dropped + batchLost + facadeLost - reported)
    m.top.sent = sent
end sub
