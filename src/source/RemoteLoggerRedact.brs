' Masks secrets in entries before they are serialised: config keys redactKeys and redactPatterns.
' Only RemoteLoggerTask builds and uses a redactor, because a roRegex stops working on any
' thread but the one that made it.

' Returns invalid when there is nothing to mask.
function RemoteLogger_redactorNew(config as object) as dynamic
    if config.redactKeys.count() = 0 and config.redactPatterns.count() = 0 then return invalid
    redactor = { keys: {}, rules: [] }
    for each pattern in config.redactPatterns
        redactor.rules.push(RemoteLogger_redactRule(pattern, "", "***"))
    end for
    if config.redactKeys.count() = 0 then return redactor

    quoted = []
    for each key in config.redactKeys
        redactor.keys[key] = true
        quoted.push("\Q" + key + "\E")
    end for
    names = "(" + quoted.join("|") + ")"
    ' JSON string value, also in JSON nested in a string: up to the closing quote, which has as
    ' many backslashes as the opening one, or to the end of the text when there is none.
    redactor.rules.push(RemoteLogger_redactRule("(" + names + "(\\*)""\s*:\s*\3"")(.*?)(?:(?<!\\)(?=\3"")|$)", "is", "\1***"))
    ' JSON number, boolean or null.
    redactor.rules.push(RemoteLogger_redactRule("(" + names + "\\*""\s*:\s*)(?![\s""\\\[{])[^\s"",}\]\\]+", "i", "\1***"))
    ' key=value and key: value, as in query strings and headers. A secret can hold quotes, so a
    ' quote ends the value only where it can close one: the quote that opened it, before a space,
    ' the end or another ". After a " the JSON marks , : } ] count too.
    closes = "(?:\s|$|\\*""|(?<="")[,:}\]])"
    ' key="value", key='value'. In 'key: ' the second quote closes the
    ' first and the value is empty, but only at the end or before a quote or an option such as -d.
    redactor.rules.push(RemoteLogger_redactRule("((?:(\\*[""'])|(?<![""']))" + names + "\s*[=:]\s*(?!\2(?:\s*$|\s+(?:-|\\*[""'])))(\\*[""']))(?:(?!(?<!\\)\4" + closes + ")[^\r\n])++", "i", "\1***"))
    ' This rule and the next also stop at | and the next query parameter, unless a backslash is before it.
    char = "(?:\\[^""'\r\n]|(?!&[A-Za-z_][\w.-]*=)[^|\r\n])"
    ' "key: value", 'key: value'.
    redactor.rules.push(RemoteLogger_redactRule("((\\*[""'])" + names + "\s*[=:]\s*+)(?!\\*[""'])(?:(?!(?<!\\)\2" + closes + ")" + char + ")++", "i", "\1***"))
    ' No quote around either: only a " that ends a surrounding JSON string can end the value.
    redactor.rules.push(RemoteLogger_redactRule("((?<![""'])" + names + "\s*[=:]\s*+)(?!\\*[""'])(?:(?!\\*""(?:\s*[,:}\]]|$))" + char + ")++", "i", "\1***"))
    return redactor
end function

' An invalid pattern masks all text: visible at once, where skipping it would leak in silence.
function RemoteLogger_redactRule(pattern as string, flags as string, replacement as string) as object
    regex = CreateObject("roRegex", pattern, flags)
    if regex = invalid
        print "RemoteLogger: invalid redaction pattern, so all text is masked: "; pattern
        return { regex: CreateObject("roRegex", "[\s\S]+", ""), replacement: "***" }
    end if
    return { regex: regex, replacement: replacement }
end function

' A masked copy of value; value itself is not changed.
function RemoteLogger_redactValue(value as dynamic, depth as integer, redactor as object) as dynamic
    if GetInterface(value, "ifString") <> invalid
        for each rule in redactor.rules
            value = rule.regex.replaceAll(value, rule.replacement)
        end for
        return value
    end if
    kind = type(value)
    ' RemoteLogger_safeData replaces anything nested deeper than 8 later, so it is never sent.
    if depth > 8 or (kind <> "roAssociativeArray" and kind <> "roArray") then return value
    if kind = "roArray"
        copy = []
        for each item in value
            copy.push(RemoteLogger_redactValue(item, depth + 1, redactor))
        end for
        return copy
    end if
    copy = {}
    for each key in value
        if redactor.keys.doesExist(key)
            copy[key] = "***"
        else
            copy[key] = RemoteLogger_redactValue(value[key], depth + 1, redactor)
        end if
    end for
    return copy
end function

' The only way entries leave the queue, so none is sent unmasked. Masking comes before any
' truncation, which could cut a secret so that a pattern no longer matches it.
function RemoteLogger_takeEntries(q as object, max as integer, redactor as dynamic) as object
    entries = RemoteLogger_queueTake(q, max)
    if redactor = invalid then return entries
    for each entry in entries
        entry.msg = RemoteLogger_redactValue(entry.msg, 1, redactor)
        entry.tag = RemoteLogger_redactValue(entry.tag, 1, redactor)
        entry.data = RemoteLogger_redactValue(entry.data, 1, redactor)
    end for
    return entries
end function
