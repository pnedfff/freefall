using System;
using System.Collections.Generic;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

namespace Freefall.Core;

public static class Safety
{
    // 命中任意一个词的点击一律拒绝。“确定/确认”类按钮的后果取决于上下文，同样拒绝。
    private static readonly string[] ChineseWords =
    {
        "发送", "发布", "发表", "删除", "移除", "清空", "清除", "卸载", "格式化", "抹掉", "重置",
        "支付", "付款", "付费", "购买", "下单", "结算", "转账", "汇款", "充值", "提现", "退款", "打赏", "订阅", "续费",
        "提交", "授权", "同意", "允许", "批准", "签署", "签字", "登录", "注销", "注册", "确认", "确定",
    };

    private static readonly HashSet<string> EnglishWords = new(StringComparer.OrdinalIgnoreCase)
    {
        "send", "post", "publish", "delete", "remove", "erase", "wipe", "uninstall", "format", "reset",
        "pay", "purchase", "buy", "checkout", "order", "transfer", "refund", "donate", "subscribe",
        "submit", "authorize", "authorise", "allow", "grant", "approve", "accept", "agree", "sign",
        "login", "logout", "confirm", "ok", "yes",
    };

    /// <summary>返回文字中命中的敏感词；没有命中返回 null。英文按整词匹配。</summary>
    public static string? FindSensitive(string? text)
    {
        if (string.IsNullOrEmpty(text)) return null;

        string compact = string.Concat(text.Where(c => !char.IsWhiteSpace(c)));
        foreach (string word in ChineseWords)
        {
            if (compact.Contains(word, StringComparison.Ordinal)) return word;
        }

        int start = -1;
        for (int i = 0; i <= text.Length; i++)
        {
            if (i < text.Length && char.IsAsciiLetter(text[i]))
            {
                if (start < 0) start = i;
                continue;
            }

            if (start < 0) continue;
            string token = text[start..i];
            if (EnglishWords.Contains(token)) return token;
            start = -1;
        }

        return null;
    }

    /// <summary>输入框内容的指纹，用来发现预演后内容是否变化；不保留内容本身。</summary>
    public static string Stamp(string value) =>
        value.Length + ":" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
}

/// <summary>一次性闸门：动作要么被发出，要么被取消，两者只能成功一个。</summary>
public sealed class IssueGate
{
    private int _state;

    public bool TryIssue() => Interlocked.CompareExchange(ref _state, 1, 0) == 0;

    public bool TryAbort() => Interlocked.CompareExchange(ref _state, 2, 0) == 0;
}
