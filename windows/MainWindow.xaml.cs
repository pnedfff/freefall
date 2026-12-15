using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Freefall.Core;

namespace Freefall.Desktop;

public sealed record MatchRow(string Title, string Meta);

public partial class MainWindow : Window
{
    private enum Tone { Neutral, Info, Ready, Refused, Success }

    private const int HotkeyId = 0x4646;
    private static readonly TimeSpan ListenTimeout = TimeSpan.FromSeconds(12);

    private readonly UiaService _uia = new();
    private readonly DispatcherTimer _expiryTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    private WindowTracker? _tracker;
    private IntPtr _hwnd;
    private bool _hotkeyRegistered;

    private TargetWindow? _target;
    private string? _focusId;
    private Plan? _plan;
    private CancellationTokenSource? _listenCts;
    private IssueGate? _gate;
    private int _epoch;
    private bool _busy;
    private bool _fillingDraft;

    public MainWindow()
    {
        InitializeComponent();
        _expiryTimer.Tick += (_, _) => UpdateExpiry();
        Rect area = SystemParameters.WorkArea;
        Left = Math.Max(area.Left, area.Right - Width - 24);
        Top = area.Top + 24;
        MaxHeight = Math.Max(260, area.Height - 48);
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        _hwnd = new WindowInteropHelper(this).Handle;
        HwndSource.FromHwnd(_hwnd)?.AddHook(WndProc);
        _tracker = new WindowTracker();

        _hotkeyRegistered = NativeMethods.RegisterHotKey(
            _hwnd,
            HotkeyId,
            NativeMethods.MOD_CONTROL | NativeMethods.MOD_ALT | NativeMethods.MOD_NOREPEAT,
            NativeMethods.VK_SPACE);
        if (_hotkeyRegistered) return;

        int error = Marshal.GetLastWin32Error();
        HotkeyHint.Text = "热键不可用";
        NoticeText.Text = (error == NativeMethods.ERROR_HOTKEY_ALREADY_REGISTERED
                ? "热键 Ctrl+Alt+Space 已被其他程序占用。"
                : $"热键 Ctrl+Alt+Space 注册失败（错误码 {error}）。")
            + "请先切到要操作的窗口，再回到这里点“选择窗口”。";
        NoticeBar.Visibility = Visibility.Visible;
    }

    protected override void OnClosed(EventArgs e)
    {
        StopListening(null);
        _gate?.TryAbort();
        _expiryTimer.Stop();
        if (_hotkeyRegistered) NativeMethods.UnregisterHotKey(_hwnd, HotkeyId);
        _tracker?.Dispose();
        base.OnClosed(e);
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == NativeMethods.WM_HOTKEY && wParam.ToInt32() == HotkeyId)
        {
            handled = true;
            Dispatcher.BeginInvoke(new Action(OnHotkey));
        }

