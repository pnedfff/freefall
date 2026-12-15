using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Automation;
using Freefall.Core;

namespace Freefall.Desktop;

internal sealed class RefusalException : Exception
{
    public RefusalException(string message)
        : base(message)
    {
    }
}

/// <summary>
/// 通过 Windows UI Automation 读取和操作目标窗口。所有调用都在后台线程执行并带超时，
/// 只使用 InvokePattern / ScrollPattern / ValuePattern，不模拟鼠标键盘、不使用剪贴板。
/// </summary>
internal sealed class UiaService
{
    private const int MaxElements = 5000;
    private const int AccessDenied = unchecked((int)0x80070005);
    private static readonly TimeSpan FocusTimeout = TimeSpan.FromMilliseconds(600);
    private static readonly TimeSpan ReadTimeout = TimeSpan.FromSeconds(8);
    private static readonly TimeSpan ExecuteTimeout = TimeSpan.FromSeconds(10);

    private sealed class LiveSnapshot
    {
        public LiveSnapshot(UiSnapshot info, List<AutomationElement> elements)
        {
            Info = info;
            Elements = elements;
        }

        public UiSnapshot Info { get; }

        public List<AutomationElement> Elements { get; }

        public AutomationElement? Find(UiElementInfo target)
        {
            for (int i = 0; i < Info.Elements.Count; i++)
            {
                if (ReferenceEquals(Info.Elements[i], target)) return Elements[i];
            }

            return null;
        }
    }

    /// <summary>当前系统焦点控件的标识；取不到返回 null。</summary>
    public async Task<string?> FocusIdAsync()
    {
        try
        {
            string id = await Task.Run(() => RuntimeIdOf(AutomationElement.FocusedElement)).WaitAsync(FocusTimeout);
            return id.Length == 0 ? null : id;
        }
        catch (Exception)
        {
            return null;
        }
    }

    public async Task<Plan> PreviewAsync(TargetWindow window, VoiceCommand command, string? focusId)
    {
        try
        {
            return await Task.Run(() =>
            {
                LiveSnapshot live = Snapshot(window, focusId);
                return Annotate(Planner.Build(command, live.Info, DateTime.UtcNow), live) with { FocusId = focusId };
            }).WaitAsync(ReadTimeout);
        }
        catch (Exception ex)
        {
            return Planner.Failed(command, window, Friendly(ex), DateTime.UtcNow);
        }
    }

    public async Task<Outcome> ExecuteAsync(Plan plan, IssueGate gate)
    {
        try
        {
            return await Task.Run(() => Execute(plan, gate)).WaitAsync(ExecuteTimeout);
        }
        catch (TimeoutException)
        {
            // 抢到闸门说明后台线程还没发出动作，之后也不会再发出。
            return gate.TryAbort()
                ? new Outcome(false, "已拒绝执行", "目标窗口未在时限内响应，动作没有发出。")
                : new Outcome(false, "结果未能确认", "动作可能已经发出，但目标未在时限内返回结果（例如弹出了对话框）。请到目标窗口确认。");
        }
        catch (Exception ex)
        {
            gate.TryAbort();
            return new Outcome(false, "已拒绝执行", "核对目标时出错，动作没有发出：" + Friendly(ex));
        }
    }

    private static Outcome Execute(Plan plan, IssueGate gate)
    {
        TargetWindow? current = WindowTracker.Describe(new IntPtr(plan.Window.Handle));
        if (current != plan.Window) return Refused("目标窗口已变化，请重新预演。");
        LiveSnapshot live = Snapshot(plan.Window, plan.FocusId);
        Plan fresh = Annotate(Planner.Build(plan.Command, live.Info, DateTime.UtcNow), live);

        string? reason = ConfirmationGate.Recheck(plan, current, fresh);
        if (reason != null) return new Outcome(false, "已拒绝执行", reason);

        AutomationElement? element = fresh.Target is null ? null : live.Find(fresh.Target);
        if (element is null) return new Outcome(false, "已拒绝执行", "无法重新定位目标控件，请重新预演。");

        try
        {
            return Perform(element, plan, fresh.Target!, gate);
        }
        catch (Exception ex)
        {
            return new Outcome(false, "执行未完成", "已尝试执行，但目标返回错误：" + Friendly(ex) + " 请到目标窗口确认实际状态。");
        }
    }

