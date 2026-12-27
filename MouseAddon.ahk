#Requires AutoHotkey v2.0
#SingleInstance Force

; 初期設定
TraySetIcon(A_ScriptDir "\src\icon_160672_256.png")
CoordMode("Mouse", "Screen")
SendMode("Event")
SetMouseDelay(0)

SCROLL_INTERVAL := 50
DRAG_THRESHOLD := 5
DRAG_CHECK_INTERVAL := 10

; idle / activating / pending / wheel / drag / cancelled
rightMode := "idle"
rightWindow := 0
rightNextWindow := 0
rightTabDeadline := 0
rightWheelQueue := []
OnExit(ReleaseMouse)

; マウス操作拡張の対象アプリケーション（ホワイトリスト）
GroupAdd("AllowedApps", "ahk_exe chrome.exe")
GroupAdd("AllowedApps", "ahk_exe firefox.exe")
GroupAdd("AllowedApps", "ahk_exe opera.exe")
GroupAdd("AllowedApps", "ahk_exe msedge.exe")
GroupAdd("AllowedApps", "ahk_exe explorer.exe")
GroupAdd("AllowedApps", "ahk_exe eclipse.exe")
GroupAdd("AllowedApps", "ahk_exe Code.exe")
GroupAdd("AllowedApps", "ahk_exe sakura.exe")

#HotIf WinActive("ahk_group AllowedApps")

; 水平スクロール
XButton1::ScrollHorizontal("XButton1", "WheelRight")
XButton2::ScrollHorizontal("XButton2", "WheelLeft")

; 右ボタンはカーソル下の対象ウィンドウで有効化
#HotIf CanStartRightButton()
*RButton::HandleRightButton()

; 操作中のボタン解放はフォーカスが変わっても捕捉する
#HotIf rightMode != "idle"
*RButton Up::return

; フォーカス処理中もホイール入力を受け付ける
#HotIf CanSwitchTab()
*WheelDown::SwitchTab("^{Tab}")
*WheelUp::SwitchTab("^+{Tab}")
#HotIf

; 緊急終了：Ctrl + Alt + F12
^!F12::ExitApp()

; 水平スクロール処理
ScrollHorizontal(button, direction) {
    global SCROLL_INTERVAL

    while (GetKeyState(button, "P") && WinActive("ahk_group AllowedApps")) {
        Send("{" direction "}")
        Sleep(SCROLL_INTERVAL)
    }
}

; カーソル下のウィンドウがホワイトリスト対象か確認
GetAllowedMouseWindow() {
    MouseGetPos(, , &hwnd)
    if (hwnd && WinExist("ahk_id " hwnd " ahk_group AllowedApps")) {
        return hwnd
    }
    return 0
}

; タスクバーとメニューでは押下から解放まで標準の右ボタン操作を通す。
CanStartRightButton() {
    hwnd := GetAllowedMouseWindow()
    return hwnd && !IsTaskbarWindow(hwnd) && !IsContextMenuActive(hwnd)
}

IsTaskbarWindow(hwnd) {
    ; 子要素でも親をたどり、通常のエクスプローラーとは区別する。
    root := DllCall("User32\GetAncestor", "Ptr", hwnd, "UInt", 2, "Ptr")  ; GA_ROOT
    if !root {
        return true
    }
    try {
        className := WinGetClass(root)
        return className = "Shell_TrayWnd" || className = "Shell_SecondaryTrayWnd"
    } catch TargetError {
        ; 判定中に対象が閉じた場合も押下を捕捉しない。
        return true
    }
}

IsContextMenuActive(hwnd) {
    ; 先頭は cbSize と flags、その後に HWND が 6 個と RECT が続く。
    static info := Buffer(8 + 6 * A_PtrSize + 16, 0)
    NumPut("UInt", info.Size, info)
    thread := DllCall("User32\GetWindowThreadProcessId", "Ptr", hwnd, "Ptr", 0, "UInt")
    if !thread || !DllCall("User32\GetGUIThreadInfo", "UInt", thread, "Ptr", info, "Int") {
        return false
    }
    ; GUI_INMENUMODE / GUI_SYSTEMMENUMODE / GUI_POPUPMENUMODE
    if (NumGet(info, 4, "UInt") & 0x1C) {
        return true
    }

    ; Chromium などの自前メニューはネイティブのメニューフラグを立てない。
    capture := NumGet(info, 8 + 2 * A_PtrSize, "Ptr")
    if !capture {
        return false
    }
    capturedPopup := DllCall("User32\GetAncestor", "Ptr", capture, "UInt", 2, "Ptr")  ; GA_ROOT
    owner := GetMenuPopupOwner(capturedPopup)
    ; サブメニューは同じ所有元の別ポップアップになることがある。
    return owner && (hwnd = capturedPopup || GetMenuPopupOwner(hwnd) = owner)
}

