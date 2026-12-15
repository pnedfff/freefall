using System;
using System.Speech.Recognition;
using System.Threading;
using System.Threading.Tasks;

namespace Freefall.Desktop;

internal enum DictationStatus { Recognized, NoSpeech, Unavailable, Canceled }

internal sealed record DictationResult(DictationStatus Status, string Text, string Message);

/// <summary>
/// 用系统自带的离线识别器（System.Speech，zh-CN）听一句话。识别结果只返回给调用方填入草稿。
/// 每次听写独占一个后台线程，识别引擎的创建、使用和释放都在这个线程上完成。
/// </summary>
internal static class DictationService
{
    private const string CultureName = "zh-CN";
    private static readonly object Gate = new();

    public static Task<DictationResult> ListenAsync(TimeSpan timeout, CancellationToken cancel)
    {
        var completion = new TaskCompletionSource<DictationResult>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try
            {
                lock (Gate)
                {
                    completion.TrySetResult(Listen(timeout, cancel));
                }
            }
            catch (Exception ex)
            {
                completion.TrySetResult(Unavailable("语音识别不可用（" + ex.Message + "）。请检查麦克风与系统的麦克风隐私权限，或直接输入文字。"));
            }
        })
        {
            IsBackground = true,
            Name = "Freefall.Dictation",
        };
        thread.Start();
        return completion.Task;
    }

    private static DictationResult Listen(TimeSpan timeout, CancellationToken cancel)
    {
        if (cancel.IsCancellationRequested) return Canceled();

        RecognizerInfo? recognizer = null;
        foreach (RecognizerInfo info in SpeechRecognitionEngine.InstalledRecognizers())
        {
            if (!string.Equals(info.Culture.Name, CultureName, StringComparison.OrdinalIgnoreCase)) continue;
            recognizer = info;
            break;
        }

        if (recognizer is null)
        {
            return Unavailable("这台电脑没有安装普通话（zh-CN）离线语音识别组件。请直接输入文字。");
        }

        using var engine = new SpeechRecognitionEngine(recognizer);
        engine.LoadGrammar(new DictationGrammar());
        engine.SetInputToDefaultAudioDevice();
        engine.InitialSilenceTimeout = TimeSpan.FromSeconds(6);
        engine.BabbleTimeout = TimeSpan.FromSeconds(6);
        try
        {
            engine.EndSilenceTimeout = TimeSpan.FromMilliseconds(700);
            engine.EndSilenceTimeoutAmbiguous = TimeSpan.FromSeconds(1);
        }
        catch (Exception)
        {
            // 断句时长只是调优，识别器不接受时沿用默认值。
        }

        string? text = null;
        Exception? error = null;
        var done = new ManualResetEventSlim();
        engine.SpeechRecognized += (_, e) => text = e.Result?.Text;
        engine.RecognizeCompleted += (_, e) =>
        {
            error = e.Error;
            done.Set();
        };

        engine.RecognizeAsync(RecognizeMode.Single);

        bool canceled = false;
        bool finished;
        try
        {
            finished = done.Wait(timeout, cancel);
        }
        catch (OperationCanceledException)
        {
            finished = false;
            canceled = true;
        }

        if (!finished)
        {
            engine.RecognizeAsyncCancel();
            done.Wait(TimeSpan.FromSeconds(2));
        }

        if (canceled) return Canceled();
        if (!string.IsNullOrWhiteSpace(text)) return new DictationResult(DictationStatus.Recognized, text.Trim(), string.Empty);
        if (error != null) return Unavailable("语音识别出错（" + error.Message + "）。请直接输入文字。");
        return new DictationResult(
            DictationStatus.NoSpeech,
            string.Empty,
            finished
                ? "没有听清。可以点“听写”重试，或直接输入文字。如果一直没有声音，请检查麦克风和系统的麦克风隐私权限。"
                : "听写超时，已自动取消。可以点“听写”重试，或直接输入文字。");
    }

    private static DictationResult Unavailable(string message) => new(DictationStatus.Unavailable, string.Empty, message);

    private static DictationResult Canceled() => new(DictationStatus.Canceled, string.Empty, "已取消聆听。");
}
