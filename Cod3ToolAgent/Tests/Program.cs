using System;
using System.IO;
using System.Linq;
using Cod3ToolAgent.App;

namespace Cod3ToolAgent.Tests;

/// <summary>
/// Self-contained unit tests for <see cref="PairingService"/> (code generation,
/// expiry, wrong-guess invalidation, approve/reject, bind/unbind, persistence).
/// No external test framework is required: run with `dotnet run --project Tests`.
/// Each test isolates its data under a fresh temp directory (host key + devices.json).
/// </summary>
internal static class Program
{
    private static int _passed;
    private static readonly List<string> _failures = new();

    private static int Main()
    {
        Console.WriteLine("Cod3ToolAgent — PairingService unit tests");
        Console.WriteLine("--------------------------------------------------------");
        Run("NewCode returns a 6-digit code", TestNewCodeFormat);
        Run("NewCode invalidates the previous code", TestNewCodeInvalidatesPrevious);
        Run("TryConsume with no code fails", TestConsumeWithoutCode);
        Run("TryConsume with correct code succeeds and consumes", TestConsumeCorrectCode);
        Run("TryConsume with wrong code fails", TestConsumeWrongCode);
        Run("Five wrong guesses invalidate the code", TestFiveWrongGuessesInvalidate);
        Run("Code expires after its lifetime", TestCodeExpiry);
        Run("Code is still valid before its lifetime", TestCodeValidBeforeExpiry);
        Run("TryConsume raises PairingRequested", TestPairingRequestedEvent);
        Run("Approve binds the device", TestApproveBinds);
        Run("Reject does not bind", TestRejectDoesNotBind);
        Run("BindToken stores and updates the token", TestBindToken);
        Run("BindToken for a new device adds it", TestBindTokenNewDevice);
        Run("Unbind removes the device", TestUnbind);
        Run("Unbind of unknown device is a no-op", TestUnbindUnknown);
        Run("Binding and unbinding persist to disk", TestPersistence);
        Run("SshServerService exec channel runs git --version", TestSshServerExec);

        Console.WriteLine("--------------------------------------------------------");
        Console.WriteLine($"{_passed} passed, {_failures.Count} failed");
        if (_failures.Count > 0)
        {
            foreach (var f in _failures)
                Console.WriteLine("  FAILED: " + f);
            return 1;
        }
        Console.WriteLine("ALL TESTS PASSED");
        return 0;
    }

    private static void Run(string name, Action test)
    {
        try
        {
            test();
            _passed++;
            Console.WriteLine($"  PASS  {name}");
        }
        catch (Exception ex)
        {
            _failures.Add($"{name}: {ex.Message}");
            Console.WriteLine($"  FAIL  {name}: {ex.Message}");
        }
    }

    private static void Assert(bool condition, string message)
    {
        if (!condition)
            throw new Exception(message);
    }

    /// <summary>
    /// Creates an isolated <see cref="PairingService"/> whose key/devices live in a
    /// fresh temp directory. A fake host public key is pre-seeded so the system
    /// ssh-keygen is never invoked. The caller must call <see cref="Cleanup"/> with
    /// the returned directory.
    /// </summary>
    private static (PairingService svc, string dir) NewService(TimeSpan? lifetime = null, Func<DateTimeOffset>? clock = null)
    {
        string dir = Path.Combine(Path.GetTempPath(), "cod3tool-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        File.WriteAllText(Path.Combine(dir, "device_ed25519.pub"),
            "ssh-ed25519 AAAATESTHOSTPUBLICKEY cod3tool-device\n");
        var svc = new PairingService(
            lifetime ?? TimeSpan.FromMinutes(5),
            clock ?? (() => DateTimeOffset.UtcNow),
            dir);
        return (svc, dir);
    }