    private static Outcome Perform(AutomationElement element, Plan plan, UiElementInfo target, IssueGate gate)
    {
        // UIA property reads may block. Honor Esc and the deadline right up to the write.
        Outcome? BeforeWrite()
        {
            if (WindowTracker.Describe(new IntPtr(plan.Window.Handle)) != plan.Window ||
                RuntimeIdOf(element) != target.RuntimeId || element.Current.IsPassword ||
                element.Current.IsOffscreen || !element.Current.IsEnabled ||
                (element.Current.Name ?? string.Empty).Trim() != target.Name)
                return Refused("窗口或控件已变化，请重新预演。");
            if (!ConfirmationGate.IsCurrent(plan, DateTime.UtcNow))
                return Refused("预演已过期，请重新预演。");
            return gate.TryIssue() ? null : Refused("本次操作已取消。");
        }

        AutomationElement.AutomationElementInformation now = element.Current;
        if (now.IsPassword) return Refused("目标是密码框，已拒绝。");
        if (!now.IsEnabled || now.IsOffscreen) return Refused("目标控件已不可用或不可见，请重新预演。");

        switch (plan.Command.Kind)
        {
            case CommandKind.Click:
            {
                if (!element.TryGetCurrentPattern(InvokePattern.Pattern, out object pattern))
                {
                    return Refused("目标控件不再支持 InvokePattern。");
                }

                if (BeforeWrite() is { } refusal) return refusal;
                ((InvokePattern)pattern).Invoke();
                return new Outcome(true, "已发出点击请求", target.Label + "。请在目标窗口核对结果。");
            }

            case CommandKind.ScrollDown:
            case CommandKind.ScrollUp:
            {
                if (!element.TryGetCurrentPattern(ScrollPattern.Pattern, out object pattern))
                {
                    return Refused("目标区域不再支持 ScrollPattern。");
                }

                var scroll = (ScrollPattern)pattern;
                bool down = plan.Command.Kind == CommandKind.ScrollDown;
                double before = scroll.Current.VerticalScrollPercent;
                if (!scroll.Current.VerticallyScrollable || before < 0) return Refused("该区域当前不可垂直滚动。");
                if (down ? before >= 100 : before <= 0) return Refused(down ? "已经在底部，无需滚动。" : "已经在顶部，无需滚动。");

                if (BeforeWrite() is { } refusal) return refusal;
                scroll.ScrollVertical(down ? ScrollAmount.LargeIncrement : ScrollAmount.LargeDecrement);
                double after = scroll.Current.VerticalScrollPercent;
                if (after < 0 || (down ? after <= before : after >= before))
                    return new Outcome(false, "滚动结果未确认", "已请求滚动，但未观察到预期的位置变化，请查看目标窗口。");
                return new Outcome(true, down ? "已向下滚动" : "已向上滚动", $"{target.Label}：{before:0}% → {after:0}%。未移动鼠标。");
            }

            case CommandKind.TypeText:
            {
                if (!element.TryGetCurrentPattern(ValuePattern.Pattern, out object pattern))
                {
                    return Refused("目标输入框不再支持 ValuePattern。");
                }

                var value = (ValuePattern)pattern;
                if (value.Current.IsReadOnly) return Refused("目标输入框是只读的。");

                // 只追加：以写入前读到的内容为准，内容与预演时不同就放弃。
                string before = value.Current.Value ?? string.Empty;
                if (Safety.Stamp(before) != plan.ValueStamp) return Refused("输入框内容刚刚发生变化，没有写入。请重新预演。");

                string wanted = before + plan.Command.Argument;
                if (BeforeWrite() is { } refusal) return refusal;
                value.SetValue(wanted);
                string after = value.Current.Value ?? string.Empty;
                return after == wanted
                    ? new Outcome(true, "已输入", $"已在 {target.Label} 末尾追加 {plan.Command.Argument.Length} 个字符。未覆盖原有内容，未回车。")
                    : new Outcome(false, "写入结果未能确认", "已请求写入，但读回的内容与预期不一致。请到目标窗口检查，必要时手动修正。");
            }

            default:
                return Refused("这条指令没有可执行的动作。");
        }
    }

    /// <summary>输入类预演需要知道输入框当前内容的指纹；密码框在这里再拦一次，绝不读取。</summary>
    private static Plan Annotate(Plan plan, LiveSnapshot live)
    {
        if (plan.Status != PlanStatus.Ready || plan.Command.Kind != CommandKind.TypeText || plan.Target is null) return plan;

        AutomationElement? element = live.Find(plan.Target);
        if (element is null) return Planner.Reject(plan, "无法重新定位目标输入框。");
        if (element.Current.IsPassword) return Planner.Reject(plan, "目标是密码框，拒绝读取或输入。");
        if (!element.TryGetCurrentPattern(ValuePattern.Pattern, out object pattern))
        {
            return Planner.Reject(plan, "目标输入框不支持 ValuePattern，无法可靠输入。");
        }

        var value = (ValuePattern)pattern;
        if (value.Current.IsReadOnly) return Planner.Reject(plan, "目标输入框是只读的。");

        string existing = value.Current.Value ?? string.Empty;
        return plan with
        {
            ValueStamp = Safety.Stamp(existing),
            Detail = plan.Detail + (existing.Length == 0 ? " 输入框当前为空。" : $" 输入框已有 {existing.Length} 个字符，将保留并在其后追加。"),
        };
    }

