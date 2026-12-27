param(
    [ValidateSet('Baseline','Candidate','Both')]
    [string]$Mode = 'Both',
    [string]$Baseline = 'd96ead6',
    [string]$AutoHotkey = (Join-Path $env:ProgramFiles 'AutoHotkey/v2/AutoHotkey64.exe'),
    [ValidateRange(1, 30)]
    [int]$Repeats = 5,
    [ValidateRange(1, 120)]
    [int]$IdleSeconds = 10
)

$ErrorActionPreference = 'Stop'
if (!(Test-Path -LiteralPath $AutoHotkey -PathType Leaf)) { throw 'AutoHotkey v2 executable was not found.' }
$repo = Split-Path -Parent $PSScriptRoot
$runDirectory = (New-Item -ItemType Directory -Path (Join-Path $repo ('.local/regression-' + [Guid]::NewGuid().ToString('N'))) -Force).FullName
Add-Type -Path (Join-Path $PSScriptRoot 'MouseAddonFixture.cs') -ReferencedAssemblies 'System.Windows.Forms','System.Drawing','System.Core'
$mapping = "Local\MouseAddonRegression-$PID"
$fixture = [MouseAddonFixture]::new($mapping)

function New-TestCopy([string]$Source, [string]$Label) {
    $folder = (New-Item -ItemType Directory -Path (Join-Path $runDirectory $Label)).FullName
    Copy-Item -LiteralPath (Join-Path $repo 'src') -Destination $folder -Recurse
    $allowed = @($fixture.WindowA, $fixture.WindowB, $fixture.Popup) | ForEach-Object {
        'GroupAdd("AllowedApps", "ahk_id ' + $_ + '")'
    }
    $allowed += 'GroupAdd("AllowedApps", "ahk_class #32768 ahk_pid ' + $PID + '")'
    $groupPattern = '(?m)(?:^GroupAdd\("AllowedApps", [^\r\n]+\r?\n)+'
    if ([regex]::Matches($Source,$groupPattern).Count -ne 1) { throw 'The test allowlist could not be isolated.' }
    $nl = [Environment]::NewLine
    $testCopy = [regex]::Replace($Source, $groupPattern, (($allowed -join $nl) + $nl))
    $adapter = @"
testMapping := DllCall("OpenFileMappingW", "UInt", 6, "Int", 0, "WStr", "$mapping", "Ptr")
testKeys := DllCall("MapViewOfFile", "Ptr", testMapping, "UInt", 6, "UInt", 0, "UInt", 0, "UPtr", 16, "Ptr")
if !testKeys
    ExitApp(102)
"@
    # Use the two allowed forms as taskbars only during the taskbar cases.
    $testCopy = $testCopy.Replace('WinGetClass(root)', 'TestWindowClass(root)')
    $testCopy += @"

TestWindowClass(hwnd) {
    global testKeys
    if NumGet(testKeys, 12, "UInt") {
        if hwnd = $($fixture.WindowA)
            return "Shell_TrayWnd"
        if hwnd = $($fixture.WindowB)
            return "Shell_SecondaryTrayWnd"
    }
    return WinGetClass(hwnd)
}
"@
    # Synthesized input cannot update AutoHotkey's physical state. Adapt only
    # the physical reads and matching wait in the isolated, test-only copies.
    $testCopy = $testCopy.Replace('OnExit(ReleaseMouse)', "OnExit(ReleaseMouse)$nl$adapter$nl")
    $testCopy = $testCopy.Replace('GetKeyState("RButton", "P")', 'TestKeyDown("RButton")')
    $testCopy = $testCopy.Replace('GetKeyState(button, "P")', 'TestKeyDown(button)')
    $testCopy = $testCopy.Replace('KeyWait("RButton")', 'TestWaitRightUp()')
    $testCopy = $testCopy.Replace('HandleRightButton() {', "HandleRightButton() {$nl    global testKeys")
    $testCopy = $testCopy.Replace('    rightWindow := startWindow', ('    NumPut("UInt", 1, testKeys, 4)' + $nl + '    rightWindow := startWindow'))
    $testCopy = $testCopy.Replace('                rightMode := "drag"', ('                rightMode := "drag"' + $nl + '                NumPut("UInt", 1, testKeys, 8)'))
    $testCopy = $testCopy.Replace('    rightMode := "idle"', ('    rightMode := "idle"' + $nl + '    NumPut("UInt", 0, testKeys, 4)'))
    $testCopy += @'

TestKeyDown(button) {
    global testKeys
    mask := button = "RButton" ? 1 : (button = "XButton1" ? 2 : 4)
    return (NumGet(testKeys, 0, "UInt") & mask) != 0
}

TestWaitRightUp() {
    while TestKeyDown("RButton")
        Sleep(1)
}
'@
    $file = Join-Path $folder 'MouseAddon.test.ahk'
    [IO.File]::WriteAllText($file, $testCopy, [Text.UTF8Encoding]::new($true))
    return $file
}

