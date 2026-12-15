' Batching and transport for RemoteLoggerTask, protocol v1 (docs/PROTOCOL.md).
' Plain functions over locals, so the Task loop stays short and the pure parts are testable.

' The session object sent with every batch. Never holds a serial number or an advertising id.
function RemoteLogger_sessionEnvelope(config as object) as object
    app = CreateObject("roAppInfo")
    device = CreateObject("roDeviceInfo")
    os = device.getOSVersion()
    clock = CreateObject("roDateTime")
    ' Clean the tags like entry data, so a node in them neither breaks every body nor prints a console error.
    tags = RemoteLogger_safeData(config.sessionTags, 1, { truncated: false, scalars: RemoteLogger_jsonScalarTypes() })
    ' 8 KiB at most, so the session never crowds the entries out of a request.
    if FormatJson(tags) = "" then tags = {}
    if RemoteLogger_bodyByteLength(FormatJson(tags)) > 8192
        print "RemoteLogger: sessionTags are larger than 8 KiB as JSON and are left out"
        tags = {}
    end if
    return {
        id: device.getRandomUUID().replace("-", ""),
        "startedAt": clock.asSeconds() * 1000& + clock.getMilliseconds(),
        app: { id: app.getID(), title: app.getTitle(), version: app.getVersion(), build: app.getValue("build_version") },
        device: { model: device.getModel(), os: os.major + "." + os.minor + "." + os.revision, locale: device.getCurrentLocale() },
        tags: tags
    }
end function

' The request body as a JSON string. Entries are serialised one by one so a bad entry
' cannot fail the whole batch.
function RemoteLogger_buildBody(session as object, entries as object, dropped as integer) as string
    parts = []
    for each entry in entries
        parts.push(RemoteLogger_entryJson(entry))
    end for
    return RemoteLogger_bodyFromParts(session, parts, dropped)
end function

' The request body from entries already serialised by RemoteLogger_entryJson.
function RemoteLogger_bodyFromParts(session as object, parts as object, dropped as integer) as string
    head = FormatJson({ v: 1, session: session, dropped: dropped })
    return Left(head, Len(head) - 1) + ",""entries"":[" + parts.join(",") + "]}"
end function

' Returns UTF-8 byte length, matching the receiver's Content-Length limit.
function RemoteLogger_bodyByteLength(body as string) as integer
    bytes = CreateObject("roByteArray")
    bytes.FromAsciiString(body)
    return bytes.count()
end function

' Groups entries within the body-size and optional entry-count limits. A single oversized
' entry loses its data (and is marked truncated) because it cannot be split across requests.
' Each chunk keeps its entries' JSON in parts, so the body is built without serialising again.
function RemoteLogger_splitEntries(session as object, entries as object, dropped as integer, maxEntries = 0 as integer) as object
    chunks = []
    current = []
    parts = []
    currentDropped = dropped
    ' 16 bytes spare: a chunk may be sent later with a larger dropped count than it was sized with.
    maxBytes = 262144 - 16
    bodySession = session
    if RemoteLogger_bodyByteLength(RemoteLogger_bodyFromParts(bodySession, parts, currentDropped)) > maxBytes
        bodySession = {
            id: session.id,
            "startedAt": session.startedAt,
            app: session.app,
            device: session.device,
            tags: {}
        }
    end if
    currentBytes = RemoteLogger_bodyByteLength(RemoteLogger_bodyFromParts(bodySession, parts, currentDropped))

    for each entry in entries
        candidate = entry
        json = RemoteLogger_entryJson(candidate)
        entryBytes = RemoteLogger_bodyByteLength(json)

        countLimitReached = maxEntries > 0 and current.count() >= maxEntries
        sizeLimitReached = currentBytes + entryBytes + 1 > maxBytes
        if current.count() > 0 and (countLimitReached or sizeLimitReached)
            chunks.push({ entries: current, parts: parts, dropped: currentDropped, session: bodySession })
            current = []
            parts = []
            currentDropped = 0
            currentBytes = RemoteLogger_bodyByteLength(RemoteLogger_bodyFromParts(bodySession, parts, currentDropped))
        end if

        if current.count() > 0 then entryBytes = entryBytes + 1 ' the comma
        if currentBytes + entryBytes > maxBytes
            candidate = RemoteLogger_entryWithoutData(entry)
            json = RemoteLogger_entryJson(candidate)
            entryBytes = RemoteLogger_bodyByteLength(json)
            if current.count() > 0 then entryBytes = entryBytes + 1
        end if

        current.push(candidate)
        parts.push(json)
        currentBytes = currentBytes + entryBytes
    end for

    if current.count() > 0
        chunks.push({ entries: current, parts: parts, dropped: currentDropped, session: bodySession })
    end if
    return chunks
