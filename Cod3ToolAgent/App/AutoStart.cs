using Microsoft.Win32;

namespace Cod3ToolAgent.App;

/// <summary>
/// Manages Windows startup auto-launch via the per-user Run registry key.
/// </summary>
public static class AutoStart
{
    private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "Cod3ToolAgent";

    /// <summary>Registers the current executable to run at logon (no admin required).</summary>
    public static void Enable()
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKeyPath);
        key?.SetValue(ValueName, $"\"{Environment.ProcessPath}\"");
    }

    /// <summary>Removes the auto-start registration.</summary>
    public static void Disable()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKeyPath, writable: true);
        key?.DeleteValue(ValueName, throwOnMissingValue: false);
    }

    /// <summary>Returns true if auto-start is enabled and points to the current executable.</summary>
    public static bool IsEnabled()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKeyPath);
        if (key is null) return false;

        var value = key.GetValue(ValueName) as string;
        return value == $"\"{Environment.ProcessPath}\"";
    }
}