function Get-Events($Events, [string]$Kind, [string]$Window = '') {
    $Events | Where-Object { $_.Kind -eq $Kind -and (!$Window -or $_.Window -eq $Window) }
}

function Reset-Target([string]$At, [string]$Active = $At) {
    $fixture.Activate($Active)
    $fixture.Move($At, 0, 0)
    $fixture.Delay(30)
    [void]$fixture.Take()
}

function Measure-Gesture([string]$Case, [string]$Target, [string]$Active, [int]$Lead, [int]$Between, [int[]]$Directions) {
    Reset-Target $Target $Active
    $press = $fixture.Right($true)
    $fixture.Delay($Lead)
    $ticks = @(foreach ($direction in $Directions) {
        $fixture.Wheel($direction)
        $fixture.Delay($Between)
    })
    [void]$fixture.Right($false)
    $fixture.Delay(120)
    $fixture.WaitIdle()
    $signals = $fixture.Take()
    $tabs = @(Get-Events $signals 'tab')
    $expected = $Directions | ForEach-Object { -$_ }
    $actual = $tabs | ForEach-Object { $_.Value }
    $correctOrder = (($expected -join ',') -ceq ($actual -join ',')) -and @($tabs | Where-Object Window -ne $Target).Count -eq 0
    $focus = @(Get-Events $signals 'focus' $Target | Select-Object -First 1)
    $latency = if ($correctOrder) { for ($i=0; $i -lt $Directions.Count; $i++) { [MouseAddonFixture]::Milliseconds($tabs[$i].Tick - $ticks[$i]) } }
    [pscustomobject]@{
        Case=$Case; Sent=$Directions.Count; Tabs=$tabs.Count; OrderAndTarget=$correctOrder
        Context=@(Get-Events $signals 'context').Count; Wheel=@(Get-Events $signals 'wheel').Count
        FirstWheelMs=[MouseAddonFixture]::Milliseconds($ticks[0] - $press)
        FocusMs=$(if($focus.Count){[MouseAddonFixture]::Milliseconds($focus[0].Tick - $press)})
        TabMs=@($latency)
    }
}

