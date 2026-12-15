using System.Threading;
using System.Windows;

namespace Freefall.Desktop;

public partial class App : Application
{
    private Mutex? _singleInstance;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _singleInstance = new Mutex(true, "Local\\Freefall.Desktop.SingleInstance", out bool isFirst);
        if (!isFirst)
        {
            MessageBox.Show("Freefall 已在运行。按 Ctrl+Alt+Space 唤起，或在任务栏中找到它。", "Freefall", MessageBoxButton.OK, MessageBoxImage.Information);
            Shutdown();
            return;
        }

        DispatcherUnhandledException += (_, args) =>
        {
            MessageBox.Show("发生未预期的错误，本次操作已中止，没有继续执行任何动作。\n\n" + args.Exception.Message, "Freefall", MessageBoxButton.OK, MessageBoxImage.Warning);
            args.Handled = true;
        };

        new MainWindow().Show();
    }
}
