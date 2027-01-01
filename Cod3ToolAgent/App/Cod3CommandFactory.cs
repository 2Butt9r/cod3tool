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
            if (trimmed.StartsWith(GitCommandService.CommandName, StringComparison.Ordinal))
            {
                // Phase 7 Git: base64url-encoded git args, run by
                // GitCommandService with an argument list (no shell).
                string encoded = trimmed.Substring(GitCommandService.CommandName.Length).Trim();
                return new Cod3GitCommand(encoded);
            }
            if (trimmed.StartsWith(FetchCommandService.CommandName, StringComparison.Ordinal))
            {
                // Browser tab: base64url JSON request, fetched from the
                // computer so localhost dev sites work (DECISIONS 27).
                string encoded = trimmed.Substring(FetchCommandService.CommandName.Length).Trim();
                return new Cod3FetchCommand(encoded);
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

    /// <summary>
    /// MINA Command that runs the host git CLI via
    /// <see cref="GitCommandService"/> on a background thread.
    /// </summary>
    internal class Cod3GitCommand : Command
    {
        private readonly string _encodedArgs;
        private OutputStream? _output;
        private OutputStream? _error;
        private ExitCallback? _exitCallback;

        public Cod3GitCommand(string encodedArgs)
        {
            _encodedArgs = encodedArgs;
        }

        public void setOutputStream(OutputStream output) { _output = output; }
        public void setInputStream(InputStream input) { /* not used */ }
        public void setErrorStream(OutputStream error) { _error = error; }
        public void setExitCallback(ExitCallback exitCallback) { _exitCallback = exitCallback; }

        public void start(ChannelSession channel, SshEnv env)
        {
            var worker = new Thread(() =>
            {
                int code = 1;
                try
                {
                    if (_output is null || _error is null)
                        throw new InvalidOperationException("no output stream");
                    code = GitCommandService.Run(
                        _encodedArgs,
                        new OutputStreamAdapter(_output),
                        new OutputStreamAdapter(_error));
                }
                catch (Exception)
                {
                    code = 1;
                }
                try { _exitCallback?.onExit(code); }
                catch { /* channel already closed */ }
            });
            worker.IsBackground = true;
            worker.Start();
        }

        public void destroy(ChannelSession channel) { }

        /// <summary>Adapts MINA's java.io.OutputStream to System.IO.Stream.</summary>
        private sealed class OutputStreamAdapter : System.IO.Stream
        {
            private readonly OutputStream _out;
            public OutputStreamAdapter(OutputStream output) { _out = output; }
            public override bool CanRead => false;
            public override bool CanSeek => false;
            public override bool CanWrite => true;
            public override long Length => throw new NotSupportedException();
            public override long Position
            {
                get => throw new NotSupportedException();
                set => throw new NotSupportedException();
            }
            public override void Flush() { _out.flush(); }
            public override int Read(byte[] buffer, int offset, int count)
                => throw new NotSupportedException();
            public override long Seek(long offset, System.IO.SeekOrigin origin)
                => throw new NotSupportedException();
            public override void SetLength(long value)
                => throw new NotSupportedException();
            public override void Write(byte[] buffer, int offset, int count)
            {
                if (offset == 0 && count == buffer.Length)
                {
                    _out.write(buffer, 0, count);
                }
                else
                {
                    var slice = new byte[count];
                    Array.Copy(buffer, offset, slice, 0, count);
                    _out.write(slice, 0, count);
                }
            }
        }
    }
    /// <summary>
    /// MINA Command that fetches one HTTP request from the computer via
    /// <see cref="FetchCommandService"/> on a background thread.
    /// </summary>
    internal class Cod3FetchCommand : Command
    {
        private readonly string _encoded;
        private OutputStream? _output;
        private OutputStream? _error;
        private ExitCallback? _exitCallback;

        public Cod3FetchCommand(string encoded)
        {
            _encoded = encoded;
        }

        public void setOutputStream(OutputStream output) { _output = output; }
        public void setInputStream(InputStream input) { /* not used */ }
        public void setErrorStream(OutputStream error) { _error = error; }
        public void setExitCallback(ExitCallback exitCallback) { _exitCallback = exitCallback; }

        public void start(ChannelSession channel, SshEnv env)
        {
            var worker = new Thread(() =>
            {
                int code = 1;
                try
                {
                    if (_output is null || _error is null)
                        throw new InvalidOperationException("no output stream");
                    code = FetchCommandService.Run(
                        _encoded,
                        new FetchOutputAdapter(_output),
                        new FetchOutputAdapter(_error));
                }
                catch (Exception)
                {
                    code = 1;
                }
                try { _exitCallback?.onExit(code); }
                catch { /* channel already closed */ }
            });
            worker.IsBackground = true;
            worker.Start();
        }

        public void destroy(ChannelSession channel) { }

        private sealed class FetchOutputAdapter : System.IO.Stream
        {
            private readonly OutputStream _out;
            public FetchOutputAdapter(OutputStream output) { _out = output; }
            public override bool CanRead => false;
            public override bool CanSeek => false;
            public override bool CanWrite => true;
            public override long Length => throw new NotSupportedException();
            public override long Position
            {
                get => throw new NotSupportedException();
                set => throw new NotSupportedException();
            }
            public override void Flush() { _out.flush(); }
            public override int Read(byte[] buffer, int offset, int count)
                => throw new NotSupportedException();
            public override long Seek(long offset, System.IO.SeekOrigin origin)
                => throw new NotSupportedException();
            public override void SetLength(long value)
                => throw new NotSupportedException();
            public override void Write(byte[] buffer, int offset, int count)
            {
                if (offset == 0 && count == buffer.Length)
                {
                    _out.write(buffer, 0, count);
                }
                else
                {
                    var slice = new byte[count];
                    Array.Copy(buffer, offset, slice, 0, count);
                    _out.write(slice, 0, count);
                }
            }
        }
    }
}