function Measure-Click([string]$Case, [string]$Target, [int]$Hold, [int]$Distance) {
    Reset-Target $Target
    $fixture.ResetDrag()
    $press = $fixture.Right($true)
    if ($Distance) {
        if ($Target -ne 'outside') { $fixture.WaitRightStarted() }
        $fixture.Delay(18)
        $fixture.MoveByPhysicalPixels($Target, $Distance)
    }
    $fixture.Delay($Hold)
    $release = $fixture.Right($false)
    $fixture.Delay(120)
    $fixture.WaitIdle()
    $signals = $fixture.Take()
    $down = @(Get-Events $signals 'right-down' | Select-Object -First 1)
    $up = @(Get-Events $signals 'right-up' | Select-Object -First 1)
    $menu = @(Get-Events $signals 'context' | Select-Object -First 1)
    [pscustomobject]@{
        Case=$Case; Down=@(Get-Events $signals 'right-down').Count; Up=@(Get-Events $signals 'right-up').Count
        Drag=@(Get-Events $signals 'drag').Count; DragEntered=$fixture.DragEntered; RightLatched=$fixture.LogicalRightDown
        Context=$menu.Count; Tabs=@(Get-Events $signals 'tab').Count
        DownMs=$(if($down.Count){[MouseAddonFixture]::Milliseconds($down[0].Tick - $press)})
        UpMs=$(if($up.Count){[MouseAddonFixture]::Milliseconds($up[0].Tick - $release)})
        ContextMs=$(if($menu.Count){[MouseAddonFixture]::Milliseconds($menu[0].Tick - $release)})
    }
}

function Measure-Taskbar([string]$Target) {
    Reset-Target $Target 'outside'
    $fixture.SimulateTaskbars = $true
    try {
        [void]$fixture.Right($true)
        $fixture.Delay(80)
        $during = $fixture.Take()
        $handled = $fixture.HandlingRight
        [void]$fixture.Right($false)
        $fixture.Delay(120)
        $fixture.WaitIdle()
        $after = $fixture.Take()
        [pscustomobject]@{
            Case="taskbar-$Target"; Handled=$handled; RightLatched=$fixture.LogicalRightDown
            Down=@(Get-Events $during 'right-down' $Target).Count
            Up=@(Get-Events $after 'right-up' $Target).Count
            Context=@(Get-Events $after 'context' $Target).Count
        }
    } finally { $fixture.SimulateTaskbars = $false }
}

function Measure-Popup {
    Reset-Target 'A'
    $fixture.ShowPopup()
    try {
        $fixture.Delay(25)
        $fixture.Move('popup', 0, 0)
        [void]$fixture.Take()
        [void]$fixture.Right($true)
        $fixture.Delay(14)
        [void]$fixture.Wheel(-1)
        $fixture.Delay(14)
        [void]$fixture.Right($false)
        $fixture.Left()
        $fixture.Delay(120)
        $fixture.WaitIdle()
        $signals = $fixture.Take()
        [pscustomobject]@{
            Case='popup'; Down=@(Get-Events $signals 'right-down' 'popup').Count; Up=@(Get-Events $signals 'right-up' 'popup').Count
            Left=@(Get-Events $signals 'left-up' 'popup').Count; Context=@(Get-Events $signals 'context' 'popup').Count
            Wheel=@(Get-Events $signals 'wheel' 'popup').Count; Tabs=@(Get-Events $signals 'tab').Count
        }
    } finally { $fixture.HidePopup() }
}

function Measure-NativeMenu([string]$Close) {
    Reset-Target 'A'
    $fixture.OpenNativeMenu()
    try {
        $fixture.Delay(125)
        $opens = $fixture.Take()
        switch ($Close) {
            'escape' { $fixture.MenuKey(27) }
            'outside-left' { $fixture.Move('B', 0, 0); $fixture.Left() }
            'left' { $fixture.MoveToNativeItem(1); $fixture.Left() }
            'right' { $fixture.MoveToNativeItem(1); [void]$fixture.Right($true); $fixture.Delay(25); [void]$fixture.Right($false) }
            'submenu' { $fixture.MenuKey(40); $fixture.MenuKey(39); $fixture.Delay(125); $fixture.MenuKey(13) }
        }
        $fixture.Delay(125)
        $closes = $fixture.Take()
        $closed = @(Get-Events $closes 'native-return').Count
        if (!$closed) {
            $fixture.CancelNativeMenu()
            $fixture.Delay(150)
            [void]$fixture.Take()
        }
        $all = @($opens) + @($closes)
        [pscustomobject]@{
            Case="native-$Close"; Opens=@(Get-Events $all 'native-popup').Count; Closes=$closed
            Choice=@(Get-Events $all 'native-select' | ForEach-Object Value) -join ','
            Tabs=@(Get-Events $all 'tab').Count
        }
    } finally { $fixture.CancelNativeMenu() }
}

