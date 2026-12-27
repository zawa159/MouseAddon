using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Drawing;
using System.IO.MemoryMappedFiles;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

public sealed class MouseAddonFixture : IDisposable
{
    public sealed class Event
    {
        public string Window, Kind;
        public long Tick;
        public int Value;
    }

    private sealed class Target : Form
    {
        private readonly MouseAddonFixture fixture;
        private readonly string name;
        private readonly bool popup;

        public Target(MouseAddonFixture fixture, string name, bool popup = false)
        {
            this.fixture = fixture;
            this.name = name;
            this.popup = popup;
            Text = "MouseAddon regression " + name;
            StartPosition = FormStartPosition.Manual;
            if (popup) {
                FormBorderStyle = FormBorderStyle.None;
                ShowInTaskbar = false;
                TopMost = true;
            } else {
                TopMost = true;
            }
        }

        protected override bool ShowWithoutActivation { get { return popup; } }

        protected override CreateParams CreateParams
        {
            get {
                var p = base.CreateParams;
                if (popup) {
                    p.Style |= unchecked((int)0x80000000); // WS_POPUP
                    p.ExStyle |= 0x08000080;              // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW
                }
                return p;
            }
        }

        protected override bool ProcessCmdKey(ref Message message, Keys keys)
        {
            if (keys == (Keys.Control | Keys.Tab) || keys == (Keys.Control | Keys.Shift | Keys.Tab)) {
                fixture.Record(name, "tab", (keys & Keys.Shift) != 0 ? -1 : 1);
                return true;
            }
            return base.ProcessCmdKey(ref message, keys);
        }

        protected override void WndProc(ref Message message)
        {
            switch (message.Msg) {
                case 0x0006:
                    if ((message.WParam.ToInt64() & 0xffff) != 0) fixture.Record(name, "focus");
                    break;
                case 0x0200:
                    if ((message.WParam.ToInt64() & 2) != 0) fixture.Record(name, "drag");
                    break;
                case 0x0204:
                case 0x0206: fixture.Record(name, "right-down"); break;
                case 0x0205: fixture.Record(name, "right-up"); break;
                case 0x0202: fixture.Record(name, "left-up"); break;
                case 0x020a: fixture.Record(name, "wheel", Delta(message)); break;
                case 0x020e: fixture.Record(name, "horizontal", Delta(message)); break;
                case 0x0212: fixture.Record(name, "menu-close"); break;
                case 0x0117: fixture.Record(name, "native-popup"); break;
                case 0x007b:
                    fixture.Record(name, "context");
                    break;
            }
            base.WndProc(ref message);
        }

        private static int Delta(Message m) { return Math.Sign(unchecked((short)(m.WParam.ToInt64() >> 16))); }
    }

    private readonly ConcurrentQueue<Event> events = new ConcurrentQueue<Event>();
    private readonly ManualResetEventSlim ready = new ManualResetEventSlim();
    private readonly Thread thread;
    private readonly MemoryMappedFile mapping;
    private readonly MemoryMappedViewAccessor keys;
    private readonly Point initialCursor;
    private readonly IntPtr initialFocus;
    private Target a, b, outside, popup;
    private bool rightDown, xDown;
    private int sideButton;
    private bool sentInput;
    private IntPtr currentMenu;

    public MouseAddonFixture(string mappingName)
    {
        initialCursor = Cursor.Position;
        initialFocus = GetForegroundWindow();
        mapping = MemoryMappedFile.CreateNew(mappingName, 16);
        keys = mapping.CreateViewAccessor();
        thread = new Thread(() => {
            var area = Screen.PrimaryScreen.WorkingArea;
            if (area.Width < 700 || area.Height < 400) { ready.Set(); return; }
            a = new Target(this, "A") { Bounds = new Rectangle(area.Left + 30, area.Top + 40, 320, 260) };
            b = new Target(this, "B") { Bounds = new Rectangle(area.Left + 365, area.Top + 40, 320, 260) };
            outside = new Target(this, "outside") { Bounds = new Rectangle(area.Left + 30, area.Top + 315, 320, 75) };
            popup = new Target(this, "popup", true);
            b.Show();
            outside.Show();
            a.Show();
            a.Activate();
            // Create the popup handle for the test copy's narrow allowlist.
            var popupHandle = popup.Handle;
            ready.Set();
            Application.Run();
        });
        thread.IsBackground = true;
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        if (!ready.Wait(5000) || a == null) throw new InvalidOperationException("A visible test desktop is required.");
    }

