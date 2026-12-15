using System;
using Freefall.Core;

namespace Freefall.Tests;

/// <summary>纯逻辑测试：不依赖 Windows，可在 macOS / Linux 上用 dotnet run 执行。失败时退出码为 1。</summary>
internal static class Program
{
    private static readonly TargetWindow Window = new(0x1234, 42, "示例窗口", "demo");
    private static readonly DateTime T0 = new(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc);
    private static int _passed;
    private static int _failed;

    private static int Main()
    {
        Run("指令解析", ParserTests);
        Run("敏感词与指纹", SafetyTests);
        Run("点击与查找", ClickAndFindTests);
        Run("输入", TypeTests);
        Run("滚动", ScrollTests);
        Run("确认门", GateTests);

        Console.WriteLine($"通过 {_passed}，失败 {_failed}");
        return _failed == 0 ? 0 : 1;
    }

    private static void ParserTests()
    {
        Check("查找 带空格", Parse("查找 搜索") == new VoiceCommand(CommandKind.Find, "搜索"));
        Check("点击 无空格且带句号", Parse("点击搜索。") == new VoiceCommand(CommandKind.Click, "搜索"));
        Check("点击 去掉引号", Parse("点击 「搜索」。") == new VoiceCommand(CommandKind.Click, "搜索"));
        Check("单击 同义词", Parse("单击：设置") == new VoiceCommand(CommandKind.Click, "设置"));
        Check("向下滚动", Parse("向下滚动") == new VoiceCommand(CommandKind.ScrollDown, string.Empty));
        Check("向下滚动 容忍空格和标点", Parse(" 向 下 滚动！") == new VoiceCommand(CommandKind.ScrollDown, string.Empty));
        Check("向上滚动", Parse("向上滚动") == new VoiceCommand(CommandKind.ScrollUp, string.Empty));
        Check("输入 带空格", Parse("输入 你好") == new VoiceCommand(CommandKind.TypeText, "你好"));
        Check("输入 保留内部空格", Parse("输入你好 世界") == new VoiceCommand(CommandKind.TypeText, "你好 世界"));
        Check("输入 敏感词只是文字", Parse("输入 发送") == new VoiceCommand(CommandKind.TypeText, "发送"));

        Check("输入 缺少文字", Parse("输入") is null && CommandParser.Parse("输入").Error is not null);
        Check("点击 缺少目标", Parse("点击 ") is null);
        Check("空草稿", Parse(string.Empty) is null && Parse(null) is null);
        Check("未知指令", Parse("打开 记事本") is null);
        Check("拒绝换行", Parse("点击 a\nb") is null);
        Check("目标过长", Parse("查找 " + new string('字', CommandParser.MaxTargetLength + 1)) is null);
        Check("输入过长", Parse("输入 " + new string('字', CommandParser.MaxTextLength + 1)) is null);
    }

    private static void SafetyTests()
    {
        Check("发送 命中", Safety.FindSensitive("发送") == "发送");
        Check("搜索 不命中", Safety.FindSensitive("搜索") is null);
        Check("带空格的敏感词", Safety.FindSensitive("删 除") is not null);
        Check("复合敏感词", Safety.FindSensitive("确认支付") is not null);
        Check("英文整词命中", Safety.FindSensitive("Send message") is not null);
        Check("英文子串不命中", Safety.FindSensitive("Information") is null);
        Check("空文本", Safety.FindSensitive(null) is null && Safety.FindSensitive(string.Empty) is null);

        Check("指纹区分内容", Safety.Stamp("a") != Safety.Stamp("b"));
        Check("指纹稳定", Safety.Stamp("你好") == Safety.Stamp("你好"));

        var issued = new IssueGate();
        Check("发出后不能取消", issued.TryIssue() && !issued.TryAbort() && !issued.TryIssue());
        var aborted = new IssueGate();
        Check("取消后不能发出", aborted.TryAbort() && !aborted.TryIssue());
    }