end function

function RemoteLogger_entryWithoutData(entry as object) as object
    tag = entry.tag
    if Len(tag) > 4000 then tag = Left(tag, 4000)
    out = { seq: entry.seq, t: entry.t, lvl: entry.lvl, tag: tag, msg: entry.msg, truncated: true }
    return out
end function

' A long message is cut; values FormatJson cannot serialise (for example a node) are
' replaced first, because FormatJson prints a console error on them. If it still fails,
' the data is removed, and if the tag or message cannot be encoded they are replaced. Each sets truncated: true.
function RemoteLogger_entryJson(entry as object) as string
    out = { seq: entry.seq, t: entry.t, lvl: entry.lvl, tag: entry.tag, msg: entry.msg }
    if entry.truncated = true then out.truncated = true ' set by RemoteLogger_entryWithoutData
    if Len(out.msg) > 4000
        out.msg = Left(out.msg, 4000)
        out.truncated = true
    end if
    if entry.data <> invalid
        state = { truncated: false, scalars: RemoteLogger_jsonScalarTypes() }
        out.data = RemoteLogger_safeData(entry.data, 1, state)
        if state.truncated then out.truncated = true
        json = FormatJson(out)
        if json <> "" then return json
        out.delete("data")
        out.truncated = true
    end if
    json = FormatJson(out)
    if json <> "" then return json
    ' The tag or message itself cannot be encoded (for example invalid UTF-8): keep the entry, not the text.
    return FormatJson({ seq: out.seq, t: out.t, lvl: out.lvl, tag: "<unencodable>", msg: "<unencodable>", truncated: true })
end function

' A copy of value that FormatJson accepts; value itself is not changed. An unsupported
' value becomes "<type>" ("<roSGNode:subtype>" for a node) and an AA or array nested
' deeper than 8 becomes "<depth>"; either sets state.truncated.
function RemoteLogger_safeData(value as dynamic, depth as integer, state as object) as dynamic
    kind = type(value)
    if kind = "roAssociativeArray" or kind = "roArray"
        if depth > 8
            state.truncated = true
            return "<depth>"
        end if
        if kind = "roArray"
            copy = []
            for each item in value
                copy.push(RemoteLogger_safeData(item, depth + 1, state))
            end for
        else
            copy = {}
            for each key in value
                copy[key] = RemoteLogger_safeData(value[key], depth + 1, state)
            end for
        end if
        return copy
    end if
    if state.scalars.doesExist(kind) then return value
    state.truncated = true
    if kind = "roSGNode" then return "<roSGNode:" + value.subtype() + ">"
    return "<" + kind + ">"
end function

' type() names of the scalars FormatJson serialises, intrinsic and boxed.
function RemoteLogger_jsonScalarTypes() as object
    return {
        String: true, roString: true,
        ' Both names occur on device: roInteger in the same thread, roInt after crossing a node field.
        Integer: true, roInteger: true, roInt: true,
        LongInteger: true, roLongInteger: true,
        Float: true, roFloat: true,
        Double: true, roDouble: true,
        Boolean: true, roBoolean: true,
        Invalid: true, roInvalid: true
    }
end function

' The facade numbers entries per component; this gives them the session-wide seq.
' Returns the next value.
function RemoteLogger_resequence(entries as object, nextSeq as integer) as integer
    for each entry in entries
        entry.seq = nextSeq
        nextSeq = nextSeq + 1
    end for
    return nextSeq
end function