    public long WindowA { get { return a.Handle.ToInt64(); } }
    public long WindowB { get { return b.Handle.ToInt64(); } }
    public long Popup { get { return popup.Handle.ToInt64(); } }
    public static double Milliseconds(long ticks) { return ticks * 1000.0 / Stopwatch.Frequency; }

    private void Record(string name, string kind, int value = 0)
    {
        events.Enqueue(new Event { Window = name, Kind = kind, Value = value, Tick = Stopwatch.GetTimestamp() });
    }

    public Event[] Take()
    {
        var result = new System.Collections.Generic.List<Event>();
        Event item;
        while (events.TryDequeue(out item)) result.Add(item);
        return result.ToArray();
    }

    public void Delay(int ms)
    {
        if (ms > 10) { Thread.Sleep(ms); return; }
        long start = Stopwatch.GetTimestamp();
        while (Milliseconds(Stopwatch.GetTimestamp() - start) < ms) Thread.SpinWait(30);
    }

    public void Activate(string name)
    {
        var form = Find(name);
        form.Invoke((Action)(() => form.Activate()));
        if (!SpinWait.SpinUntil(() => GetForegroundWindow() == form.Handle, 700))
            throw new InvalidOperationException("The test window did not take focus.");
    }

    private Target Find(string name) { return name == "A" ? a : name == "B" ? b : name == "outside" ? outside : popup; }

    public void Move(string name, int dx = 0, int dy = 0)
    {
        Guard();
        var form = Find(name);
        var point = (Point)form.Invoke((Func<Point>)(() => form.PointToScreen(new Point(45 + dx, (name == "outside" ? 12 : 45) + dy))));
        if (!SpinWait.SpinUntil(() => GetAncestor(WindowFromPoint(point), 2) == form.Handle, 400))
            throw new InvalidOperationException("The test point is covered: " + name);
        Guard();
        Cursor.Position = point;
    }

    public void MoveByPhysicalPixels(string name, int dx)
    {
        Guard();
        IntPtr oldDpi = SetThreadDpiAwarenessContext(new IntPtr(-4)); // PER_MONITOR_AWARE_V2
        if (oldDpi == IntPtr.Zero) throw new InvalidOperationException("The test thread DPI context is unavailable.");
        try {
            Point point;
            if (!GetCursorPos(out point)) throw new InvalidOperationException("The cursor position is unavailable.");
            point.X += dx;
            if (GetAncestor(WindowFromPoint(point), 2) != Find(name).Handle ||
                !SetCursorPos(point.X, point.Y))
                throw new InvalidOperationException("The drag point is outside the test window.");
        } finally { SetThreadDpiAwarenessContext(oldDpi); }
    }

    public void OpenNativeMenu()
    {
        Guard();
        a.BeginInvoke((Action)ShowNativeMenu);
    }

    public void WaitIdle()
    {
        if (!SpinWait.SpinUntil(() => keys.ReadInt32(4) == 0, 1000))
            throw new InvalidOperationException("The isolated MouseAddon is still handling the previous gesture.");
    }

    public void ResetDrag() { keys.Write(8, 0); }
    public bool DragEntered { get { return keys.ReadInt32(8) != 0; } }
    public bool SimulateTaskbars { set { keys.Write(12, value ? 1 : 0); } }
    public bool HandlingRight { get { return keys.ReadInt32(4) != 0; } }
    public bool LogicalRightDown { get { return GetAsyncKeyState(2) < 0; } }

    public void WaitRightStarted()
    {
        if (!SpinWait.SpinUntil(() => keys.ReadInt32(4) != 0, 300))
            throw new InvalidOperationException("The isolated MouseAddon did not begin the drag test.");
    }

    private void ShowNativeMenu()
    {
        var root = CreatePopupMenu();
        var sub = CreatePopupMenu();
        AppendMenu(sub, 0, (UIntPtr)2, "Sub-item");
        AppendMenu(root, 0x10, (UIntPtr)sub.ToInt64(), "Submenu");
        AppendMenu(root, 0, (UIntPtr)1, "Item");
        var point = Cursor.Position;
        currentMenu = root;
        try {
            uint selected = TrackPopupMenuEx(root, 0x102, point.X, point.Y, a.Handle, IntPtr.Zero);
            if (selected != 0) Record("A", "native-select", (int)selected);
        } finally {
            currentMenu = IntPtr.Zero;
            DestroyMenu(root);
            Record("A", "native-return");
        }
    }

