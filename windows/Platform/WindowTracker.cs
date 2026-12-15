using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Text;
using Freefall.Core;

namespace Freefall.Desktop;

internal sealed record Captured(TargetWindow Window, bool WasForeground);

/// <summary>记住“上一个不属于本程序的前台窗口”，供热键或按钮捕获为目标。</summary>
internal sealed class WindowTracker : IDisposable
{
    // 任务栏、桌面、任务切换器等外壳窗口不作为目标。
    private static readonly HashSet<string> IgnoredClasses = new(StringComparer.OrdinalIgnoreCase)
    {
        "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Progman", "WorkerW", "MultitaskingViewFrame",
        "XamlExplorerHostIslandWindow", "TaskSwitcherWnd", "ForegroundStaging", "Windows.UI.Core.CoreWindow",
    };

    private readonly NativeMethods.WinEventProc _callback;
    private readonly IntPtr _hook;
    private IntPtr _last;

    public WindowTracker()
    {
        _callback = OnForegroundChanged;
        _hook = NativeMethods.SetWinEventHook(
            NativeMethods.EVENT_SYSTEM_FOREGROUND,
            NativeMethods.EVENT_SYSTEM_FOREGROUND,
            IntPtr.Zero,
            _callback,
            0,
            0,
            NativeMethods.WINEVENT_OUTOFCONTEXT | NativeMethods.WINEVENT_SKIPOWNPROCESS);
        Remember(NativeMethods.GetForegroundWindow());
    }

    public Captured? Capture()
    {
        IntPtr foreground = NativeMethods.GetForegroundWindow();
        bool wasForeground = IsCandidate(foreground);
        IntPtr hwnd = wasForeground ? foreground : _last;
        if (!IsCandidate(hwnd)) return null;

        _last = hwnd;
        TargetWindow? window = Describe(hwnd);
        return window is null ? null : new Captured(window, wasForeground);
    }

    public static TargetWindow? Describe(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero || !NativeMethods.IsWindow(hwnd)) return null;
        NativeMethods.GetWindowThreadProcessId(hwnd, out uint processId);
        if (processId == 0) return null;

        var title = new StringBuilder(512);
        NativeMethods.GetWindowText(hwnd, title, title.Capacity);
        return new TargetWindow(hwnd.ToInt64(), (int)processId, title.ToString().Trim(), ProcessName((int)processId));
    }

    public void Dispose()
    {
        if (_hook != IntPtr.Zero) NativeMethods.UnhookWinEvent(_hook);
    }

    private void OnForegroundChanged(IntPtr hook, uint eventType, IntPtr hwnd, int idObject, int idChild, uint eventThread, uint eventTime)
    {
        if (idObject == 0) Remember(hwnd);
    }

    private void Remember(IntPtr hwnd)
    {
        if (IsCandidate(hwnd)) _last = hwnd;
    }

    private static bool IsCandidate(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero || !NativeMethods.IsWindow(hwnd) || !NativeMethods.IsWindowVisible(hwnd)) return false;
        NativeMethods.GetWindowThreadProcessId(hwnd, out uint processId);
        if (processId == 0 || processId == (uint)Environment.ProcessId) return false;

        var className = new StringBuilder(128);
        NativeMethods.GetClassName(hwnd, className, className.Capacity);
        return !IgnoredClasses.Contains(className.ToString());
    }

    private static string ProcessName(int processId)
    {
        try
        {
            using Process process = Process.GetProcessById(processId);
            return process.ProcessName;
        }
        catch (Exception)
        {
            return string.Empty;
        }
    }
}