function Measure-Side([int]$Button) {
    Reset-Target 'A'
    $fixture.Side($Button, $true)
    $fixture.Delay(145)
    $fixture.Side($Button, $false)
    $fixture.Delay(120)
    $fixture.WaitIdle()
    $signals = $fixture.Take()
    $values = @(Get-Events $signals 'horizontal' | ForEach-Object Value)
    [pscustomobject]@{Case="side-$Button"; Wheel=$values.Count; Direction=($values -join ','); Tabs=@(Get-Events $signals 'tab').Count}
}

function Run-Version([string]$Label, [string]$Source) {
    $file = New-TestCopy $Source $Label
    $arguments = '/ErrorStdOut "' + $file + '"'
    $process = Start-Process -FilePath $AutoHotkey -ArgumentList $arguments -WindowStyle Hidden -RedirectStandardOutput (Join-Path $runDirectory "$Label.log") -RedirectStandardError (Join-Path $runDirectory "$Label-error.log") -PassThru
    try {
        $fixture.Delay(450)
        [void](Measure-Gesture 'warmup-active' 'A' 'A' 10 8 @(-1,1))
        [void](Measure-Gesture 'warmup-focus' 'B' 'A' 2 5 @(-1,1))
        $startCpu = (Get-Process -Id $process.Id).CPU
        $fixture.Delay(1000 * $IdleSeconds)
        $idle = Get-Process -Id $process.Id
        $idleCpu = $idle.CPU
        $idleWorkingSet = $idle.WorkingSet64
        $sampleStart = [Diagnostics.Stopwatch]::StartNew()
        $rows = @(
            for ($i = 0; $i -lt $Repeats; $i++) {
                Measure-Gesture 'active-10ms' 'A' 'A' 10 8 @(-1,-1,-1)
                Measure-Gesture 'near-simultaneous' 'A' 'A' 0 0 @(-1)
                Measure-Gesture 'rapid-alternating' 'A' 'A' 5 2 @(-1,1,-1,1,-1,1)
                Measure-Gesture 'focus-A' 'A' 'B' 2 5 @(-1,1,-1)
                Measure-Gesture 'focus-B' 'B' 'A' 2 5 @(1,-1,1)
                Measure-Taskbar 'A'
                Measure-Taskbar 'B'
                Measure-Gesture 'after-taskbar' 'A' 'outside' 10 8 @(-1,1)
                Measure-Click 'short' 'A' 20 0
                Measure-Click 'long' 'A' 260 0
                Measure-Click 'below-threshold' 'A' 32 4
                Measure-Click 'threshold' 'A' 55 5
                Measure-Click 'outside-click' 'outside' 20 0
                Measure-Click 'outside-drag' 'outside' 45 20
                Reset-Target 'A'
                [void]$fixture.Wheel(1)
                $fixture.Delay(35)
                [pscustomobject]@{Case='plain-wheel'; Wheel=@(Get-Events ($fixture.Take()) 'wheel').Count}
                Measure-Side 1
                Measure-Side 2
                Measure-Popup
                Measure-Gesture 'after-popup' 'A' 'A' 10 5 @(-1,1)
                Measure-NativeMenu 'escape'
                Measure-Gesture 'after-escape' 'A' 'A' 8 4 @(-1,1,-1)
                Measure-NativeMenu 'outside-left'
                Measure-Gesture 'after-outside-left' 'A' 'A' 8 4 @(-1,1,-1)
                Measure-NativeMenu 'left'
                Measure-NativeMenu 'right'
                Measure-NativeMenu 'submenu'
            }
        )
        $finish = Get-Process -Id $process.Id
        [pscustomobject]@{
            Version=$Label; IdleCpuMs=(1000 * ($idleCpu - $startCpu)); IdleSeconds=$IdleSeconds
            TestCpuMs=(1000 * ($finish.CPU - $idleCpu)); TestSeconds=$sampleStart.Elapsed.TotalSeconds; IdleWorkingSet=$idleWorkingSet
            FinalWorkingSet=$finish.WorkingSet64; FinalPrivate=$finish.PrivateMemorySize64
            Results=$rows
        }
    } finally {
        if (!$process.HasExited) { Stop-Process -Id $process.Id -ErrorAction SilentlyContinue; [void]$process.WaitForExit(2500) }
    }
}