    public void ShowPopup()
    {
        Guard();
        a.Invoke((Action)(() => {
            var pt = a.PointToScreen(new Point(70, 60));
            popup.Bounds = new Rectangle(pt, new Size(190, 130));
            popup.Owner = a;
            popup.Show();
            popup.Capture = true;
        }));
    }

    public void HidePopup()
    {
        a.Invoke((Action)(() => {
            popup.Capture = false;
            popup.Hide();
        }));
    }

    public long Right(bool down)
    {
        Guard();
        rightDown = down;
        UpdateKeys();
        long tick = Stopwatch.GetTimestamp();
        MouseEvent(down ? 8u : 16u, 0, 0, 0, UIntPtr.Zero);
        sentInput = true;
        return tick;
    }

    public long Wheel(int direction)
    {
        Guard();
        long tick = Stopwatch.GetTimestamp();
        MouseEvent(0x800, 0, 0, unchecked((uint)(120 * direction)), UIntPtr.Zero);
        return tick;
    }

    public void Side(int button, bool down)
    {
        Guard();
        sideButton = button;
        xDown = down;
        UpdateKeys();
        MouseEvent(down ? 0x80u : 0x100u, 0, 0, (uint)button, UIntPtr.Zero);
    }

    public void MenuKey(byte key)
    {
        Guard();
        var scan = (byte)MapVirtualKey(key, 0);
        uint flags = key >= 37 && key <= 40 ? 1u : 0u;
        KeybdEvent(key, scan, flags, UIntPtr.Zero);
        Thread.Sleep(20);
        KeybdEvent(key, scan, flags | 2, UIntPtr.Zero);
    }

    public void MoveToNativeItem(int index)
    {
        Guard();
        RECT r;
        if (currentMenu == IntPtr.Zero || !GetMenuItemRect(a.Handle, currentMenu, (uint)index, out r))
            throw new InvalidOperationException("The test menu item is unavailable.");
        var point = new Point((r.Left + r.Right) / 2, (r.Top + r.Bottom) / 2);
        uint processId;
        GetWindowThreadProcessId(WindowFromPoint(point), out processId);
        if (processId != Process.GetCurrentProcess().Id)
            throw new InvalidOperationException("The test menu item is covered.");
        Cursor.Position = point;
    }

    public void CancelNativeMenu() { PostMessage(a.Handle, 0x001f, IntPtr.Zero, IntPtr.Zero); }

    public void Left()
    {
        Guard();
        MouseEvent(2, 0, 0, 0, UIntPtr.Zero);
        MouseEvent(4, 0, 0, 0, UIntPtr.Zero);
    }

    private void UpdateKeys() { keys.Write(0, (rightDown ? 1 : 0) | (xDown ? (1 << sideButton) : 0)); }

    private void Guard()
    {
        var h = GetForegroundWindow();
        if (h != a.Handle && h != b.Handle && h != outside.Handle && h != popup.Handle)
            throw new InvalidOperationException("Focus moved outside the test windows. Input stopped.");
    }

    public void Dispose()
    {
        if (a != null && a.IsHandleCreated) {
            // Release only buttons held by this run, including when focus changes.
            if (rightDown) MouseEvent(16, 0, 0, 0, UIntPtr.Zero);
            if (xDown) MouseEvent(0x100, 0, 0, (uint)sideButton, UIntPtr.Zero);
            keys.Write(0, 0);
            CancelNativeMenu();
            a.BeginInvoke((Action)Application.ExitThread);
            thread.Join(2500);
        }
        if (sentInput) {
            Cursor.Position = initialCursor;
            if (initialFocus != IntPtr.Zero) SetForegroundWindow(initialFocus);
        }
        keys.Dispose();
        mapping.Dispose();
        ready.Dispose();
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] private static extern uint MapVirtualKey(uint key, uint mode);
    [DllImport("user32.dll")] private static extern bool GetMenuItemRect(IntPtr owner, IntPtr menu, uint item, out RECT rect);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr h, out uint processId);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [DllImport("user32.dll", EntryPoint = "mouse_event")] private static extern void MouseEvent(uint flags, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll", EntryPoint = "keybd_event")] private static extern void KeybdEvent(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] private static extern IntPtr CreatePopupMenu();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool AppendMenu(IntPtr menu, uint flags, UIntPtr item, string title);
    [DllImport("user32.dll")] private static extern uint TrackPopupMenuEx(IntPtr menu, uint flags, int x, int y, IntPtr owner, IntPtr parameters);
    [DllImport("user32.dll")] private static extern bool DestroyMenu(IntPtr menu);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr h, uint message, IntPtr wParam, IntPtr lParam);
}
