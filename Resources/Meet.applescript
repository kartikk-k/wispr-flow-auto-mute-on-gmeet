on run argv
    set pageScript to item 1 of argv
    set outcomes to {}
    if application id "com.google.Chrome" is not running then return "closed"
    with timeout of 5 seconds
        tell application id "com.google.Chrome"
            set windowIDs to id of every window
            repeat with windowID in windowIDs
                try
                    set w to window id (contents of windowID)
                    set tabIDs to id of (every tab of w whose URL starts with "https://meet.google.com/")
                    repeat with tabID in tabIDs
                        try
                            set t to tab id (contents of tabID) of w
                            set end of outcomes to (execute t javascript pageScript) as text
                        on error messageText number errorCode
                            if errorCode is not in {-1728, -1719} then error messageText number errorCode
                            set end of outcomes to "changed"
                        end try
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