    private static void ClickAndFindTests()
    {
        Plan unique = Build("点击 搜索", Snap(
            El("1", "搜索", "Button", invoke: true),
            El("2", "设置", "Button", y: 40, invoke: true)));
        Check("唯一按钮可预演", unique.Status == PlanStatus.Ready && unique.Target?.RuntimeId == "1");

        Plan duplicated = Build("点击 搜索", Snap(
            El("1", "搜索", "Button", invoke: true),
            El("2", "搜索", "Button", y: 40, invoke: true)));
        Check("多个同名按钮拒绝", duplicated.Status == PlanStatus.Refused && duplicated.Target is null && duplicated.Matches.Count == 2);

        Plan exact = Build("点击 搜索", Snap(
            El("1", "搜索", "Button", invoke: true),
            El("2", "搜索设置", "Button", y: 40, invoke: true)));
        Check("完全同名优先", exact.Status == PlanStatus.Ready && exact.Target?.RuntimeId == "1");

        Plan partial = Build("点击 搜索", Snap(El("1", "搜索(S)", "Button", invoke: true)));
        Check("唯一的包含匹配可预演", partial.Status == PlanStatus.Ready);

        Plan ambiguousPartial = Build("点击 搜", Snap(
            El("1", "搜索", "Button", invoke: true),
            El("2", "搜一搜", "Button", y: 40, invoke: true)));
        Check("多个包含匹配拒绝", ambiguousPartial.Status == PlanStatus.Refused);

        Plan labelOnly = Build("点击 搜索", Snap(El("1", "搜索", "Text")));
        Check("不支持 Invoke 的控件拒绝", labelOnly.Status == PlanStatus.Refused);

        Plan missing = Build("点击 搜索", Snap(El("1", "设置", "Button", invoke: true)));
        Check("找不到目标拒绝", missing.Status == PlanStatus.Refused);

        Plan sensitiveArgument = Build("点击 删除", Snap(El("1", "删除", "Button", invoke: true)));
        Check("敏感指令拒绝", sensitiveArgument.Status == PlanStatus.Refused);

        Plan sensitiveTarget = Build("点击 文件", Snap(El("1", "文件删除", "Button", invoke: true)));
        Check("目标名称敏感拒绝", sensitiveTarget.Status == PlanStatus.Refused && sensitiveTarget.Target is null);

        Plan incomplete = Planner.Build(Command("点击 搜索"), new UiSnapshot(Window, new[] { El("1", "搜索", "Button", invoke: true) }, true), T0);
        Check("快照不完整拒绝", incomplete.Status == PlanStatus.Refused);

        Plan noIdentity = Build("点击 搜索", Snap(El(string.Empty, "搜索", "Button", invoke: true)));
        Check("没有标识拒绝", noIdentity.Status == PlanStatus.Refused);

        Plan sharedIdentity = Build("点击 搜索", Snap(
            El("1", "搜索", "Button", invoke: true),
            El("1", "其他", "Text", y: 40)));
        Check("标识不唯一拒绝", sharedIdentity.Status == PlanStatus.Refused);

        Plan found = Build("查找 搜索", Snap(
            El("1", "搜索设置", "Button", invoke: true),
            El("2", "搜索", "Text", y: 40)));
        Check("查找只给出信息", found.Status == PlanStatus.Info && found.Target is null && found.Matches.Count == 2);
        Check("查找结果完全同名在前", found.Matches[0].RuntimeId == "2");

        Plan foundSensitive = Build("查找 删除", Snap(El("1", "删除", "Button", invoke: true)));
        Check("查找敏感词也只给出信息", foundSensitive.Status == PlanStatus.Info && foundSensitive.Matches.Count == 1);

        Plan notFound = Build("查找 搜索", Snap(El("1", "设置", "Button", invoke: true)));
        Check("查找无结果", notFound.Status == PlanStatus.Info && notFound.Matches.Count == 0);
    }

