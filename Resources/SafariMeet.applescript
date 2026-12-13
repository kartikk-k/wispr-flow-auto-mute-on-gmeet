on run argv
    set pageScript to item 1 of argv
    set outcomes to {}
    if application id "com.apple.Safari" is not running then return "closed"
    with timeout of 4 seconds
        tell application id "com.apple.Safari"
            repeat with w in windows
                try
                    repeat with t in (every tab of w whose URL starts with "https://meet.google.com/")
                        set end of outcomes to (do JavaScript pageScript in t) as text
                    end repeat
                on error messageText number errorCode
                    if errorCode is not in {-1728, -1719} then error messageText number errorCode
                    set end of outcomes to "changed"
                end try
            end repeat
        end tell
    end timeout
    set AppleScript's text item delimiters to ","
    return outcomes as text
end run
