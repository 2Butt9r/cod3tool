using System;
using System.Windows.Forms;

namespace Cod3ToolAgent.App;

partial class Program
{
    private static Mutex? _instanceMutex;

    [STAThread]
    static void Main()
    {
        // Single instance: the agent holds the local SSH port, so a second
        // copy can never start successfully anyway — bail out early instead.
        _instanceMutex = new Mutex(true, @"Local\Cod3ToolAgent", out bool createdNew);
        if (!createdNew)
        {
            MessageBox.Show("Cod3Tool 電腦端已經在執行中（系統匣）。", "Cod3Tool",
                MessageBoxButtons.OK, MessageBoxIcon.Information);
            return;
        }

        ApplicationConfiguration.Initialize();
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);

        var ssh = new SshServerService();
        var pairing = new PairingService();

        Application.Run(new MainForm(ssh, pairing));
    }
}