try {
    $report = @(
        if ($Mode -ne 'Candidate') {
            $originalEncoding = [Console]::OutputEncoding
            try {
                [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
                $before = (git -C $repo show ($Baseline + ':MouseAddon.ahk') | Out-String)
                if ($LASTEXITCODE) { throw "Could not read baseline $Baseline." }
            } finally { [Console]::OutputEncoding = $originalEncoding }
            Run-Version $Baseline $before
        }
        if ($Mode -ne 'Baseline') {
            Run-Version 'worktree' ([IO.File]::ReadAllText((Join-Path $repo 'MouseAddon.ahk')))
        }
    )
    $resultFile = Join-Path $runDirectory 'results.json'
    $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $resultFile -Encoding utf8
    foreach ($version in $report) {
        $version | Select-Object Version,IdleSeconds,IdleCpuMs,TestSeconds,TestCpuMs,IdleWorkingSet,FinalWorkingSet,FinalPrivate | Format-List
        $version.Results | Group-Object Case | Format-Table Name,Count -AutoSize
    }
    Write-Output "Result $resultFile"
    foreach ($version in @($report | Where-Object Version -eq 'worktree')) {
        foreach ($row in $version.Results) {
            $valid = switch -Wildcard ($row.Case) {
                'taskbar-*' { !$row.Handled -and !$row.RightLatched -and $row.Down -eq 1 -and $row.Up -eq 1 -and $row.Context -eq 1; break }
                'popup' { $row.Down -eq 1 -and $row.Up -eq 1 -and $row.Left -eq 1 -and $row.Wheel -eq 1 -and $row.Tabs -eq 0; break }
                'native-left' { $row.Closes -eq 1 -and $row.Choice -eq '1' -and $row.Tabs -eq 0; break }
                'native-right' { $row.Closes -eq 1 -and $row.Choice -eq '1' -and $row.Tabs -eq 0; break }
                'native-submenu' { $row.Opens -eq 2 -and $row.Closes -eq 1 -and $row.Choice -eq '2' -and $row.Tabs -eq 0; break }
                'native-*' { $row.Opens -eq 1 -and $row.Closes -eq 1 -and $row.Tabs -eq 0; break }
                'plain-wheel' { $row.Wheel -eq 1; break }
                'side-1' { $row.Direction -match '^1(,1)*$' -and $row.Tabs -eq 0; break }
                'side-2' { $row.Direction -match '^-1(,-1)*$' -and $row.Tabs -eq 0; break }
                'threshold' { $row.DragEntered -and !$row.RightLatched -and $row.Tabs -eq 0; break }
                'outside-*' { $row.Down -eq 1 -and $row.Up -eq 1 -and !$row.DragEntered -and !$row.RightLatched -and $row.Tabs -eq 0; break }
                { $_ -in @('short','long','below-threshold') } { !$row.DragEntered -and !$row.RightLatched -and $row.Context -eq 1 -and $row.Tabs -eq 0; break }
                default { $row.OrderAndTarget -and $row.Context -eq 0 -and $row.Wheel -eq 0 }
            }
            if (!$valid) { throw ("Regression check failed for " + $row.Case + ". See " + $resultFile) }
        }
    }
} finally { $fixture.Dispose() }
