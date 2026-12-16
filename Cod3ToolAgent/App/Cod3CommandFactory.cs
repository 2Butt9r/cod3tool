// Cod3CommandFactory.cs
// CommandFactory for the agent's SSH server (todo: 檔案搜尋): intercepts the
// `cod3search` exec command and runs SearchService in-process, streaming
// JSON lines to the channel's stdout. Everything else falls through to
// MINA's stock ProcessShellCommandFactory (unchanged exec behavior).
//
// The search root is the process CWD, which SshServerService pins to the
// workspace jail (same rule the shell/exec processes already follow).

using System;
using System.Text;
using System.Threading;
using java.io;
using org.apache.sshd.server;
using org.apache.sshd.server.channel;
using org.apache.sshd.server.command;
using SshEnv = org.apache.sshd.server.Environment;

namespace Cod3ToolAgent.App
{
    /// <summary>
    /// Intercepts `cod3search <query>` exec commands; delegates all other
    /// commands to MINA's ProcessShellCommandFactory.
    /// </summary>
    public class Cod3CommandFactory : CommandFactory
    {
        public const string SearchCommand = "cod3search";

        private readonly CommandFactory _fallback =
            new org.apache.sshd.server.shell.ProcessShellCommandFactory();

        public Command createCommand(ChannelSession channel, string command)
        {
            string trimmed = (command ?? string.Empty).Trim();
            if (trimmed.StartsWith(SearchCommand, StringComparison.Ordinal))
            {
                // Everything after the command word is the query (may contain
                // spaces; the client sends it raw, no shell involved).
                string query = trimmed.Substring(SearchCommand.Length).Trim();
                return new Cod3SearchCommand(query);
            }
            return _fallback.createCommand(channel, command);
        }
    }

    /// <summary>
    /// MINA Command that runs SearchService on a background thread and
    /// reports the exit status through the channel's ExitCallback.
    /// </summary>
    internal class Cod3SearchCommand : Command
    {
        private readonly string _query;
        private OutputStream? _output;
        private OutputStream? _error;
        private ExitCallback? _exitCallback;

        public Cod3SearchCommand(string query)
        {
            _query = query;
        }

        public void setOutputStream(OutputStream output) { _output = output; }
        public void setInputStream(InputStream input) { /* not used */ }
        public void setErrorStream(OutputStream error) { _error = error; }
        public void setExitCallback(ExitCallback exitCallback) { _exitCallback = exitCallback; }

        public void start(ChannelSession channel, SshEnv env)
        {
            string root = System.Environment.CurrentDirectory;
            var worker = new Thread(() =>
            {
                int code = 0;
                try
                {
                    if (_output is null) throw new InvalidOperationException("no output stream");
                    var writer = new OutputStreamTextWriter(_output);
                    code = SearchService.Run(root, _query, writer);
                }
                catch (Exception ex)
                {
                    try { WriteUtf8(_error, "cod3search: " + ex.Message + "\n"); }
                    catch { /* channel already closed */ }
                    code = 1;
                }
                try { _exitCallback?.onExit(code); }
                catch { /* channel already closed */ }
            });
            worker.IsBackground = true;
            worker.Start();
        }

        public void destroy(ChannelSession channel)
        {
            // The worker's writes throw once the channel closes; the
            // exception path reports exit 1, which the client no longer sees.
        }

        private static void WriteUtf8(OutputStream? stream, string text)
        {
            if (stream is null) return;
            byte[] bytes = Encoding.UTF8.GetBytes(text);
            stream.write(bytes, 0, bytes.Length);
        }

        /// <summary>
        /// TextWriter that forwards to MINA's java.io.OutputStream
        /// (IKVM's C# mirror of java.io.OutputStream, not System.IO.Stream).
        /// </summary>
        private sealed class OutputStreamTextWriter : System.IO.TextWriter
        {
            private readonly OutputStream _out;
            public OutputStreamTextWriter(OutputStream outp) { _out = outp; }
            public override Encoding Encoding => Encoding.UTF8;
            public override void Write(char c) { Write(c.ToString()); }
            public override void Write(string? s)
            {
                if (string.IsNullOrEmpty(s)) return;
                byte[] bytes = Encoding.UTF8.GetBytes(s);
                _out.write(bytes, 0, bytes.Length);
            }
            public override void Flush() { _out.flush(); }
        }
    }
}