    private static void TypeTests()
    {
        Plan focused = Build("输入 你好", Snap(
            El("1", "用户名", "Edit", edit: true, focus: true),
            El("2", "备注", "Edit", y: 40, edit: true)));
        Check("输入到捕获时的焦点框", focused.Status == PlanStatus.Ready && focused.Target?.RuntimeId == "1");

        Plan passwordFocused = Build("输入 你好", Snap(
            El("1", "密码", "Edit", edit: true, password: true, focus: true),
            El("2", "用户名", "Edit", y: 40, edit: true)));
        Check("焦点在密码框拒绝", passwordFocused.Status == PlanStatus.Refused && passwordFocused.Target is null);

        Plan several = Build("输入 你好", Snap(
            El("1", "用户名", "Edit", edit: true),
            El("2", "备注", "Edit", y: 40, edit: true)));
        Check("多个输入框且无焦点拒绝", several.Status == PlanStatus.Refused && several.Matches.Count == 2);

        Plan single = Build("输入 你好", Snap(
            El("1", "用户名", "Edit", edit: true),
            El("2", "密码", "Edit", y: 40, edit: true, password: true)));
        Check("密码框不算候选", single.Status == PlanStatus.Ready && single.Target?.RuntimeId == "1");

        Plan onlyPassword = Build("输入 你好", Snap(El("1", "密码", "Edit", edit: true, password: true)));
        Check("只有密码框拒绝", onlyPassword.Status == PlanStatus.Refused);

        Plan readOnlyFocus = Build("输入 你好", Snap(
            El("1", "说明", "Edit", focus: true),
            El("2", "备注", "Edit", y: 40, edit: true)));
        Check("焦点文本框不可写时拒绝而不是改投别处", readOnlyFocus.Status == PlanStatus.Refused);

        Plan buttonFocus = Build("输入 你好", Snap(
            El("1", "查询", "Button", invoke: true, focus: true),
            El("2", "关键词", "Edit", y: 40, edit: true)));
        Check("焦点在非文本控件时使用唯一输入框", buttonFocus.Status == PlanStatus.Ready && buttonFocus.Target?.RuntimeId == "2");

        Plan none = Build("输入 你好", Snap(El("1", "搜索", "Button", invoke: true)));
        Check("没有输入框拒绝", none.Status == PlanStatus.Refused);
    }

    private static void ScrollTests()
    {
        Plan single = Build("向下滚动", Snap(El("1", string.Empty, "Pane", scroll: true, w: 500, h: 500)));
        Check("唯一滚动区可预演", single.Status == PlanStatus.Ready && single.Target?.RuntimeId == "1");

        Plan none = Build("向下滚动", Snap(El("1", "搜索", "Button", invoke: true)));
        Check("没有滚动区拒绝", none.Status == PlanStatus.Refused);

        Plan several = Build("向上滚动", Snap(
            El("1", string.Empty, "Pane", scroll: true, w: 300, h: 500),
            El("2", string.Empty, "List", y: 600, scroll: true, w: 300, h: 300)));
        Check("多个滚动区且无焦点拒绝", several.Status == PlanStatus.Refused && several.Matches.Count == 2);

        Plan nested = Build("向上滚动", Snap(
            El("1", string.Empty, "Pane", scroll: true, w: 800, h: 800),
            El("2", string.Empty, "List", y: 100, scroll: true, w: 300, h: 300),
            El("3", "项目", "ListItem", y: 120, focus: true)));
        Check("嵌套滚动区取包住焦点的最内层", nested.Status == PlanStatus.Ready && nested.Target?.RuntimeId == "2");

        Plan sameSize = Build("向下滚动", Snap(
            El("1", string.Empty, "Pane", scroll: true, w: 300, h: 300),
            El("2", string.Empty, "List", scroll: true, w: 300, h: 300),
            El("3", "项目", "ListItem", y: 20, focus: true)));
        Check("同样大小的滚动区无法区分时拒绝", sameSize.Status == PlanStatus.Refused);

        Check("包含判断", new Bounds(0, 0, 100, 100).Contains(new Bounds(10, 10, 50, 50)) && !new Bounds(0, 0, 100, 100).Contains(new Bounds(60, 60, 50, 50)));
    }

