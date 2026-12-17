use framework "AppKit"
use scripting additions

-- Run independently so quitting the host cannot interrupt the restart.
on run argv
    set appPath to item 1 of argv
    set runningApps to current application's NSRunningApplication's runningApplicationsWithBundleIdentifier:"com.SilverMarcs.DiffsT3"
    repeat with runningApp in runningApps
        runningApp's terminate()
        repeat 300 times
            if runningApp's isTerminated() as boolean then exit repeat
            delay 0.1
        end repeat
        if not (runningApp's isTerminated() as boolean) then error "Diffs T3 is still running."
    end repeat
    do shell script "/usr/bin/open " & quoted form of appPath
end run
