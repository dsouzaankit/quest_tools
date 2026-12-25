// quest_tools: double tap on Ctrl, for Watch-QuestScreenLightKey.ps1. Raw input, not a keyboard hook: it only
// listens, so it cannot delay or swallow a key. No key is stored or logged.
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

// Two short Ctrl taps, close together, with no other key or mouse button from the first press to the last release.
public class QuestDoubleTap {
    public const int MaxHoldMs = 300, MaxGapMs = 300;
    bool down, clean;       // clean: this press can still be a tap
    int taps, downAt, upAt;

    public bool Idle(int now) { return !down && (taps == 0 || unchecked(now - upAt) > MaxGapMs); }
    public void Other() { taps = 0; clean = false; }
    // otherHeld: Shift, Alt, Win or a mouse button is down. True = double tap.
    public bool Ctrl(bool press, int now, bool otherHeld) {
        if (press) {
            if (down) return false;  // auto-repeat
            down = true; downAt = now; clean = !otherHeld;
            if (!clean || (taps == 1 && unchecked(now - upAt) > MaxGapMs)) taps = 0;
            return false;
        }
        if (!down) return false;
        down = false;
        if (!clean || unchecked(now - downAt) > MaxHoldMs) { taps = 0; return false; }
        upAt = now;
        if (++taps < 2) return false;
        taps = 0;
        return true;
    }
}

public class QuestDoubleTapWindow : NativeWindow, IDisposable {
    [StructLayout(LayoutKind.Sequential)]
    struct RAWINPUTDEVICE { public ushort Page, Usage; public uint Flags; public IntPtr Target; }
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool RegisterRawInputDevices(RAWINPUTDEVICE[] d, uint n, uint size);
    [DllImport("user32.dll")]
    static extern uint GetRawInputData(IntPtr h, uint cmd, byte[] data, ref uint size, uint headerSize);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] static extern int GetMessageTime();

    const int WM_INPUT = 0xFF;
    const uint RIDEV_INPUTSINK = 0x100, RIDEV_REMOVE = 1;
    const ushort Mouse = 2, Keyboard = 6;
    static readonly int Header = 8 + 2 * IntPtr.Size;

    readonly QuestDoubleTap tap = new QuestDoubleTap();
    readonly byte[] buf = new byte[256];
    readonly System.Windows.Forms.Timer mouseOff = new System.Windows.Forms.Timer { Interval = 400 };
    bool mouseOn;
    public event Action DoubleTapped;

    public QuestDoubleTapWindow() {
        CreateHandle(new CreateParams { Parent = new IntPtr(-3) });  // message-only
        if (!Listen(Keyboard, true)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        mouseOff.Tick += delegate { if (tap.Idle(Environment.TickCount)) { mouseOff.Stop(); mouseOn = false; Listen(Mouse, false); } };
    }

    bool Listen(ushort usage, bool on) {
        var d = new[] { new RAWINPUTDEVICE { Page = 1, Usage = usage, Flags = on ? RIDEV_INPUTSINK : RIDEV_REMOVE, Target = on ? Handle : IntPtr.Zero } };
        return RegisterRawInputDevices(d, 1, (uint)Marshal.SizeOf(typeof(RAWINPUTDEVICE)));
    }

    static bool OtherHeld() {
        // Mouse left, right, middle; Shift, Alt, Win.
        foreach (int vk in new[] { 1, 2, 4, 0x10, 0x12, 0x5B, 0x5C }) if (GetAsyncKeyState(vk) < 0) return true;
        return false;
    }

    protected override void WndProc(ref Message m) {
        if (m.Msg == WM_INPUT) OnInput(m.LParam);
        base.WndProc(ref m);
    }

    void OnInput(IntPtr h) {
        uint size = (uint)buf.Length;
        uint got = GetRawInputData(h, 0x10000003, buf, ref size, (uint)Header);
        if (got == uint.MaxValue || got < Header + 8) return;
        if (BitConverter.ToUInt32(buf, 0) == 0) {  // mouse: buttons and wheel, not movement
            if (BitConverter.ToUInt16(buf, Header + 4) != 0) tap.Other();
            return;
        }
        ushort vk = BitConverter.ToUInt16(buf, Header + 6);
        bool press = (BitConverter.ToUInt16(buf, Header + 2) & 1) == 0;
        if (vk == 0xFF) return;  // part of an escape sequence, not a key
        if (vk != 0x11) { tap.Other(); return; }
        // The mouse sends a message per movement: listened to only around a Ctrl press.
        if (press && !mouseOn) { mouseOn = Listen(Mouse, true); mouseOff.Start(); }
        if (tap.Ctrl(press, GetMessageTime(), press && OtherHeld()) && DoubleTapped != null) DoubleTapped();
    }

    public void Dispose() {
        mouseOff.Dispose();
        Listen(Keyboard, false);
        if (mouseOn) Listen(Mouse, false);
        DestroyHandle();
    }
}
