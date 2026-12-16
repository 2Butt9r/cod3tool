// Phase 0 Spike 1/2: local-only test SSH server (binds 127.0.0.1 only).
// Uses ApacheMinaSSHD.NET.Wrapper (IKVM-wrapped Apache MINA SSHD).
// Features: ed25519 host key, publickey auth (user "cod3"), SFTP with root jail,
// exec/shell via ProcessShellFactory (cmd /c on Windows).

using System.Reflection;
using ApacheMinaSSHD.NET.Wrapper;
using ApacheMinaSSHD.NET.Wrapper.Factories;

// ---------------------------------------------------------------------------
// Argument parsing
// ---------------------------------------------------------------------------
int port = 2222;
string root = @"C:\Users\User\Desktop\cod3tool\spike-sandbox";
string[] cliArgs = Environment.GetCommandLineArgs();
for (int i = 1; i < cliArgs.Length; i++)
{
    if (cliArgs[i] == "--port" && i + 1 < cliArgs.Length) port = int.Parse(cliArgs[++i]);
    else if (cliArgs[i] == "--root" && i + 1 < cliArgs.Length) root = cliArgs[++i];
}
root = Path.GetFullPath(root);
Directory.CreateDirectory(root);
// Exec/shell processes spawned by MINA inherit the app CWD, so pin it to the
// workspace jail: `git status` and friends must run inside the workspace.
Directory.SetCurrentDirectory(root);
string helloPath = Path.Combine(root, "hello.txt");
if (!File.Exists(helloPath)) File.WriteAllText(helloPath, "hello from cod3tool");

// ---------------------------------------------------------------------------
// Key material under %TEMP%\cod3tool-spike (generated via OpenSSH ssh-keygen)
// ---------------------------------------------------------------------------
string keyDir = Path.Combine(Path.GetTempPath(), "cod3tool-spike");
Directory.CreateDirectory(keyDir);
string hostKeyPath = Path.Combine(keyDir, "host_ed25519");
string userKeyPath = Path.Combine(keyDir, "user_ed25519");
string userPubPath = userKeyPath + ".pub";
string authKeysPath = Path.Combine(keyDir, "authorized_keys");
const string user = "cod3";

const string keygen = @"C:\Windows\System32\OpenSSH\ssh-keygen.exe";
void EnsureKey(string path)
{
    if (File.Exists(path)) return;
    var psi = new System.Diagnostics.ProcessStartInfo
    {
        FileName = keygen,
        ArgumentList = { "-t", "ed25519", "-N", string.Empty, "-f", path },
        RedirectStandardError = true,
        UseShellExecute = false,
    };
    using var p = System.Diagnostics.Process.Start(psi)!;
    string err = p.StandardError.ReadToEnd();
    p.WaitForExit(30000);
    if (p.ExitCode != 0) throw new InvalidOperationException($"ssh-keygen failed: {err}");
}
EnsureKey(hostKeyPath);
EnsureKey(userKeyPath);
// authorized_keys = the user public key line (no key material printed anywhere)
File.WriteAllText(authKeysPath, File.ReadAllText(userPubPath).Trim() + "\n");

// ---------------------------------------------------------------------------
// Build the server via the wrapper's public API
// ---------------------------------------------------------------------------
var server = AMNetSshServer.SetUpDefaultServer();
server.setHost("127.0.0.1");
server.setPort(port);
server.Config.ApplyModernAlgorithmDefaults();

// Host key: reuse the ssh-keygen-produced ed25519 key.
var hostKeys = new AMNetSimpleGeneratorHostKeyProvider(hostKeyPath);
hostKeys.setAlgorithm(AMNetSshAlgorithms.HostKeyAlgorithms.Ed25519);
hostKeys.setStrictFilePermissions(false);
server.setKeyPairProvider(hostKeys);

// Publickey auth from our authorized_keys file.
server.SetAuthorizedKeysAuthenticator(authKeysPath);
server.SetAuthenticationMethods(AMNetSshAuthenticationMethods.PublicKey);

// ---------------------------------------------------------------------------
// SFTP + shell/exec via the raw MINA API.
// AMNetSshServer inherits org.apache.sshd.server.SshServer (IKVM import); the
// underlying instance is held in a non-public field "server", and the IKVM-
// imported Java types are public, so we install the raw MINA factories
// directly (the wrapper has no shell API of its own).
// ---------------------------------------------------------------------------
var rawServer = (org.apache.sshd.server.SshServer?)typeof(AMNetSshServer)
    .GetField("server", BindingFlags.Instance | BindingFlags.NonPublic)?
    .GetValue(server);
if (rawServer is null) throw new InvalidOperationException("Could not locate underlying SshServer instance.");

// SFTP subsystem: root jail to --root via the raw MINA virtual filesystem.
rawServer.setFileSystemFactory(new org.apache.sshd.common.file.virtualfs.VirtualFileSystemFactory(java.nio.file.Paths.get(root)));
var subsysFactories = new java.util.ArrayList();
subsysFactories.Add(new org.apache.sshd.sftp.server.SftpSubsystemFactory());
rawServer.setSubsystemFactories(subsysFactories);

// ProcessShellFactory command elements: [0]=working dir, [1]=encoding.
// The client's command string is appended, so "cmd /c" + "echo hello"
// runs as `cmd /c echo hello` with CWD = root.
var elements = new java.util.ArrayList();
elements.Add(root);
elements.Add("UTF-8");

// Interactive shell (Terminal path): cmd /k keeps the process alive after the
// command so the shell channel streams output (cmd /c would exit immediately).
var shellPsf = new org.apache.sshd.server.shell.ProcessShellFactory();
shellPsf.setCommand("cmd /k", elements);
rawServer.setShellFactory(shellPsf);

// Exec channel: MINA 2.19's CommandFactory.createCommand(session, command)
// receives the client's command string directly, so the stock
// ProcessShellCommandFactory works as-is (no shell-factory injection).
// The spawned process inherits the app CWD (set to the workspace above).
rawServer.setCommandFactory(new org.apache.sshd.server.shell.ProcessShellCommandFactory());

// ---------------------------------------------------------------------------
// Start and block until Ctrl+C
// ---------------------------------------------------------------------------
Console.CancelKeyPress += (_, e) => { e.Cancel = true; server.Stop(true); };
server.Start();
if (!server.IsStarted()) throw new InvalidOperationException("Server failed to start.");
Console.WriteLine($"LISTENING 127.0.0.1:{port} user={user} key={userKeyPath} root={root}");
Console.WriteLine("Press Ctrl+C to stop.");
Thread.Sleep(Timeout.Infinite);