        return IntPtr.Zero;
    }

    private async void OnHotkey() => await SummonAsync();

    private async void CaptureButton_Click(object sender, RoutedEventArgs e) => await SummonAsync(listen: false);

    private async void PreviewButton_Click(object sender, RoutedEventArgs e) => await PreviewAsync();

    private async void ListenButton_Click(object sender, RoutedEventArgs e)
    {
        if (_listenCts != null)
        {
            StopListening("已停止聆听。");
            return;
        }

        await ListenAsync();
    }

    private async void DraftBox_KeyDown(object sender, KeyEventArgs e)
    {
        // Enter 只触发预演，永远不会执行。
        if (e.Key != Key.Enter || _busy) return;
        e.Handled = true;
        await PreviewAsync();
    }

    private void DraftBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (!IsInitialized || DraftHint is null) return;
        DraftHint.Visibility = DraftBox.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (_fillingDraft) return;

        StopListening("已改为手动输入。");
        if (_plan != null)
        {
            Invalidate();
            ShowResult(Tone.Neutral, "草稿已修改", "之前的预演已作废，请重新预演。");
        }
        else if (_busy)
        {
            Invalidate();
        }
    }

    private void Window_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Escape) return;
        e.Handled = true;

        if (_gate is { } gate)
        {
            SetStatus(gate.TryAbort() ? "已取消：动作尚未发出。" : "动作已经发出，无法取消。");
            return;
        }

        bool active = _listenCts != null || _plan != null || _busy;
        StopListening(null);
        Invalidate();
        if (active)
        {
            SetStatus("已取消。");
            ShowResult(Tone.Neutral, "已取消", "没有执行任何操作。");
        }
        else
        {
            WindowState = WindowState.Minimized;
        }
    }

    /// <summary>捕获目标窗口并开始听写。只读取窗口信息，不产生任何操作。</summary>
    private async Task SummonAsync(bool listen = true)
    {
        if (_gate != null || _busy) return;

        StopListening(null);
        int epoch = Invalidate();
        ResultCard.Visibility = Visibility.Collapsed;

        Captured? captured = _tracker?.Capture();
        _target = captured?.Window;
        _focusId = null;
        if (captured is { WasForeground: true })
        {
            // 必须在本窗口抢到前台之前记下目标窗口里的焦点控件，之后它就失去焦点了。
            string? focusId = await _uia.FocusIdAsync();
            if (epoch != _epoch) return;
            _focusId = focusId;
        }

        ShowTarget();
        BringToFront();
        if (listen) SetDraft(string.Empty);

        if (_target is null)
        {
            SetStatus("还没有可操作的目标窗口。");
            ShowResult(Tone.Refused, "尚未捕获到目标窗口", "请先切换到要操作的窗口，再按 Ctrl+Alt+Space。");
            return;
        }

        if (listen) await ListenAsync();
        else SetStatus("已选择目标窗口。直接输入指令，或点“听写”。");
    }

    private async Task ListenAsync()
    {
        StopListening(null);
        Invalidate();
        ResultCard.Visibility = Visibility.Collapsed;
        var cts = new CancellationTokenSource();
        _listenCts = cts;
        UpdateActivity();
        SetStatus("正在聆听普通话…说完后稍等片刻，或按 Esc 取消。也可以直接打字。");

        DictationResult result = await DictationService.ListenAsync(ListenTimeout, cts.Token);
        cts.Dispose();
        if (!ReferenceEquals(_listenCts, cts)) return;

        _listenCts = null;
        UpdateActivity();
        if (result.Status == DictationStatus.Recognized)
        {
            SetDraft(result.Text);
            SetStatus("已填入草稿。请核对文字，再点“预演（不执行）”。");
        }
        else
        {
            SetStatus(result.Message);
        }

        DraftBox.Focus();
        DraftBox.CaretIndex = DraftBox.Text.Length;
    }

    private void StopListening(string? status)
    {
        if (_listenCts is null) return;
        _listenCts.Cancel();
        _listenCts = null;
        UpdateActivity();
        if (status != null) SetStatus(status);
    }

    /// <summary>预演：解析草稿、只读扫描目标窗口、展示将要做什么。没有系统副作用。</summary>
    private async Task PreviewAsync()
    {
        if (_busy) return;
        StopListening(null);
        int epoch = Invalidate();

        ParseResult parsed = CommandParser.Parse(DraftBox.Text);
        if (parsed.Command is null)
        {
            ShowResult(Tone.Refused, "无法预演", parsed.Error ?? CommandParser.Usage);
            return;
        }

        if (_target is null)
        {
            ShowResult(Tone.Refused, "尚未捕获目标窗口", "请先切换到要操作的窗口并按 Ctrl+Alt+Space，或点“选择窗口”。");
            return;
        }

        TargetWindow? current = WindowTracker.Describe(new IntPtr(_target.Handle));
        if (current is null || current.ProcessId != _target.ProcessId)
        {
            ShowResult(Tone.Refused, "目标窗口已关闭", "请切换到要操作的窗口，重新按 Ctrl+Alt+Space 捕获。");
            return;
        }

        _target = current;
        ShowTarget();

        SetBusy(true);
        SetStatus("正在读取目标窗口的可见控件…（只读，不会操作）");
        Plan plan;
        try
        {
            plan = await _uia.PreviewAsync(current, parsed.Command, _focusId);
        }
        finally
        {
            SetBusy(false);
        }

        if (epoch != _epoch) return;

        SetStatus(plan.Status switch
        {
            PlanStatus.Ready => "预演完成，尚未执行。确认无误后，点下方“确认执行”。",
            PlanStatus.Info => "查找完成，没有执行任何操作。",
            _ => "已拒绝，没有执行任何操作。",
        });
        ShowResult(
            plan.Status switch { PlanStatus.Ready => Tone.Ready, PlanStatus.Info => Tone.Info, _ => Tone.Refused },
            plan.Title,
            plan.Detail,
            plan.Matches);

        if (plan.Status != PlanStatus.Ready) return;
        _plan = plan;
        ConfirmPanel.Visibility = Visibility.Visible;
        UpdateExpiry();
        _expiryTimer.Start();
    }

    /// <summary>真实动作的唯一入口：每次都要用户点这个按钮，预演结果用一次即作废。</summary>
    private async void ConfirmButton_Click(object sender, RoutedEventArgs e)
    {
        if (_busy) return;

        Plan? plan = _plan;
        string? reason = ConfirmationGate.Check(plan, DraftBox.Text, DateTime.UtcNow);
        Invalidate();
        if (plan is null || reason != null)
        {
            ShowResult(Tone.Refused, "已拒绝执行", reason ?? "没有可执行的预演结果，请先预演。");
            return;
        }

        var gate = new IssueGate();
        _gate = gate;
        SetBusy(true);
        DraftBox.IsEnabled = false;
        SetStatus("正在重新核对目标并执行…在动作发出前可按 Esc 取消。");

        Outcome outcome;
        try
        {
            outcome = await _uia.ExecuteAsync(plan, gate);
        }
        finally
        {
            _gate = null;
            DraftBox.IsEnabled = true;
            SetBusy(false);
        }

        SetStatus(outcome.Success ? "已完成。下一步操作需要重新预演并确认。" : "未执行或未能确认结果，详见下方说明。");
        ShowResult(outcome.Success ? Tone.Success : Tone.Refused, outcome.Title, outcome.Detail);
    }

    /// <summary>作废当前预演和仍在途中的预演结果。</summary>
    private int Invalidate()
    {
        _plan = null;
        _expiryTimer.Stop();
        ConfirmPanel.Visibility = Visibility.Collapsed;
        return ++_epoch;
    }

    private void UpdateExpiry()
    {
        if (_plan is null)
        {
            _expiryTimer.Stop();
            return;
        }

        TimeSpan left = Planner.Validity - (DateTime.UtcNow - _plan.CreatedUtc);
        if (left <= TimeSpan.Zero)
        {
            Invalidate();
            SetStatus("预演已过期。");
            ShowResult(Tone.Neutral, "预演已过期", "为避免界面在此期间发生变化，请重新预演。");
            return;
        }

        ExpiryText.Text = $"{Math.Ceiling(left.TotalSeconds):0} 秒内有效。确认时会重新核对窗口、控件与草稿，有任何变化都会拒绝执行。";
    }

    private void ShowTarget()
    {
        if (_target is null)
        {
            TargetTitle.Text = "尚未捕获";
            TargetTitle.ToolTip = null;
            TargetMeta.Text = "先切到要操作的窗口，再按 Ctrl+Alt+Space";
            return;
        }

        TargetTitle.Text = _target.DisplayTitle;
        TargetTitle.ToolTip = _target.DisplayTitle;
        TargetMeta.Text = (_target.ProcessName.Length > 0 ? _target.ProcessName + " · " : string.Empty)
            + (_focusId != null ? "已记录捕获时的焦点控件" : "未记录焦点控件");
    }

    private void ShowResult(Tone tone, string title, string detail, IReadOnlyList<UiElementInfo>? matches = null)
    {
        var brush = (Brush)FindResource(tone switch
        {
            Tone.Info => "AccentBrush",
            Tone.Ready => "ConfirmBrush",
            Tone.Refused => "DangerBrush",
            Tone.Success => "SuccessBrush",
            _ => "MutedBrush",
        });

        ConfirmPanel.Visibility = Visibility.Collapsed;
        ResultCard.Visibility = Visibility.Visible;
        ResultCard.BorderBrush = brush;
        ResultTitle.Foreground = brush;
        ResultTitle.Text = title;
        ResultDetail.Text = detail;
        ResultDetail.Visibility = detail.Length == 0 ? Visibility.Collapsed : Visibility.Visible;

        var rows = new List<MatchRow>();
        if (matches != null)
        {
            rows.AddRange(matches.Take(Planner.MaxListed).Select(m => new MatchRow(m.Label, m.Meta)));
            if (matches.Count > Planner.MaxListed)
            {
                rows.Add(new MatchRow($"另有 {matches.Count - Planner.MaxListed} 个未列出", "请使用更完整的名称缩小范围"));
            }
        }

        MatchList.ItemsSource = rows;
        MatchScroll.Visibility = rows.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void BringToFront()
    {
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Show();
        Activate();
        DraftBox.Focus();
    }

    private void SetDraft(string text)
    {
        _fillingDraft = true;
        try
        {
            DraftBox.Text = text;
        }
        finally
        {
            _fillingDraft = false;
        }
    }

    private void SetStatus(string text) => StatusText.Text = text;

    private void SetBusy(bool busy)
    {
        _busy = busy;
        PreviewButton.IsEnabled = !busy;
        CaptureButton.IsEnabled = !busy;
        ListenButton.IsEnabled = !busy;
        UpdateActivity();
    }

    private void UpdateActivity()
    {
        bool listening = _listenCts != null;
        bool active = _busy || listening;
        ListenLabel.Text = listening ? "停止聆听" : "听写";
        ActivityBar.IsIndeterminate = active;
        ActivityBar.Visibility = active ? Visibility.Visible : Visibility.Hidden;
    }
}
