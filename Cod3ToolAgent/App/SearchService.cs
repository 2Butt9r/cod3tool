// SearchService.cs
// Recursive filename + content search behind the `cod3search` SSH exec
// command (todo: 檔案搜尋). Streams one JSON object per line to stdout:
//   {"path":"...","line":0,"matchType":"name"}
//   {"path":"...","line":12,"matchType":"content","lineContent":"..."}
// (lineContent only for content matches; line is 0 for filename matches.)
// `path` is relative to the search root (the SFTP jail) with forward
// slashes, so the iOS client opens it as SFTP path "/" + path.
//
// Rules:
// - Matching is case-insensitive (Windows paths are case-insensitive).
// - Skips .git, node_modules, .build, DerivedData and other build/VCS dirs.
// - Skips files with known binary extensions, files over 1 MB, and files
//   containing NUL bytes.
// - Caps results at 500 so a huge tree cannot hang the channel.
// Exit codes: 0 = ok (zero or more results), 1 = root not found / error,
// 2 = bad usage (empty query).

using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;

namespace Cod3ToolAgent.App
{
    /// <summary>
    /// In-process recursive search. The SSH exec command feeds it the
    /// workspace root (the process CWD, pinned by SshServerService) and a
    /// query; results stream out as JSON lines.
    /// </summary>
    public static class SearchService
    {
        private const int MaxResults = 500;

        /// <summary>
        /// Content-search size cap (1 MB). Files larger than this still get a
        /// filename match, but their content is never read (todo: 搜尋 — 超過
        /// 1 MB 只搜檔名不搜內容). Public so the judgment is unit-testable.
        /// </summary>
        public const long MaxFileBytes = 1024 * 1024;

        /// <summary>
        /// Size-limit judgment for content search: a file is too large when its
        /// length is strictly greater than <see cref="MaxFileBytes"/>. Exactly at
        /// the cap is still searched; one byte over is skipped.
        /// </summary>
        public static bool IsTooLargeForContentSearch(long length) => length > MaxFileBytes;

        private static readonly string[] SkipDirectories =
        {
            ".git", "node_modules", ".build", "DerivedData",
            "bin", "obj", ".vs", ".gradle", "__pycache__", ".venv", ".next",
        };

        private static readonly HashSet<string> BinaryExtensions = new(StringComparer.OrdinalIgnoreCase)
        {
            ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".ico", ".icns", ".tiff", ".webp", ".heic",
            ".pdf", ".zip", ".gz", ".tar", ".rar", ".7z", ".cab",
            ".exe", ".dll", ".so", ".dylib", ".bin", ".dat", ".db", ".sqlite",
            ".woff", ".woff2", ".ttf", ".otf", ".eot",
            ".mp3", ".wav", ".flac", ".mp4", ".mov", ".avi", ".mkv",
            ".class", ".jar", ".war", ".pyc", ".o", ".a", ".lib", ".pdb", ".wasm",
        };

        /// <summary>
        /// Runs the search rooted at <paramref name="root"/>.
        /// Returns the process exit code (0 ok, 1 root missing, 2 bad usage).
        /// </summary>
        public static int Run(string root, string query, TextWriter output,
            CancellationToken cancellationToken = default)
        {
            if (string.IsNullOrWhiteSpace(query))
            {
                output.WriteLine("usage: cod3search <query>");
                return 2;
            }
            if (!Directory.Exists(root))
            {
                output.WriteLine("cod3search: root not found: " + root);
                return 1;
            }

            var state = new SearchState(output, cancellationToken);
            try
            {
                Walk(root, root, query, state);
            }
            catch (OperationCanceledException)
            {
                // Channel closed mid-search: stop quietly.
            }
            return 0;
        }

        private sealed class SearchState
        {
            public int Count;
            public readonly TextWriter Output;
            public readonly CancellationToken Token;

            public SearchState(TextWriter output, CancellationToken token)
            {
                Output = output;
                Token = token;
            }
        }