' "ok" (2xx), "drop" (4xx) or "retry" (anything else: 5xx, negative curl codes, timeouts).
function RemoteLogger_classifyStatus(code as integer) as string
    if code >= 200 and code < 300 then return "ok"
    if code >= 400 and code < 500 then return "drop"
    return "retry"
end function

' 1 s, 2 s, 4 s ... capped at 30 s. retry starts at 1.
function RemoteLogger_backoffMs(retry as integer) as integer
    if retry > 5 then return 30000
    return 1000 << (retry - 1)
end function

' Applies a reply to the batch (code -28 for a timeout). Returns "ok", "drop" or "retry".
' After 3 retries a "retry" becomes "drop". On "retry" the batch waits until batch.due.
function RemoteLogger_batchResult(batch as object, code as integer, now as integer) as string
    batch.xfer = invalid
    status = RemoteLogger_classifyStatus(code)
    if status <> "retry" then return status
    if batch.retries >= 3 then return "drop"
    batch.retries = batch.retries + 1
    batch.due = now + RemoteLogger_backoffMs(batch.retries)
    return "retry"
end function

' Starts the request for a batch; its reply is due within 10 s.
sub RemoteLogger_batchSend(batch as object, config as object, port as object, now as integer)
    batch.xfer = RemoteLogger_post(config, port, batch.body)
    batch.due = now + 10000
end sub

' One roUrlTransfer per request. If the request fails to start no event comes and the
' caller's timeout handles it.
function RemoteLogger_post(config as object, port as object, body as string) as object
    xfer = CreateObject("roUrlTransfer")
    xfer.setMessagePort(port)
    xfer.setUrl(config.endpoint)
    ' No InitClientCertificates: Roku has deprecated it and HTTPS works without it.
    xfer.setCertificatesFile("common:/certs/ca-bundle.crt")
    xfer.addHeader("Content-Type", "application/json; charset=utf-8")
    for each name in config.headers
        value = config.headers[name]
        if GetInterface(value, "ifString") <> invalid then xfer.addHeader(name, value)
    end for
    xfer.asyncPostFromString(body)
    return xfer
end function

' The reply event for xfer, or false for anything else on the port.
function RemoteLogger_isReply(msg as dynamic, xfer as dynamic) as boolean
    if xfer = invalid or type(msg) <> "roUrlEvent" then return false
    return msg.getInt() = 1 and msg.getSourceIdentity() = xfer.getIdentity()
end function

' Sends entries in size-limited requests without retries, with a 10 s total deadline.
' Returns how many entries the server accepted.
function RemoteLogger_finalFlush(config as object, port as object, session as object, entries as object, dropped as integer) as integer
    if entries.count() = 0 then return 0
    chunks = RemoteLogger_splitEntries(session, entries, dropped, config.batchSize)
    clock = CreateObject("roTimespan")
    sent = 0
    nextDropped = dropped
    for each chunk in chunks
        remaining = 10000 - clock.totalMilliseconds()
        if remaining <= 0 then exit for
        body = RemoteLogger_bodyFromParts(chunk.session, chunk.parts, nextDropped)
        remaining = 10000 - clock.totalMilliseconds()
        if remaining <= 0 then exit for
        xfer = RemoteLogger_post(config, port, body)
        replied = false
        accepted = false
        while remaining > 0
            msg = wait(remaining, port)
            if RemoteLogger_isReply(msg, xfer)
                if RemoteLogger_classifyStatus(msg.getResponseCode()) = "ok"
                    sent = sent + chunk.entries.count()
                    accepted = true
                end if
                replied = true
                exit while
            end if
            remaining = 10000 - clock.totalMilliseconds()
        end while
        if not replied
            xfer.asyncCancel()
            exit for
        end if
        if accepted
            nextDropped = 0
        else
            nextDropped = nextDropped + chunk.entries.count()
        end if
    end for
    return sent
end function

' The count of entries a facade dropped before the Task was ready, carried on one entry;
' 0 when absent or not an integer.
function RemoteLogger_entryDropped(entry as object) as integer
    if GetInterface(entry.dropped, "ifInt") = invalid then return 0
    return entry.dropped
end function
