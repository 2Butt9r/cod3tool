// GitCommandService.cs
// Phase 7 Git: runs the host git CLI for the phone's Git screen
// (DECISIONS.md section 16: Git = SSH exec channel running git CLI).
//
// The phone sends `cod3git <base64url-arg>...`; Cod3CommandFactory
// intercepts it (same pattern as `cod3search`) and this service runs
// git with a real argument list, so paths and commit messages never
// pass through a Windows shell. Only the subcommands the Git screen
// needs are allowed, and options that could redirect git to another
// program or config are rejected.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading.Tasks;

namespace Cod3ToolAgent.App
{
    public static class GitCommandService
    {
        public const string CommandName = "cod3git";

        private static readonly HashSet<string> AllowedSubcommands = new(StringComparer.Ordinal)
        {
            "status", "branch", "for-each-ref", "add", "commit",
            "push", "pull", "fetch", "switch", "rev-parse", "remote",
            "log", "diff",
        };

        private static readonly string[] RejectedOptionPrefixes =
        {
            "--config", "--exec", "--upload-pack", "--receive-pack",
            "--output", "--git-dir", "--work-tree",
        };

        /// <summary>Decode base64url args sent by the phone.</summary>
        public static List<string> DecodeArgs(string encoded)
        {
            var args = new List<string>();
            foreach (var part in (encoded ?? string.Empty).Split(
                         new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries))
            {
                string b64 = part.Replace('-', '+').Replace('_', '/');
                switch (b64.Length % 4)
                {
                    case 2: b64 += "=="; break;
                    case 3: b64 += "="; break;
                }
                args.Add(Encoding.UTF8.GetString(Convert.FromBase64String(b64)));
            }
            return args;
        }

        /// <summary>True when the git invocation is one the Git screen may run.</summary>
        public static bool IsAllowed(IReadOnlyList<string> args)
        {
            if (args.Count == 0 || !AllowedSubcommands.Contains(args[0]))
                return false;
            foreach (var arg in args)
            {
                if (arg == "-c")
                    return false;
                foreach (var prefix in RejectedOptionPrefixes)
                {
                    if (arg.StartsWith(prefix, StringComparison.Ordinal))
                        return false;
                }
            }
            return true;
        }

        /// <summary>
        /// Run git in the workspace (process CWD, pinned by
        /// SshServerService), streaming stdout/stderr bytes through.
        /// Returns the git exit code.
        /// </summary>
        public static int Run(string encodedArgs, Stream stdout, Stream stderr)
        {
            List<string> args;
            try
            {
                args = DecodeArgs(encodedArgs);
            }
            catch (Exception ex)
            {
                WriteText(stderr, "cod3git: bad arguments: " + ex.Message + "\n");
                return 2;
            }
            if (!IsAllowed(args))
            {
                WriteText(stderr, "cod3git: command not allowed\n");
                return 2;
            }

            var psi = new ProcessStartInfo
            {
                FileName = "git",
                WorkingDirectory = Environment.CurrentDirectory,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                RedirectStandardInput = true,
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            foreach (var arg in args)
                psi.ArgumentList.Add(arg);
            // Never block waiting for credentials on a channel with no
            // terminal: fail fast so the phone can explain it.
            psi.Environment["GIT_TERMINAL_PROMPT"] = "0";

            try
            {
                using var process = Process.Start(psi);
                if (process is null)
                {
                    WriteText(stderr, "cod3git: failed to start git\n");
                    return 1;
                }
                process.StandardInput.Close();
                var outTask = process.StandardOutput.BaseStream.CopyToAsync(stdout);
                var errTask = process.StandardError.BaseStream.CopyToAsync(stderr);
                process.WaitForExit();
                Task.WaitAll(outTask, errTask);
                stdout.Flush();
                stderr.Flush();
                return process.ExitCode;
            }
            catch (Exception ex)
            {
                WriteText(stderr, "cod3git: " + ex.Message + "\n");
                return 1;
            }
        }

        private static void WriteText(Stream stream, string text)
        {
            byte[] bytes = Encoding.UTF8.GetBytes(text);
            stream.Write(bytes, 0, bytes.Length);
            stream.Flush();
        }
    }
}