GetMenuPopupOwner(hwnd) {
    if !hwnd {
        return 0
    }
    style := DllCall("User32\GetWindowLongW", "Ptr", hwnd, "Int", -16, "UInt")  ; GWL_STYLE
    if !(style & 0x80000000) {  ; WS_POPUP
        return 0
    }
    exStyle := DllCall("User32\GetWindowLongW", "Ptr", hwnd, "Int", -20, "UInt")  ; GWL_EXSTYLE
    ; メニューのポップアップは所有元を持ち、アクティブ化しないツールウィンドウ。
    if ((exStyle & 0x08000080) != 0x08000080) {  ; WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW
        return 0
    }
    return DllCall("User32\GetWindow", "Ptr", hwnd, "UInt", 4, "Ptr")  ; GW_OWNER
}

; ホイール入力の受付条件
CanSwitchTab() {
    global rightMode, rightWindow

    if (!rightWindow || !GetKeyState("RButton", "P")) {
        return false
    }
    if (rightMode = "activating") {
        return true
    }
    return (rightMode = "pending" || rightMode = "wheel") && IsTabWindowActive()
}

; サクラエディタはタブごとに別のトップレベルウィンドウを持つ。
; 直前の操作で指定したタブの HWND に限って、フォーカスの移動を許可する。
IsTabWindowActive() {
    global rightWindow, rightNextWindow, rightMode
    return WinActive("ahk_id " rightWindow)
        || (rightMode = "wheel" && rightNextWindow && (WinActive("ahk_id " rightNextWindow) || !WinExist("A")))
}

; フォーカスの切り替え中もホイールを順番に受け付ける。
ProcessTabQueue() {
    global rightWindow, rightNextWindow, rightTabDeadline, rightWheelQueue, rightMode

    if (rightNextWindow) {
        if WinActive("ahk_id " rightNextWindow) {
            rightWindow := rightNextWindow
            rightNextWindow := 0
        } else if ((WinActive("ahk_id " rightWindow) || !WinExist("A")) && A_TickCount < rightTabDeadline) {
            ; サクラエディタは切り替え途中にアクティブ HWND が一時的に 0 になる。
            return
        } else {
            rightMode := "cancelled"
        }
    }

    while (rightMode = "wheel" && rightWheelQueue.Length && WinActive("ahk_id " rightWindow)) {
        shortcut := rightWheelQueue.RemoveAt(1)
        rightNextWindow := GetSakuraTabTarget(rightWindow, shortcut)
        ; タブ情報の取得中にフォーカスが変わった場合もキーを送らない。
        if !WinActive("ahk_id " rightWindow) {
            break
        }
        SendInput(shortcut)
        if (rightNextWindow) {
            rightTabDeadline := A_TickCount + 500
            SetTimer(CheckTabTransition, 10)
            return
        }
    }

    rightNextWindow := 0
    rightWheelQueue := []
    SetTimer(CheckTabTransition, 0)
}

CheckTabTransition() {
    Critical("On")
    ProcessTabQueue()
    Critical("Off")
}

; サクラエディタのタブコントロールには各編集ウィンドウの HWND が
; TCITEM.lParam に保持されている。別グループへのフォーカス移動は許可しない。
GetSakuraTabTarget(hwnd, shortcut) {
    try {
        if (WinGetProcessName(hwnd) != "sakura.exe" || !InStr(WinGetClass(hwnd), "TextEditorWindow", true)) {
            return 0
        }
        tab := ControlGetHwnd("SysTabControl321", hwnd)
        count := SendMessage(0x1304, 0, 0, tab, , , , , 100)  ; TCM_GETITEMCOUNT
        selected := SendMessage(0x130B, 0, 0, tab, , , , , 100)  ; TCM_GETCURSEL
        if (count < 2 || selected < 0 || selected >= count) {
            return 0
        }
        if (ReadSakuraTabHwnd(tab, selected) != hwnd) {
            return 0
        }
        direction := shortcut = "^{Tab}" ? 1 : -1
        index := Mod(selected + direction + count, count)
        target := ReadSakuraTabHwnd(tab, index)
        if (target && target != hwnd && WinGetProcessName(target) = "sakura.exe"
            && WinGetClass(target) = WinGetClass(hwnd)) {
            return target
        }
    } catch {
        ; タブ情報を取得できない場合は従来の HWND 判定を維持する。
    }
    return 0
}