        private static void Walk(string root, string dir, string query, SearchState state)
        {
            state.Token.ThrowIfCancellationRequested();

            string[] subdirs;
            try { subdirs = Directory.EnumerateDirectories(dir).ToArray(); }
            catch { subdirs = Array.Empty<string>(); }
            foreach (var sub in subdirs)
            {
                if (state.Count >= MaxResults) return;
                if (IsSkippedDirectory(Path.GetFileName(sub))) continue;
                Walk(root, sub, query, state);
            }

            string[] files;
            try { files = Directory.EnumerateFiles(dir).ToArray(); }
            catch { files = Array.Empty<string>(); }
            foreach (var file in files)
            {
                if (state.Count >= MaxResults) return;
                state.Token.ThrowIfCancellationRequested();
                ProcessFile(root, file, query, state);
            }
        }

        private static bool IsSkippedDirectory(string name)
        {
            foreach (var skip in SkipDirectories)
                if (string.Equals(name, skip, StringComparison.OrdinalIgnoreCase))
                    return true;
            return false;
        }

        private static void ProcessFile(string root, string file, string query, SearchState state)
        {
            string name = Path.GetFileName(file);
            // Relative to the search root with forward slashes, so the iOS
            // client can open it as SFTP path "/" + path (search root == jail).
            string rel = Path.GetRelativePath(root, file).Replace('\\', '/');

            // Filename pass.
            if (name.Contains(query, StringComparison.OrdinalIgnoreCase))
                Emit(state, rel, 0, "name", null);

            // Content pass.
            if (state.Count >= MaxResults) return;
            if (BinaryExtensions.Contains(Path.GetExtension(file))) return;
            try
            {
                if (IsTooLargeForContentSearch(new FileInfo(file).Length)) return;
            }
            catch { return; }
            if (!TryReadText(file, out string? text) || text is null) return;

            int lineNo = 0;
            foreach (var rawLine in text.Split('\n'))
            {
                if (state.Count >= MaxResults) return;
                state.Token.ThrowIfCancellationRequested();
                lineNo++;
                string line = rawLine.TrimEnd('\r');
                if (line.Contains(query, StringComparison.OrdinalIgnoreCase))
                    Emit(state, rel, lineNo, "content", line.Trim());
            }
        }

        /// <summary>
        /// Reads a file as text (BOM-aware). Returns false for binary-looking
        /// files (NUL bytes) or unreadable files.
        /// </summary>
        private static bool TryReadText(string path, out string? text)
        {
            text = null;
            try
            {
                byte[] bytes = File.ReadAllBytes(path);
                if (ContainsNul(bytes)) return false;
                if (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
                {
                    text = Encoding.UTF8.GetString(bytes, 3, bytes.Length - 3);
                }
                else if (bytes.Length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE)
                {
                    text = Encoding.Unicode.GetString(bytes, 2, bytes.Length - 2);
                }
                else if (bytes.Length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF)
                {
                    text = Encoding.BigEndianUnicode.GetString(bytes, 2, bytes.Length - 2);
                }
                else
                {
                    // Encoding.UTF8 never throws on invalid bytes (replaces them).
                    text = Encoding.UTF8.GetString(bytes);
                }
                return true;
            }
            catch { return false; }
        }

        private static bool ContainsNul(byte[] bytes)
        {
            int n = Math.Min(bytes.Length, 8192);
            for (int i = 0; i < n; i++)
                if (bytes[i] == 0) return true;
            return false;
        }

        private static void Emit(SearchState state, string path, int line, string matchType, string? lineContent)
        {
            // Manual JSON to avoid anonymous-type ternary (CS0173).
            var sb = new StringBuilder();
            sb.Append('{');
            sb.Append("\"path\":").Append(JsonSerializer.Serialize(path));
            sb.Append(",\"line\":").Append(line);
            sb.Append(",\"matchType\":").Append(JsonSerializer.Serialize(matchType));
            if (lineContent is not null)
                sb.Append(",\"lineContent\":").Append(JsonSerializer.Serialize(lineContent));
            sb.Append('}');
            state.Output.WriteLine(sb.ToString());
            state.Output.Flush();
            state.Count++;
        }
    }
}