    private static LiveSnapshot Snapshot(TargetWindow window, string? focusId)
    {
        var hwnd = new IntPtr(window.Handle);
        if (!NativeMethods.IsWindow(hwnd)) throw new RefusalException("目标窗口已关闭，请重新捕获。");
        if (NativeMethods.IsIconic(hwnd)) throw new RefusalException("目标窗口已最小化，无法读取可见控件。请先还原该窗口。");

        // 只缓存名称、类型、位置和能力标志；不缓存任何控件的值。
        var cache = new CacheRequest { AutomationElementMode = AutomationElementMode.Full };
        cache.Add(AutomationElement.RuntimeIdProperty);
        cache.Add(AutomationElement.NameProperty);
        cache.Add(AutomationElement.ControlTypeProperty);
        cache.Add(AutomationElement.BoundingRectangleProperty);
        cache.Add(AutomationElement.IsOffscreenProperty);
        cache.Add(AutomationElement.IsEnabledProperty);
        cache.Add(AutomationElement.IsPasswordProperty);
        cache.Add(AutomationElement.IsInvokePatternAvailableProperty);
        cache.Add(AutomationElement.IsScrollPatternAvailableProperty);
        cache.Add(AutomationElement.IsValuePatternAvailableProperty);
        cache.Add(ScrollPattern.VerticallyScrollableProperty);
        cache.Add(ValuePattern.IsReadOnlyProperty);

        Condition visible = new AndCondition(
            Automation.ControlViewCondition,
            new PropertyCondition(AutomationElement.IsOffscreenProperty, false),
            new PropertyCondition(AutomationElement.IsEnabledProperty, true));

        AutomationElement root;
        AutomationElementCollection found;
        using (cache.Activate())
        {
            root = AutomationElement.FromHandle(hwnd);
            found = root.FindAll(TreeScope.Descendants, visible);
        }

        var infos = new List<UiElementInfo>();
        var elements = new List<AutomationElement>();
        bool incomplete = false;

        void Add(AutomationElement candidate)
        {
            try
            {
                UiElementInfo? info = Describe(candidate, focusId);
                if (info is null) return;
                infos.Add(info);
                elements.Add(candidate);
            }
            catch (Exception)
            {
                incomplete = true;
            }
        }

        Add(root);
        foreach (AutomationElement element in found)
        {
            if (infos.Count >= MaxElements)
            {
                incomplete = true;
                break;
            }

            Add(element);
        }

        return new LiveSnapshot(new UiSnapshot(window, infos, incomplete), elements);
    }

    private static UiElementInfo? Describe(AutomationElement element, string? focusId)
    {
        AutomationElement.AutomationElementInformation cached = element.Cached;
        if (cached.IsOffscreen || !cached.IsEnabled) return null;

        var rect = cached.BoundingRectangle;
        if (rect.IsEmpty || !double.IsFinite(rect.X) || !double.IsFinite(rect.Y) ||
            !double.IsFinite(rect.Width) || !double.IsFinite(rect.Height) || rect.Width < 1 || rect.Height < 1)
        {
            return null;
        }

        string id = RuntimeIdOf(element);
        string name = (cached.Name ?? string.Empty).Trim();
        bool hasFocus = focusId != null && id == focusId;
        bool canInvoke = Flag(element, AutomationElement.IsInvokePatternAvailableProperty);
        bool canScroll = Flag(element, AutomationElement.IsScrollPatternAvailableProperty) && Flag(element, ScrollPattern.VerticallyScrollableProperty);
        bool canSetValue = Flag(element, AutomationElement.IsValuePatternAvailableProperty) && !Flag(element, ValuePattern.IsReadOnlyProperty);
        if (name.Length == 0 && !canInvoke && !canScroll && !canSetValue && !hasFocus) return null;

        string kind = cached.ControlType?.ProgrammaticName ?? "ControlType.Custom";
        if (kind.StartsWith("ControlType.", StringComparison.Ordinal)) kind = kind["ControlType.".Length..];

        return new UiElementInfo(
            id,
            name,
            kind,
            new Bounds(ToInt(rect.X), ToInt(rect.Y), ToInt(rect.Width), ToInt(rect.Height)),
            cached.IsPassword,
            canInvoke,
            canScroll,
            canSetValue,
            hasFocus);
    }

    private static bool Flag(AutomationElement element, AutomationProperty property) =>
        element.GetCachedPropertyValue(property) is true;

    private static int ToInt(double value) => (int)Math.Clamp(Math.Round(value), -1_000_000, 1_000_000);

    private static string RuntimeIdOf(AutomationElement element)
    {
        try
        {
            int[] id = element.GetRuntimeId();
            return id is { Length: > 0 } ? string.Join(".", id) : string.Empty;
        }
        catch (Exception)
        {
            return string.Empty;
        }
    }

    private static Outcome Refused(string detail) => new(false, "未执行", detail);

    private static string Friendly(Exception ex) => ex switch
    {
        RefusalException => ex.Message,
        TimeoutException => "目标窗口未在时限内响应，已放弃。",
        ElementNotAvailableException => "目标窗口或控件已不存在，请重新捕获。",
        ElementNotEnabledException => "目标控件当前不可用。",
        UnauthorizedAccessException => "无权访问目标窗口（它可能以管理员身份运行）。",
        COMException { HResult: AccessDenied } => "无权访问目标窗口（它可能以管理员身份运行）。",
        _ => "UI Automation 调用失败：" + ex.Message,
    };
}
