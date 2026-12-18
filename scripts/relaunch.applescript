use framework "AppKit"
use scripting additions

-- Run independently so quitting the host cannot interrupt the restart.
on run argv
    set appPath to item 1 of argv
    set runningApps to current application's NSRunningApplication's runningApplicationsWithBundleIdentifier:"com.SilverMarcs.DiffsT3"
    repeat with runningApp in runningApps
        set appPID to runningApp's processIdentifier() as text
        runningApp's terminate()
        -- NSRunningApplication can cache isTerminated while osascript waits.
        do shell script "for i in $(seq 1 300); do kill -0 " & appPID & " 2>/dev/null || exit 0; sleep 0.1; done; exit 1"
    end repeat
    do shell script "/usr/bin/open " & quoted form of appPath
end run
