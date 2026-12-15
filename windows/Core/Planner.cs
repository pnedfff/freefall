using System;
using System.Collections.Generic;
using System.Linq;

namespace Freefall.Core;

/// <summary>根据指令和控件快照决定“做什么、对谁做”。纯计算，没有任何副作用。</summary>
public static class Planner
{
    public const int MaxListed = 12;
    public static readonly TimeSpan Validity = TimeSpan.FromSeconds(30);

    private const string IncompleteReason = "目标窗口的控件读取不完整（数量过多或部分读取失败），无法可靠判断唯一目标。";

    private readonly record struct Verdict(
        PlanStatus Status,
        string Title,
        string Detail,
        UiElementInfo? Target = null,
        IReadOnlyList<UiElementInfo>? Matches = null);

    public static Plan Build(VoiceCommand command, UiSnapshot snapshot, DateTime nowUtc)
    {
        Verdict verdict = command.Kind switch
        {
            CommandKind.Find => Find(command.Argument, snapshot),
            CommandKind.Click => Click(command.Argument, snapshot),
            CommandKind.TypeText => TypeText(command.Argument, snapshot),
            CommandKind.ScrollDown => Scroll(true, snapshot),
            CommandKind.ScrollUp => Scroll(false, snapshot),
            _ => Refuse("不支持的指令。"),
        };

        if (verdict.Status == PlanStatus.Ready && verdict.Target is { } target &&
            (target.RuntimeId.Length == 0 || snapshot.Elements.Count(e => e.RuntimeId == target.RuntimeId) != 1))
        {
            verdict = Refuse("无法为目标控件建立唯一、可核对的标识，无法可靠执行。", new[] { target });
        }

        IReadOnlyList<UiElementInfo> matches = verdict.Matches
            ?? (verdict.Target is null ? Array.Empty<UiElementInfo>() : new[] { verdict.Target });
        return new Plan(verdict.Status, command, snapshot.Window, verdict.Title, verdict.Detail, verdict.Target, matches, nowUtc);
    }

    public static Plan Failed(VoiceCommand command, TargetWindow window, string detail, DateTime nowUtc) =>
        new(PlanStatus.Refused, command, window, "无法预演", detail, null, Array.Empty<UiElementInfo>(), nowUtc);

    public static Plan Reject(Plan plan, string reason) =>
        plan with { Status = PlanStatus.Refused, Title = "已拒绝", Detail = reason, Target = null };

    public static string Normalize(string text) =>
        string.Concat(text.Where(c => !char.IsWhiteSpace(c))).ToLowerInvariant();

    private static Verdict Find(string argument, UiSnapshot snapshot)
    {
        string key = Normalize(argument);
        var matches = snapshot.Elements
            .Where(e => e.Name.Length > 0 && Normalize(e.Name).Contains(key))
            .OrderBy(e => Normalize(e.Name) == key ? 0 : 1)
            .ToList();
        string detail = "仅定位，不执行任何操作。" + (snapshot.Incomplete ? " 注意：控件读取不完整，结果可能有遗漏。" : string.Empty);
        return matches.Count == 0
            ? new Verdict(PlanStatus.Info, $"未找到包含「{argument}」的可见控件", detail)
            : new Verdict(PlanStatus.Info, $"找到 {matches.Count} 个包含「{argument}」的可见控件", detail, null, matches);
    }

    private static Verdict Click(string argument, UiSnapshot snapshot)
    {
        if (snapshot.Incomplete) return Refuse(IncompleteReason);
        if (Safety.FindSensitive(argument) is { } word) return Refuse(SensitiveReason(word));

        string key = Normalize(argument);
        var named = snapshot.Elements.Where(e => e.Name.Length > 0 && Normalize(e.Name).Contains(key)).ToList();
        if (named.Count == 0) return Refuse($"未找到名称包含「{argument}」的可见控件。");

        var clickable = named.Where(e => e.CanInvoke && !e.IsPassword).ToList();
        if (clickable.Count == 0)
        {
            return Refuse($"找到 {named.Count} 个匹配控件，但都不支持 InvokePattern，无法在不接管鼠标的前提下可靠点击。", named);
        }

        var exact = clickable.Where(e => Normalize(e.Name) == key).ToList();
        var pool = exact.Count > 0 ? exact : clickable;
        if (pool.Count != 1)
        {
            return Refuse($"有 {pool.Count} 个可点击的匹配控件，无法确定唯一目标。请使用更完整的名称。", pool);
        }

        UiElementInfo target = pool[0];
        if (Safety.FindSensitive(target.Name) is { } hit) return Refuse(SensitiveReason(hit), pool);
        return new Verdict(
            PlanStatus.Ready,
            $"将点击 {target.Label}",
            "方式：UI Automation InvokePattern，不移动鼠标、不发送按键。点击“确认执行”后才会真正操作。",
            target);
    }

