using System;
using System.Collections.Generic;

namespace Freefall.Core;

public enum CommandKind { Find, Click, ScrollDown, ScrollUp, TypeText }

public sealed record VoiceCommand(CommandKind Kind, string Argument);

public sealed record TargetWindow(long Handle, int ProcessId, string Title, string ProcessName)
{
    public string DisplayTitle => Title.Length == 0 ? "（无标题窗口）" : Title;
}

public readonly record struct Bounds(int X, int Y, int Width, int Height)
{
    public long Area => (long)Width * Height;

    public bool Contains(Bounds other) =>
        other.X >= X && other.Y >= Y &&
        other.X + other.Width <= X + Width && other.Y + other.Height <= Y + Height;

    public override string ToString() => $"({X}, {Y}) {Width}×{Height}";
}

/// <summary>一个可见控件的只读描述。不包含控件的值，密码框的内容从不读取。</summary>
public sealed record UiElementInfo(
    string RuntimeId,
    string Name,
    string Kind,
    Bounds Bounds,
    bool IsPassword,
    bool CanInvoke,
    bool CanScrollVertically,
    bool CanSetValue,
    bool HasFocus)
{
    public bool IsTextInput => CanSetValue && !IsPassword && (Kind is "Edit" or "Document");

    public string Label
    {
        get
        {
            string name = Name.Length == 0 ? "未命名" : Name.Length > 48 ? Name[..48] + "…" : Name;
            return $"{ControlKinds.Label(Kind, IsPassword)}「{name}」";
        }
    }

    public string Meta
    {
        get
        {
            var traits = new List<string> { "位置 " + Bounds };
            if (IsPassword) traits.Add("密码框（不读取、不输入）");
            if (CanInvoke) traits.Add("可点击");
            if (IsTextInput) traits.Add("可输入");
            if (CanScrollVertically) traits.Add("可滚动");
            if (HasFocus) traits.Add("捕获时的焦点");
            return string.Join(" · ", traits);
        }
    }
}

public sealed record UiSnapshot(TargetWindow Window, IReadOnlyList<UiElementInfo> Elements, bool Incomplete);

public enum PlanStatus { Info, Ready, Refused }

/// <summary>一次预演的结果。只有 Ready 才允许在用户确认后执行，且只能执行一次。</summary>
public sealed record Plan(
    PlanStatus Status,
    VoiceCommand Command,
    TargetWindow Window,
    string Title,
    string Detail,
    UiElementInfo? Target,
    IReadOnlyList<UiElementInfo> Matches,
    DateTime CreatedUtc)
{
    public string? FocusId { get; init; }

    public string? ValueStamp { get; init; }
}

public sealed record Outcome(bool Success, string Title, string Detail);

public static class ControlKinds
{
    private static readonly Dictionary<string, string> Labels = new(StringComparer.Ordinal)
    {
        ["Button"] = "按钮",
        ["SplitButton"] = "拆分按钮",
        ["Hyperlink"] = "链接",
        ["Edit"] = "输入框",
        ["Document"] = "文档",
        ["Text"] = "文本",
        ["CheckBox"] = "复选框",
        ["RadioButton"] = "单选按钮",
        ["ComboBox"] = "下拉框",
        ["List"] = "列表",
        ["ListItem"] = "列表项",
        ["Menu"] = "菜单",
        ["MenuBar"] = "菜单栏",
        ["MenuItem"] = "菜单项",
        ["Tab"] = "选项卡组",
        ["TabItem"] = "选项卡",
        ["Tree"] = "树",
        ["TreeItem"] = "树节点",
        ["DataGrid"] = "表格",
        ["DataItem"] = "数据项",
        ["Table"] = "表格",
        ["Header"] = "表头",
        ["HeaderItem"] = "表头项",
        ["Pane"] = "面板",
        ["Window"] = "窗口",
        ["Group"] = "分组",
        ["Image"] = "图像",
        ["ToolBar"] = "工具栏",
        ["StatusBar"] = "状态栏",
        ["TitleBar"] = "标题栏",
        ["ScrollBar"] = "滚动条",
        ["Slider"] = "滑块",
        ["Spinner"] = "微调框",
        ["ProgressBar"] = "进度条",
        ["ToolTip"] = "提示",
        ["Calendar"] = "日历",
        ["Custom"] = "自定义控件",
    };

    public static string Label(string kind, bool isPassword = false) =>
        isPassword ? "密码框" : Labels.TryGetValue(kind, out var label) ? label : kind;
}