ReadSakuraTabHwnd(tab, index) {
    pid := WinGetPID(tab)
    ; PROCESS_QUERY_INFORMATION | PROCESS_VM_OPERATION | PROCESS_VM_READ | PROCESS_VM_WRITE
    process := DllCall("OpenProcess", "UInt", 0x438, "Int", false, "UInt", pid, "Ptr")
    if !process {
        return 0
    }
    remote := 0
    try {
        if !DllCall("IsWow64Process", "Ptr", process, "Int*", &wow64 := 0) {
            return 0
        }
        ; TCITEMW の lParam オフセットは対象プロセスのビット数に依存する。
        pointerSize := A_Is64bitOS && !wow64 ? 8 : 4
        if (pointerSize > A_PtrSize) {
            return 0
        }
        offset := pointerSize = 8 ? 32 : 24
        item := Buffer(offset + pointerSize, 0)
        NumPut("UInt", 0x8, item)  ; TCIF_PARAM
        remote := DllCall("VirtualAllocEx", "Ptr", process, "Ptr", 0, "UPtr", item.Size,
            "UInt", 0x3000, "UInt", 0x04, "Ptr")  ; MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE
        if !remote || !DllCall("WriteProcessMemory", "Ptr", process, "Ptr", remote,
            "Ptr", item, "UPtr", item.Size, "Ptr", 0) {
            return 0
        }
        ; TCM_GETITEMW。タイムアウト後に受信側が書き込む可能性がある。
        try {
            if !SendMessage(0x133C, index, remote, tab, , , , , 100) {
                return 0
            }
        } catch {
            ; 遅延した書き込みによる破損を避けるため、領域は対象プロセスの終了まで残す。
            remote := 0
            return 0
        }
        if !DllCall("ReadProcessMemory", "Ptr", process, "Ptr", remote,
            "Ptr", item, "UPtr", item.Size, "Ptr", 0) {
            return 0
        }
        return NumGet(item, offset, pointerSize = 8 ? "UInt64" : "UInt")
    } finally {
        if remote {
            DllCall("VirtualFreeEx", "Ptr", process, "Ptr", remote, "UPtr", 0, "UInt", 0x8000)
        }
        DllCall("CloseHandle", "Ptr", process)
    }
}

; 右クリック・ドラッグ処理
HandleRightButton() {
    global rightMode, rightWindow, rightNextWindow, rightWheelQueue, DRAG_THRESHOLD, DRAG_CHECK_INTERVAL

    Critical("On")
    startWindow := GetAllowedMouseWindow()
    MouseGetPos(&startX, &startY)
    rightWindow := startWindow
    rightNextWindow := 0
    rightWheelQueue := []
    rightMode := startWindow ? "activating" : "cancelled"
    Critical("Off")

    ; フォーカス処理中はホイール入力の割り込みを許可する
    Sleep(-1)
    if (startWindow) {
        try {
            if (!WinActive("ahk_id " startWindow)) {
                WinActivate("ahk_id " startWindow)
            }
        } catch {
            ; 取得失敗時は下のアクティブ判定で操作を取り消す
        }
    }

    ; 待機中のホイール入力を状態確定前に処理する
    Sleep(-1)
    Critical("On")
    if (startWindow && WinActive("ahk_id " startWindow)) {
        rightMode := rightWheelQueue.Length ? "wheel" : "pending"

        ; 対象がアクティブになってから保存した操作を順番に実行
        ProcessTabQueue()
    } else {
        rightMode := "cancelled"
        rightWheelQueue := []
    }
    Critical("Off")
    Sleep(-1)

    ; 右ボタン押下中かつ判定待ちの間のみ繰り返す
    while (GetKeyState("RButton", "P") && rightMode = "pending" && WinActive("ahk_id " startWindow)) {
        MouseGetPos(&currentX, &currentY)
        distanceX := Abs(currentX - startX)
        distanceY := Abs(currentY - startY)

        if (distanceX >= DRAG_THRESHOLD || distanceY >= DRAG_THRESHOLD) {
            Critical("On")
            if (rightMode = "pending" && GetKeyState("RButton", "P") && WinActive("ahk_id " startWindow)) {
                rightMode := "drag"
                MouseMove(startX, startY, 0)
                Click("Right Down")
                MouseMove(currentX, currentY, 0)
            }
            Critical("Off")
        }

        Sleep(DRAG_CHECK_INTERVAL)
    }

    ; 操作判定中に別ウィンドウへ移動した場合はクリックを取り消す
    if (rightMode = "pending" && !WinActive("ahk_id " startWindow)) {
        rightMode := "cancelled"
    }

    ; 物理的な右ボタンの解放を待つ
    KeyWait("RButton")
    Sleep(-1)
    ; 解放前に受付済みのホイールは、切り替え完了後に順次処理する。
    while (rightMode = "wheel" && rightWheelQueue.Length) {
        Sleep(10)
    }

    Critical("On")
    if (rightMode = "pending" && WinActive("ahk_id " startWindow)) {
        ; 通常の右クリック
        Click("Right")
    } else if (rightMode = "drag") {
        ; ドラッグ終了
        Click("Right Up")
    }
    ; wheel の場合は右クリックを送信しない
    rightMode := "idle"
    rightWindow := 0
    rightNextWindow := 0
    rightWheelQueue := []
    SetTimer(CheckTabTransition, 0)
    Critical("Off")
}

; タブ切り替え処理
SwitchTab(shortcut) {
    global rightMode, rightWindow, rightWheelQueue

    Critical("On")
    if (rightWindow && rightMode = "activating") {
        ; フォーカス完了まではキーを送信せず、操作だけ保存する
        rightWheelQueue.Push(shortcut)
    } else if (rightWindow && IsTabWindowActive() && (rightMode = "pending" || rightMode = "wheel")) {
        ; 受付条件を満たした入力は、ボタン解放直後でも取り消さない
        rightMode := "wheel"
        rightWheelQueue.Push(shortcut)
        ProcessTabQueue()
    }
    Critical("Off")
}

; 終了時に右ボタンを解放
ReleaseMouse(exitReason, exitCode) {
    global rightMode

    if (rightMode = "drag") {
        Click("Right Up")
    }
}
