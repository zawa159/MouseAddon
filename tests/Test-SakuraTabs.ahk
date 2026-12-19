#Requires AutoHotkey v2.0
#SingleInstance Force
SetTitleMatchMode(2)
DetectHiddenWindows(true)
CoordMode("Mouse", "Screen")
SetWinDelay(-1)
SetMouseDelay(-1)

if (A_Args.Length < 1) {
    MsgBox("Usage: Test-SakuraTabs.ahk <sakura.exe> [MouseAddon.ahk] [baseline]")
    ExitApp(2)
}
editor := A_Args[1]
source := A_Args.Length >= 2 ? A_Args[2] : A_ScriptDir "\..\MouseAddon.ahk"
baseline := A_Args.Length >= 3 && A_Args[3] = "baseline"
SplitPath(A_ScriptDir, , &repo)
folder := repo "\.local\sakura-regression-" A_Now "-" A_TickCount
DirCreate(folder)
report := folder "\result.txt"
sentLog := folder "\sent.txt"
mapping := 0
keys := 0
addonPID := 0
windows := []
outside := Gui(, "MouseAddon outside test")
initialFocus := WinExist("A")
MouseGetPos(&initialX, &initialY)

try {
    ; Isolate the installed editor and its settings from normal use.
    if ProcessExist("sakura.exe") {
        throw Error("Close existing Sakura Editor instances before the test.")
    }
    exe := folder "\sakura.exe"
    FileCopy(editor, exe)
    SplitPath(editor, , &editorDir)
    if FileExist(editorDir "\bregonig.dll") {
        FileCopy(editorDir "\bregonig.dll", folder "\bregonig.dll")
    }
    FileAppend("[Settings]`r`nMultiUser=0`r`n", folder "\sakura.exe.ini", "CP0")
    FileAppend("[Common]`r`nbDispTabWnd=1`r`nbDispTabWndMultiWin=0`r`nbTaskTrayStay=0`r`n", folder "\sakura.ini", "CP0")
    Loop 5 {
        name := "MouseAddon-tab" A_Index ".txt"
        FileAppend("Test document " A_Index, folder "\" name)
        group := A_Index <= 3 ? 1 : 2
        Run('"' exe '" -GROUP=' group ' "' folder "\" name '"')
        hwnd := WinWait(name " ahk_exe " exe, , 5)
        if !hwnd {
            throw Error("Could not open " name)
        }
        windows.Push(hwnd)
        Sleep(300)
    }
    for hwnd in windows {
        FileAppend(Format("hwnd={} pid={} title={}`n", hwnd, WinGetPID(hwnd), WinGetTitle(hwnd)), report)
    }

    ; The test copy uses synthetic input and a shared physical-key state,
    ; following Compare-MouseAddon.ps1. The real window and key-send logic runs.
    mappingName := "Local\MouseAddonSakuraTest-" DllCall("GetCurrentProcessId")
    mapping := DllCall("CreateFileMappingW", "Ptr", -1, "Ptr", 0, "UInt", 4,
        "UInt", 0, "UInt", 8, "WStr", mappingName, "Ptr")
    keys := DllCall("MapViewOfFile", "Ptr", mapping, "UInt", 6, "UInt", 0, "UInt", 0, "UPtr", 8, "Ptr")
    if !keys {
        throw Error("Could not create test key state.")
    }

    text := FileRead(source, "UTF-8")
    text := RegExReplace(text, 'm)(?:^GroupAdd\("AllowedApps", [^\r\n]+\r?\n)+',
        'GroupAdd("AllowedApps", "ahk_exe ' exe '")`n', &replacements)
    if replacements != 1 {
        throw Error("Could not isolate the allowlist.")
    }
    text := StrReplace(text, 'OnExit(ReleaseMouse)', 'OnExit(ReleaseMouse)`n'
        'testMapping := DllCall("OpenFileMappingW", "UInt", 6, "Int", 0, "WStr", "' mappingName '", "Ptr")`n'
        'testKeys := DllCall("MapViewOfFile", "Ptr", testMapping, "UInt", 6, "UInt", 0, "UInt", 0, "UPtr", 8, "Ptr")`n')
    text := StrReplace(text, 'GetKeyState("RButton", "P")', 'TestRightDown()')
    text := StrReplace(text, 'KeyWait("RButton")', 'while TestRightDown()`n        Sleep(1)')
    text := StrReplace(text, 'HandleRightButton() {', 'HandleRightButton() {`n    global testKeys')
    text := StrReplace(text, '    rightWindow := startWindow', '    NumPut("UInt", 1, testKeys, 4)`n    rightWindow := startWindow')
    text := StrReplace(text, '    rightMode := "idle"', '    rightMode := "idle"`n    NumPut("UInt", 0, testKeys, 4)')
    text := StrReplace(text, 'SendInput(shortcut)', 'TestSendTab(shortcut)')
    text .= '`nTestRightDown() {`n    global testKeys`n    return NumGet(testKeys, 0, "UInt") != 0`n}`n'
    text .= '`nTestSendTab(shortcut) {`n    FileAppend(WinExist("A") " " shortcut Chr(10), "' sentLog '")`n    SendInput(shortcut)`n}`n'
    DirCopy(A_ScriptDir "\..\src", folder "\src")
    testScript := folder "\MouseAddon.test.ahk"
    FileAppend(text, testScript, "UTF-8")
    Run('"' A_AhkPath '" /ErrorStdOut "' testScript '"', , , &addonPID)
    Sleep(600)

    ; Separate the two tab groups on the desktop.
    width := Floor(A_ScreenWidth / 2) - 40
    height := Min(A_ScreenHeight - 100, 520)
    WinMove(20, 40, width, height, windows[3])
    WinMove(width + 40, 40, width, height, windows[5])
    outside.AddText(, "Outside the allowlist")
    outside.Show("x20 y" height+55 " w220 h80")

    if baseline {
        Gesture("baseline-forward", 3, [1, 1, 1], 40, 220, 1)
    } else {
        Gesture("forward", 3, [1, 1, 1], 40, 220)
        Gesture("backward", 3, [-1, -1, -1], 40, 220)
        Gesture("rapid-forward", 3, [1, 1, 1, 1, 1, 1], 10, 10)
        Gesture("rapid-backward", 3, [-1, -1, -1, -1, -1, -1], 10, 10)
        Gesture("rapid-alternating", 3, [1, -1, 1, -1], 10, 10)
        Gesture("inactive", 3, [1, 1, 1], 0, 8, , 5)
        CheckFocusChange(3, 5, "different-Sakura-group")
        CheckFocusChange(1, outside.Hwnd, "outside-allowlist")
    }
    FileAppend("PASS`n", report)
} catch as err {
    FileAppend("FAIL " err.Message "`n" err.Stack "`n", report)
} finally {
    if keys {
        if NumGet(keys, 0, "UInt") {
            NumPut("UInt", 0, keys)
            DllCall("mouse_event", "UInt", 16, "UInt", 0, "UInt", 0, "UInt", 0, "UPtr", 0)
        }
    }
    if addonPID && ProcessExist(addonPID) {
        ProcessClose(addonPID)
    }
    ; Close only the editor copy created by this test.
    if IsSet(exe) {
        for hwnd in WinGetList("ahk_exe " exe) {
            try WinClose(hwnd)
        }
    }
    outside.Destroy()
    if keys {
        DllCall("UnmapViewOfFile", "Ptr", keys)
    }
    if mapping {
        DllCall("CloseHandle", "Ptr", mapping)
    }
    MouseMove(initialX, initialY, 0)
    if initialFocus && WinExist(initialFocus) {
        try WinActivate(initialFocus)
    }
}
ExitApp(InStr(FileRead(report), "FAIL") ? 1 : 0)

Activate(hwnd) {
    WinActivate(hwnd)
    if !WinWaitActive(hwnd, , 2) {
        throw Error("Test window did not activate: " hwnd)
    }
}

Guard() {
    global windows, outside
    foreground := WinExist("A")
    if !foreground || foreground = outside.Hwnd {
        return
    }
    for hwnd in windows {
        if foreground = hwnd {
            return
        }
    }
    throw Error("Focus left the isolated test windows.")
}

MoveToTab(index) {
    global windows
    hwnd := windows[index]
    WinGetPos(&x, &y, , , hwnd)
    MouseMove(x + 150, y + 180, 0)
    MouseGetPos(, , &underMouse)
    if underMouse != hwnd {
        throw Error("Test tab is covered: " index)
    }
}

Right(down) {
    global keys
    Guard()
    NumPut("UInt", down ? 1 : 0, keys)
    DllCall("mouse_event", "UInt", down ? 8 : 16, "UInt", 0, "UInt", 0, "UInt", 0, "UPtr", 0)
}

Wheel(direction) {
    Guard()
    DllCall("mouse_event", "UInt", 0x800, "UInt", 0, "UInt", 0, "Int", -120 * direction, "UPtr", 0)
}

SentLines() {
    global sentLog
    return FileExist(sentLog) ? StrSplit(Trim(FileRead(sentLog), "`r`n"), "`n", "`r") : []
}

WaitIdle() {
    global keys
    deadline := A_TickCount + 4000
    while NumGet(keys, 4, "UInt") && A_TickCount < deadline {
        Sleep(10)
    }
    if NumGet(keys, 4, "UInt") {
        throw Error("Gesture did not finish.")
    }
    Sleep(300)
}

Gesture(label, start, directions, lead, interval, sentCount := -1, active := 0) {
    global windows, report
    sentCount := sentCount < 0 ? directions.Length : sentCount
    active := active ? active : start
    Activate(windows[start])
    MoveToTab(start)
    if active != start {
        Activate(windows[active])
        MoveToTab(start)
    }
    before := SentLines().Length
    Right(true)
    Sleep(lead)
    for direction in directions {
        Wheel(direction)
        Sleep(interval)
    }
    Right(false)
    WaitIdle()
    lines := SentLines()
    current := start
    actual := lines.Length - before
    if actual != sentCount {
        throw Error(label ": sent " actual " expected " sentCount)
    }
    Loop sentCount {
        direction := directions[A_Index]
        expected := windows[current] " " (direction = 1 ? "^{Tab}" : "^+{Tab}")
        if lines[before + A_Index] != expected {
            throw Error(label ": unexpected key recipient/order: " lines[before + A_Index] " expected " expected)
        }
        current := Mod(current - 1 + direction + 3, 3) + 1
    }
    if !WinActive(windows[current]) {
        throw Error(label ": unexpected final tab.")
    }
    FileAppend(label ": " actual "/" directions.Length " keys, final tab " current "`n", report)
}

CheckFocusChange(start, destination, label) {
    global windows, outside, report
    Activate(windows[start])
    MoveToTab(start)
    before := SentLines().Length
    Right(true)
    Sleep(40)
    Wheel(1)
    next := Mod(start, 3) + 1
    if !WinWaitActive(windows[next], , 2) {
        throw Error(label ": first switch failed.")
    }
    target := destination = outside.Hwnd ? destination : windows[destination]
    Activate(target)
    Sleep(30)
    Wheel(1)
    Wheel(-1)
    Right(false)
    WaitIdle()
    if SentLines().Length != before + 1 || !WinActive(target) {
        throw Error(label ": key sent to unrelated window.")
    }
    FileAppend(label ": no additional keys`n", report)
}