    private static Verdict TypeText(string text, UiSnapshot snapshot)
    {
        if (snapshot.Incomplete) return Refuse(IncompleteReason);

        UiElementInfo? target = null;
        if (snapshot.Elements.FirstOrDefault(e => e.HasFocus) is { } focus)
        {
            if (focus.IsPassword) return Refuse("捕获时焦点在密码框，拒绝读取或输入。", new[] { focus });
            if (focus.IsTextInput)
            {
                target = focus;
            }
            else if (focus.Kind is "Edit" or "Document")
            {
                return Refuse("捕获时焦点所在的文本控件不支持 ValuePattern 写入，无法在不模拟键盘的前提下可靠输入。", new[] { focus });
            }
        }

        if (target is null)
        {
            var inputs = snapshot.Elements.Where(e => e.IsTextInput).ToList();
            if (inputs.Count == 0)
            {
                return Refuse(snapshot.Elements.Any(e => e.IsPassword)
                    ? "只找到密码框，拒绝输入。"
                    : "未找到支持 ValuePattern 的可编辑输入框。");
            }

            if (inputs.Count > 1)
            {
                return Refuse($"有 {inputs.Count} 个输入框，无法确定唯一目标。请先在目标窗口中点一下要输入的框，再按 Ctrl+Alt+Space 重新捕获。", inputs);
            }

            target = inputs[0];
        }

        return new Verdict(
            PlanStatus.Ready,
            $"将输入「{text}」到 {target.Label}",
            "方式：UI Automation ValuePattern，在已有内容末尾追加；不覆盖、不回车、不使用剪贴板。",
            target);
    }

    private static Verdict Scroll(bool down, UiSnapshot snapshot)
    {
        if (snapshot.Incomplete) return Refuse(IncompleteReason);

        var areas = snapshot.Elements.Where(e => e.CanScrollVertically).ToList();
        if (areas.Count == 0) return Refuse("未找到支持 ScrollPattern 的可垂直滚动区域，无法在不接管鼠标滚轮的前提下滚动。");

        UiElementInfo? target = areas.Count == 1 ? areas[0] : null;
        if (target is null && snapshot.Elements.FirstOrDefault(e => e.HasFocus) is { } focus)
        {
            // 多个滚动区时，只接受“包住捕获时焦点、且面积严格最小”的那一个。
            var around = areas.Where(a => a.Bounds.Contains(focus.Bounds)).OrderBy(a => a.Bounds.Area).ToList();
            if (around.Count == 1 || (around.Count > 1 && around[0].Bounds.Area < around[1].Bounds.Area)) target = around[0];
        }

        if (target is null)
        {
            return Refuse($"有 {areas.Count} 个可滚动区域，无法确定唯一目标。请先在目标窗口中点一下要滚动的区域，再按 Ctrl+Alt+Space 重新捕获。", areas);
        }

        return new Verdict(
            PlanStatus.Ready,
            $"将{(down ? "向下" : "向上")}滚动一页：{target.Label}",
            "方式：UI Automation ScrollPattern，不移动鼠标、不发送按键。",
            target);
    }

    private static Verdict Refuse(string detail, IReadOnlyList<UiElementInfo>? matches = null) =>
        new(PlanStatus.Refused, "已拒绝", detail, null, matches);

    private static string SensitiveReason(string word) =>
        $"该操作涉及敏感动作（{word}），已拒绝。此类操作请在目标窗口中亲手完成。";
}

/// <summary>确认执行前的两道核对：先核对预演本身，再核对目标窗口与控件是否仍然一致。</summary>
public static class ConfirmationGate
{
    public static bool IsCurrent(Plan plan, DateTime nowUtc) =>
        nowUtc >= plan.CreatedUtc && nowUtc - plan.CreatedUtc < Planner.Validity;

    public static string? Check(Plan? plan, string? currentDraft, DateTime nowUtc)
    {
        if (plan is null || plan.Status != PlanStatus.Ready || plan.Target is null)
        {
            return "没有可执行的预演结果，请先预演。";
        }

        if (!IsCurrent(plan, nowUtc))
        {
            return $"预演已过期（超过 {Planner.Validity.TotalSeconds:0} 秒），请重新预演。";
        }

        if (CommandParser.Parse(currentDraft).Command != plan.Command)
        {
            return "草稿已修改，与预演内容不一致，请重新预演。";
        }

        return null;
    }

    public static string? Recheck(Plan plan, TargetWindow? currentWindow, Plan fresh)
    {
        if (currentWindow is null || currentWindow != plan.Window)
        {
            return "目标窗口已关闭，或标题、进程与预演时不同。请重新捕获并预演。";
        }

        if (fresh.Status != PlanStatus.Ready || fresh.Target is null)
        {
            return "重新核对未通过：" + fresh.Detail;
        }

        if (fresh.Target != plan.Target)
        {
            return "目标控件已变化（标识、名称、位置或状态不同）。请重新预演。";
        }

        if (fresh.ValueStamp != plan.ValueStamp)
        {
            return "输入框内容在预演后发生了变化。请重新预演。";
        }

        return null;
    }
}
