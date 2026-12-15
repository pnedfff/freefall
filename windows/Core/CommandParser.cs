using System;
using System.Linq;

namespace Freefall.Core;

public readonly record struct ParseResult(VoiceCommand? Command, string? Error);

/// <summary>把草稿文字解析成单步指令。只认固定句式，认不出就报错，不做猜测。</summary>
public static class CommandParser
{
    public const int MaxTargetLength = 40;
    public const int MaxTextLength = 200;
    public const string Usage = "支持的指令：查找 X、点击 X、向下滚动、向上滚动、输入 X。";

    private static readonly string[] FindVerbs = { "查找", "寻找" };
    private static readonly string[] ClickVerbs = { "点击", "单击", "点一下" };
    private static readonly string[] TypeVerbs = { "输入", "键入" };
    private static readonly string[] ScrollDownPhrases = { "向下滚动", "往下滚动", "向下滑动", "往下滑动", "向下翻", "往下翻", "下滚" };
    private static readonly string[] ScrollUpPhrases = { "向上滚动", "往上滚动", "向上滑动", "往上滑动", "向上翻", "往上翻", "上滚" };
    private static readonly char[] Punctuation = "。．.，,、；;！!？?：:".ToCharArray();
    private static readonly char[] Quotes = "\"'“”‘’「」『』".ToCharArray();
    private static readonly char[] Separators = { ' ', '\t', ':', '：', ',', '，' };

    public static ParseResult Parse(string? draft)
    {
        string text = (draft ?? string.Empty).Replace('\u3000', ' ').Trim();
        if (text.Length == 0) return Fail("请先说出或输入一条指令。" + Usage);
        if (text.Any(c => char.IsControl(c))) return Fail("指令不能包含换行或控制字符。");

        string compact = string.Concat(text.Where(c => !char.IsWhiteSpace(c))).TrimEnd(Punctuation);
        if (ScrollDownPhrases.Contains(compact)) return Ok(CommandKind.ScrollDown, string.Empty);
        if (ScrollUpPhrases.Contains(compact)) return Ok(CommandKind.ScrollUp, string.Empty);

        if (TryStrip(text, TypeVerbs, out string rest))
        {
            if (rest.Length == 0) return Fail("请说明要输入的文字，例如：输入 你好。");
            if (rest.Length > MaxTextLength) return Fail($"要输入的文字过长（最多 {MaxTextLength} 个字符）。");
            return Ok(CommandKind.TypeText, rest);
        }

        if (TryStrip(text, FindVerbs, out rest)) return Target(CommandKind.Find, rest, "查找");
        if (TryStrip(text, ClickVerbs, out rest)) return Target(CommandKind.Click, rest, "点击");
        return Fail("无法识别这条指令。" + Usage);
    }

    private static ParseResult Target(CommandKind kind, string rest, string verb)
    {
        string name = rest.TrimEnd(Punctuation).Trim(Quotes).Trim();
        if (name.Length == 0) return Fail($"请说明要{verb}的控件文字，例如：{verb} 搜索。");
        if (name.Length > MaxTargetLength) return Fail($"控件文字过长（最多 {MaxTargetLength} 个字符）。");
        return Ok(kind, name);
    }

    private static bool TryStrip(string text, string[] verbs, out string rest)
    {
        foreach (string verb in verbs)
        {
            if (!text.StartsWith(verb, StringComparison.Ordinal)) continue;
            rest = text[verb.Length..].TrimStart(Separators).Trim();
            return true;
        }

        rest = string.Empty;
        return false;
    }

    private static ParseResult Ok(CommandKind kind, string argument) => new(new VoiceCommand(kind, argument), null);

    private static ParseResult Fail(string error) => new(null, error);
}
