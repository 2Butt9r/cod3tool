// Local-only SSH/SFTP server for the Cod3Tool desktop agent.
// Binds 127.0.0.1 only; the phone reaches it through the FRP relay.
// Uses ApacheMinaSSHD.NET.Wrapper (IKVM-wrapped Apache MINA SSHD):
// ed25519 host key, publickey auth (user "cod3"), SFTP root jail,
// interactive shell via MINA ProcessShellFactory (cmd /k on Windows) and
// exec via MINA ProcessShellCommandFactory (command string passed per request).

using System.Diagnostics;
using System.Reflection;
using ApacheMinaSSHD.NET.Wrapper;
using ApacheMinaSSHD.NET.Wrapper.Factories;

namespace Cod3ToolAgent.App
{
    /// <summary>
    /// Embedded local SSH/SFTP server bound to 127.0.0.1.
    /// Start() generates keys (if needed) and begins listening; Stop() shuts it down.
    /// </summary>
    public class SshServerService
    {
        private const string UserName = "cod3";
        private const string KeygenPath = @"C:\Windows\System32\OpenSSH\ssh-keygen.exe";

        private AMNetSshServer? _server;

        /// <summary>Local port the server listens on (default 2222).</summary>
        public int Port { get; }

        /// <summary>Directory that becomes the SFTP root jail (created if missing).</summary>
        public string RootDirectory { get; }

        /// <summary>Directory holding host/user keys and authorized_keys (created if missing).</summary>
        public string KeyDirectory { get; }

        /// <summary>
        /// Creates the service. Defaults: port 2222, root %USERPROFILE%\Cod3ToolWorkspace,
        /// keys under %TEMP%\cod3tool-spike.
        /// </summary>
        public SshServerService(int port = 2222, string? rootDirectory = null, string? keyDirectory = null)
        {
            Port = port;
            RootDirectory = Path.GetFullPath(rootDirectory
                ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Cod3ToolWorkspace"));
            KeyDirectory = Path.GetFullPath(keyDirectory
                ?? Path.Combine(Path.GetTempPath(), "cod3tool-spike"));
        }

        /// <summary>
        /// Generates key material if absent, configures and starts the SSH server.
        /// Throws if key generation or server start fails.
        /// </summary>
        public void Start()
        {
            if (_server is not null) return;

            Directory.CreateDirectory(RootDirectory);
            Directory.CreateDirectory(KeyDirectory);
            // Exec/shell processes spawned by MINA inherit the app CWD, so pin
            // it to the workspace jail: `git status` and friends must run in it.
            Directory.SetCurrentDirectory(RootDirectory);

            string hostKeyPath = Path.Combine(KeyDirectory, "host_ed25519");
            string userKeyPath = Path.Combine(KeyDirectory, "user_ed25519");
            string userPubPath = userKeyPath + ".pub";
            string authKeysPath = Path.Combine(KeyDirectory, "authorized_keys");

            EnsureKey(hostKeyPath);
            EnsureKey(userKeyPath);
            File.WriteAllText(authKeysPath, File.ReadAllText(userPubPath).Trim() + "\n");

            var server = AMNetSshServer.SetUpDefaultServer();
            server.setHost("127.0.0.1");
            server.setPort(Port);
            server.Config.ApplyModernAlgorithmDefaults();

            // Host key: reuse the ssh-keygen-produced ed25519 key.
            var hostKeys = new AMNetSimpleGeneratorHostKeyProvider(hostKeyPath);
            hostKeys.setAlgorithm(AMNetSshAlgorithms.HostKeyAlgorithms.Ed25519);
            hostKeys.setStrictFilePermissions(false);
            server.setKeyPairProvider(hostKeys);

            // Publickey auth from our authorized_keys file.
            server.SetAuthorizedKeysAuthenticator(authKeysPath);
            server.SetAuthenticationMethods(AMNetSshAuthenticationMethods.PublicKey);

            // SFTP + shell/exec via the raw MINA API.
            // AMNetSshServer inherits org.apache.sshd.server.SshServer (IKVM
            // import); the underlying instance is held in a non-public field
            // "server", and the IKVM-imported Java types are public, so we
            // install the raw MINA factories directly.
            var rawServer = (org.apache.sshd.server.SshServer?)typeof(AMNetSshServer)
                .GetField("server", BindingFlags.Instance | BindingFlags.NonPublic)?
                .GetValue(server);
            if (rawServer is null)
                throw new InvalidOperationException("Could not locate underlying SshServer instance.");

            // SFTP subsystem: root jail to RootDirectory via the raw MINA virtual filesystem.
            rawServer.setFileSystemFactory(new org.apache.sshd.common.file.virtualfs.VirtualFileSystemFactory(java.nio.file.Paths.get(RootDirectory)));
            var subsysFactories = new java.util.ArrayList();
            subsysFactories.Add(new org.apache.sshd.sftp.server.SftpSubsystemFactory());
            rawServer.setSubsystemFactories(subsysFactories);

            // ProcessShellFactory command elements: [0]=working dir, [1]=encoding.
            // The client's command string is appended, so "cmd /k" + "echo hello"
            // runs as `cmd /k echo hello` with CWD = RootDirectory.
            var elements = new java.util.ArrayList();
            elements.Add(RootDirectory);
            elements.Add("UTF-8");

            // Interactive shell (phone Terminal path): cmd /k keeps the process
            // alive after the command so the shell channel streams output
            // (cmd /c would exit immediately).
            var shellPsf = new org.apache.sshd.server.shell.ProcessShellFactory();
            shellPsf.setCommand("cmd /k", elements);
            rawServer.setShellFactory(shellPsf);

            // Exec channel: MINA 2.19's CommandFactory.createCommand(session,
            // command) receives the client's command string directly, so the
            // stock ProcessShellCommandFactory works as-is (no shell-factory
            // injection). The spawned process inherits the app CWD, which is
            // pinned to the workspace above.
            rawServer.setCommandFactory(new org.apache.sshd.server.shell.ProcessShellCommandFactory());

            server.Start();
            if (!server.IsStarted())
                throw new InvalidOperationException("Server failed to start.");

            _server = server;
            Debug.WriteLine($"[SshServer] listening on 127.0.0.1:{Port} root={RootDirectory}");
        }

        /// <summary>Stops the server if it is running. Safe to call multiple times.</summary>
        public void Stop()
        {
            var server = _server;
            _server = null;
            if (server is null) return;
            try
            {
                server.Stop(true);
                Debug.WriteLine("[SshServer] stopped");
            }
            catch (Exception ex)
            {
                Debug.WriteLine($"[SshServer] stop error: {ex.Message}");
            }
        }

        // Generates an ed25519 keypair via OpenSSH ssh-keygen unless it already exists.
        private static void EnsureKey(string path)
        {
            if (File.Exists(path)) return;
            var psi = new ProcessStartInfo
            {
                FileName = KeygenPath,
                ArgumentList = { "-t", "ed25519", "-N", string.Empty, "-f", path },
                RedirectStandardError = true,
                UseShellExecute = false,
            };
            using var p = Process.Start(psi)
                ?? throw new InvalidOperationException("Failed to launch ssh-keygen.");
            string err = p.StandardError.ReadToEnd();
            if (!p.WaitForExit(30000) || p.ExitCode != 0)
                throw new InvalidOperationException($"ssh-keygen failed: {err}");
        }
    }
}