    private static void GateTests()
    {
        UiSnapshot snapshot = Snap(El("1", "搜索", "Button", invoke: true));
        Plan plan = Build("点击 搜索", snapshot);
        Check("前置：预演就绪", plan.Status == PlanStatus.Ready);

        Check("有效期内草稿一致通过", ConfirmationGate.Check(plan, "点击 搜索", T0.AddSeconds(10)) is null);
        Check("等价草稿通过", ConfirmationGate.Check(plan, "点击搜索", T0.AddSeconds(10)) is null);
        Check("草稿改动拒绝", ConfirmationGate.Check(plan, "点击 设置", T0.AddSeconds(10)) is not null);
        Check("草稿清空拒绝", ConfirmationGate.Check(plan, string.Empty, T0.AddSeconds(10)) is not null);
        Check("到期瞬间不得再发出动作", !ConfirmationGate.IsCurrent(plan, T0 + Planner.Validity));
        Check("过期拒绝", ConfirmationGate.Check(plan, "点击 搜索", T0 + Planner.Validity + TimeSpan.FromSeconds(1)) is not null);
        Check("时间倒退拒绝", ConfirmationGate.Check(plan, "点击 搜索", T0.AddSeconds(-1)) is not null);
        Check("没有预演拒绝", ConfirmationGate.Check(null, "点击 搜索", T0) is not null);

        Plan info = Build("查找 搜索", snapshot);
        Check("查找结果不可确认执行", ConfirmationGate.Check(info, "查找 搜索", T0) is not null);
        Plan refused = Build("点击 删除", snapshot);
        Check("被拒绝的预演不可确认执行", ConfirmationGate.Check(refused, "点击 删除", T0) is not null);

        Plan same = Build("点击 搜索", Snap(El("1", "搜索", "Button", invoke: true)));
        Check("复核一致通过", ConfirmationGate.Recheck(plan, Window, same) is null);
        Check("窗口标题变化拒绝", ConfirmationGate.Recheck(plan, Window with { Title = "其他窗口" }, same) is not null);
        Check("窗口进程变化拒绝", ConfirmationGate.Recheck(plan, Window with { ProcessId = 43 }, same) is not null);
        Check("窗口消失拒绝", ConfirmationGate.Recheck(plan, null, same) is not null);

        Plan moved = Build("点击 搜索", Snap(El("1", "搜索", "Button", y: 5, invoke: true)));
        Check("控件位置变化拒绝", ConfirmationGate.Recheck(plan, Window, moved) is not null);
        Plan replaced = Build("点击 搜索", Snap(El("9", "搜索", "Button", invoke: true)));
        Check("控件标识变化拒绝", ConfirmationGate.Recheck(plan, Window, replaced) is not null);
        Plan nowAmbiguous = Build("点击 搜索", Snap(
            El("1", "搜索", "Button", invoke: true),
            El("2", "搜索", "Button", y: 40, invoke: true)));
        Check("复核时出现多目标拒绝", ConfirmationGate.Recheck(plan, Window, nowAmbiguous) is not null);

        Plan typed = Build("输入 你好", Snap(El("1", "备注", "Edit", edit: true))) with { ValueStamp = Safety.Stamp("a") };
        Check("输入框内容未变通过", ConfirmationGate.Recheck(typed, Window, typed with { ValueStamp = Safety.Stamp("a") }) is null);
        Check("输入框内容变化拒绝", ConfirmationGate.Recheck(typed, Window, typed with { ValueStamp = Safety.Stamp("ab") }) is not null);
    }

    private static VoiceCommand? Parse(string? draft) => CommandParser.Parse(draft).Command;

    private static VoiceCommand Command(string draft) =>
        CommandParser.Parse(draft).Command ?? throw new InvalidOperationException("测试草稿无法解析：" + draft);

    private static Plan Build(string draft, UiSnapshot snapshot) => Planner.Build(Command(draft), snapshot, T0);

    private static UiSnapshot Snap(params UiElementInfo[] elements) => new(Window, elements, false);

    private static UiElementInfo El(
        string id,
        string name,
        string kind,
        int y = 0,
        bool invoke = false,
        bool scroll = false,
        bool edit = false,
        bool password = false,
        bool focus = false,
        int w = 100,
        int h = 30) =>
        new(id, name, kind, new Bounds(10, y, w, h), password, invoke, scroll, edit, focus);

    private static void Run(string group, Action tests)
    {
        Console.WriteLine("== " + group);
        try
        {
            tests();
        }
        catch (Exception ex)
        {
            _failed++;
            Console.WriteLine($"  失败：{group} 抛出异常 {ex.GetType().Name}: {ex.Message}");
        }
    }

    private static void Check(string name, bool ok)
    {
        if (ok)
        {
            _passed++;
            return;
        }

        _failed++;
        Console.WriteLine("  失败：" + name);
    }
}