    private static void Cleanup(string dir)
    {
        try { if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true); }
        catch { /* best effort */ }
    }

    private static void TestNewCodeFormat()
    {
        var (svc, dir) = NewService();
        try
        {
            string code = svc.NewCode();
            Assert(code.Length == 6, $"code length is {code.Length}, want 6");
            Assert(code.All(char.IsDigit), $"code '{code}' should be all digits");
        }
        finally { Cleanup(dir); }
    }

    private static void TestNewCodeInvalidatesPrevious()
    {
        var (svc, dir) = NewService();
        try
        {
            string c1 = svc.NewCode();
            string c2 = svc.NewCode();
            while (c2 == c1) c2 = svc.NewCode(); // avoid the 1/1,000,000 collision
            Assert(!svc.TryConsume(c1, "p", "id"), "old code should be invalidated by a new code");
            Assert(svc.TryConsume(c2, "p", "id"), "new code should be valid");
        }
        finally { Cleanup(dir); }
    }

    private static void TestConsumeWithoutCode()
    {
        var (svc, dir) = NewService();
        try
        {
            Assert(!svc.TryConsume("123456", "p", "id"), "no code generated yet, consume must fail");
        }
        finally { Cleanup(dir); }
    }

    private static void TestConsumeCorrectCode()
    {
        var (svc, dir) = NewService();
        try
        {
            string code = svc.NewCode();
            Assert(svc.TryConsume(code, "MyPhone", "phone-1"), "correct code should be accepted");
            Assert(!svc.TryConsume(code, "MyPhone", "phone-1"), "code is one-time: second consume must fail");
        }
        finally { Cleanup(dir); }
    }

    private static void TestConsumeWrongCode()
    {
        var (svc, dir) = NewService();
        try
        {
            string code = svc.NewCode();
            string wrong = code == "000000" ? "111111" : "000000";
            Assert(!svc.TryConsume(wrong, "p", "id"), "wrong code must be rejected");
            Assert(svc.TryConsume(code, "p", "id"), "correct code still valid after one wrong guess");
        }
        finally { Cleanup(dir); }
    }

    private static void TestFiveWrongGuessesInvalidate()
    {
        var (svc, dir) = NewService();
        try
        {
            string code = svc.NewCode();
            string wrong = code == "000000" ? "111111" : "000000";
            for (int i = 0; i < 5; i++)
                Assert(!svc.TryConsume(wrong, "p", "id"), $"wrong guess #{i + 1} must be rejected");
            Assert(!svc.TryConsume(code, "p", "id"), "code must be invalidated after 5 wrong guesses");
        }
        finally { Cleanup(dir); }
    }

    private static void TestCodeExpiry()
    {
        var clock = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);
        var (svc, dir) = NewService(TimeSpan.FromMinutes(5), () => clock);
        try
        {
            string code = svc.NewCode();
            clock = clock.AddMinutes(5).AddSeconds(1);
            Assert(!svc.TryConsume(code, "p", "id"), "expired code must be rejected");
        }
        finally { Cleanup(dir); }
    }

    private static void TestCodeValidBeforeExpiry()
    {
        var clock = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);
        var (svc, dir) = NewService(TimeSpan.FromMinutes(5), () => clock);
        try
        {
            string code = svc.NewCode();
            clock = clock.AddMinutes(4);
            Assert(svc.TryConsume(code, "p", "id"), "code must still be valid within its lifetime");
        }
        finally { Cleanup(dir); }
    }

    private static void TestPairingRequestedEvent()
    {
        var (svc, dir) = NewService();
        try
        {
            string? name = null, id = null;
            svc.PairingRequested += (n, i) => { name = n; id = i; };
            string code = svc.NewCode();
            Assert(svc.TryConsume(code, "MyPhone", "phone-1"), "correct code should be accepted");
            Assert(name == "MyPhone" && id == "phone-1", "PairingRequested should carry phone name + id");
        }
        finally { Cleanup(dir); }
    }

    private static void TestApproveBinds()
    {
        var (svc, dir) = NewService();
        try
        {
            string code = svc.NewCode();
            Assert(svc.TryConsume(code, "MyPhone", "phone-1"), "setup: consume code");
            svc.Approve();
            var dev = svc.Devices.FirstOrDefault(d => d.DeviceId == "phone-1");
            Assert(dev.DeviceId == "phone-1", "approved device must appear in Devices");
            Assert(dev.Name == "MyPhone", "approved device keeps the phone name");
        }
        finally { Cleanup(dir); }
    }

    private static void TestRejectDoesNotBind()
    {
        var (svc, dir) = NewService();
        try
        {
            string code = svc.NewCode();
            Assert(svc.TryConsume(code, "P2", "phone-2"), "setup: consume code");
            svc.Reject();
            Assert(!svc.Devices.Any(d => d.DeviceId == "phone-2"), "rejected request must not bind");
        }
        finally { Cleanup(dir); }
    }

    private static void TestBindToken()
    {
        var (svc, dir) = NewService();
        try
        {
            svc.BindToken("phone-1", "tok-abc");
            var dev = svc.Devices.First(d => d.DeviceId == "phone-1");
            Assert(dev.Token == "tok-abc", "BindToken stores the token");

            svc.BindToken("phone-1", "tok-def");
            Assert(svc.Devices.Count(d => d.DeviceId == "phone-1") == 1, "re-bind must not duplicate the device");
            dev = svc.Devices.First(d => d.DeviceId == "phone-1");
            Assert(dev.Token == "tok-def", "re-bind replaces the token");
        }
        finally { Cleanup(dir); }
    }

    private static void TestBindTokenNewDevice()
    {
        var (svc, dir) = NewService();
        try
        {
            svc.BindToken("phone-9", "tok-9");
            var dev = svc.Devices.FirstOrDefault(d => d.DeviceId == "phone-9");
            Assert(dev.DeviceId == "phone-9" && dev.Token == "tok-9", "BindToken adds a new device with its token");
        }
        finally { Cleanup(dir); }
    }

    private static void TestUnbind()
    {
        var (svc, dir) = NewService();
        try
        {
            svc.BindToken("phone-1", "tok-1");
            svc.BindToken("phone-2", "tok-2");
            svc.Unbind("phone-1");
            Assert(!svc.Devices.Any(d => d.DeviceId == "phone-1"), "Unbind removes the device");
            Assert(svc.Devices.Any(d => d.DeviceId == "phone-2"), "Unbind leaves other devices intact");
        }
        finally { Cleanup(dir); }
    }

    private static void TestUnbindUnknown()
    {
        var (svc, dir) = NewService();
        try
        {
            svc.Unbind("does-not-exist"); // must not throw
            Assert(true, "Unbind of unknown device is a no-op");
        }
        finally { Cleanup(dir); }
    }

    private static void TestPersistence()
    {
        var (svc1, dir) = NewService();
        try
        {
            svc1.BindToken("phone-1", "tok-1");

            var svc2 = new PairingService(TimeSpan.FromMinutes(5), () => DateTimeOffset.UtcNow, dir); // same dir
            var dev = svc2.Devices.FirstOrDefault(d => d.DeviceId == "phone-1");
            Assert(dev.DeviceId == "phone-1" && dev.Token == "tok-1", "binding persists across instances");

            svc2.Unbind("phone-1");
            var svc3 = new PairingService(TimeSpan.FromMinutes(5), () => DateTimeOffset.UtcNow, dir);
            Assert(!svc3.Devices.Any(d => d.DeviceId == "phone-1"), "unbind persists across instances");
        }
        finally { Cleanup(dir); }
    }

    /// <summary>
    /// End-to-end smoke test of the production <see cref="SshServerService"/>:
    /// start it on a test port with isolated workspace/key dirs, run a real
    /// OpenSSH exec (`git --version`) as user cod3, assert the output, stop.
    /// </summary>
    private static void TestSshServerExec()
    {
        string dir = Path.Combine(Path.GetTempPath(), "cod3tool-ssh-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        const int port = 22377;
        var svc = new SshServerService(port, Path.Combine(dir, "workspace"), Path.Combine(dir, "keys"));
        try
        {
            svc.Start();
            try
            {
                string outp = RunSsh(port, Path.Combine(dir, "keys", "user_ed25519"), Path.Combine(dir, "known_hosts"), "git --version");
                Assert(outp.Contains("git version"), $"exec output missing 'git version': {outp}");
            }
            finally { svc.Stop(); }
        }
        finally { Cleanup(dir); }
    }

    /// <summary>Runs one OpenSSH client command against the local test server.</summary>
    private static string RunSsh(int port, string identity, string knownHosts, string command)
    {
        var psi = new System.Diagnostics.ProcessStartInfo
        {
            FileName = "C:\\Windows\\System32\\OpenSSH\\ssh.exe",
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
        };
        foreach (var a in new[]
        {
            "-p", port.ToString(), "-i", identity,
            "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=" + knownHosts,
            "-o", "BatchMode=yes", "cod3@127.0.0.1", command,
        })
            psi.ArgumentList.Add(a);
        using var p = System.Diagnostics.Process.Start(psi)
            ?? throw new Exception("failed to launch ssh.exe");
        string so = p.StandardOutput.ReadToEnd();
        string se = p.StandardError.ReadToEnd();
        if (!p.WaitForExit(30000)) { p.Kill(); throw new Exception("ssh timed out"); }
        return so + se;
    }
}