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

; メニューが入力を受けている間は右ボタンをアプリへ通す。
CanStartRightButton() {
    hwnd := GetAllowedMouseWindow()
    return hwnd && !IsContextMenuActive(hwnd)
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
    return (rightMode = "pending" || rightMode = "wheel") && WinActive("ahk_id " rightWindow)
}

; 右クリック・ドラッグ処理
HandleRightButton() {
    global rightMode, rightWindow, rightWheelQueue, DRAG_THRESHOLD, DRAG_CHECK_INTERVAL

    Critical("On")
    startWindow := GetAllowedMouseWindow()
    MouseGetPos(&startX, &startY)
    rightWindow := startWindow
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
        for shortcut in rightWheelQueue {
            if (WinActive("ahk_id " startWindow)) {
                SendInput(shortcut)
            }
        }
    } else {
        rightMode := "cancelled"
    }
    rightWheelQueue := []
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
    rightWheelQueue := []
    Critical("Off")
}

; タブ切り替え処理
SwitchTab(shortcut) {
    global rightMode, rightWindow, rightWheelQueue

    Critical("On")
    if (rightWindow && rightMode = "activating") {
        ; フォーカス完了まではキーを送信せず、操作だけ保存する
        rightWheelQueue.Push(shortcut)
    } else if (rightWindow && WinActive("ahk_id " rightWindow) && (rightMode = "pending" || rightMode = "wheel")) {
        ; 受付条件を満たした入力は、ボタン解放直後でも取り消さない
        rightMode := "wheel"
        SendInput(shortcut)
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
