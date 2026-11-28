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

; idle / pending / wheel / drag / cancelled
rightMode := "idle"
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

; 右ボタンの物理入力を制御
*RButton::HandleRightButton()

; 操作中のボタン解放はフォーカスが変わっても捕捉する
#HotIf WinActive("ahk_group AllowedApps") || rightMode != "idle"
*RButton Up::return

; 右ボタン押下中のタブ切り替え
#HotIf WinActive("ahk_group AllowedApps") && GetKeyState("RButton", "P") && (rightMode = "pending" || rightMode = "wheel")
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

; 右クリック・ドラッグ処理
HandleRightButton() {
    global rightMode, DRAG_THRESHOLD, DRAG_CHECK_INTERVAL

    Critical("On")
    startWindow := WinActive("ahk_group AllowedApps")
    if (!startWindow) {
        Critical("Off")
        KeyWait("RButton")
        return
    }
    MouseGetPos(&startX, &startY)
    rightMode := "pending"
    Critical("Off")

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
    Critical("Off")
}

; タブ切り替え処理
SwitchTab(shortcut) {
    global rightMode

    Critical("On")
    if (WinActive("ahk_group AllowedApps") && GetKeyState("RButton", "P") && (rightMode = "pending" || rightMode = "wheel")) {
        rightMode := "wheel"
        Send(shortcut)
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
