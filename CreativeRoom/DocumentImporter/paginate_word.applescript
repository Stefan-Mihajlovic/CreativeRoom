on run argv
    set src to POSIX file (item 1 of argv)
    set copyName to item 2 of argv
    set dest to item 3 of argv
    with timeout of 120 seconds
        tell application id "com.microsoft.Word"
            -- Resolve macOS Automation permission before opening a temporary document.
            count documents
            open src read only true add to recent files false confirm conversions false
            repeat 100 times
                if exists document copyName then exit repeat
                delay 0.1
            end repeat
            set staged to document copyName
            try
                save as staged file name dest file format format PDF add to recent files false
            on error errMsg number errNo
                try
                    close staged saving no
                end try
                error errMsg number errNo
            end try
            close staged saving no
        end tell
    end timeout
end run
