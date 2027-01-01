// FetchCommandService.cs
// Browser tab forwarding (Butter 2027-01-02, DECISIONS.md section 27):
// the phone sends `cod3fetch <base64url-json>` over the SSH exec channel
// (same interception pattern as cod3search / cod3git) and this service
// makes the HTTP request from the computer, so localhost dev sites are
// reachable from the phone. Only an already-paired phone can reach this
// (authenticated SSH session); only http/https URLs are fetched.
//
// Request JSON:  { method, url, headers, bodyBase64 }
// Response JSON: { status, headers, bodyBase64, error }
// Redirects are NOT followed here; the phone rewrites Location into its
// cod3http(s) scheme so relative resources keep resolving.

using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Threading.Tasks;

namespace Cod3ToolAgent.App
{
    public static class FetchCommandService
    {
        public const string CommandName = "cod3fetch";

        /// <summary>Response body cap; dev assets are far below this.</summary>
        public const int MaxBodyBytes = 16 * 1024 * 1024;

        private static readonly HttpClient Client = CreateClient();

        private static HttpClient CreateClient()
        {
            var handler = new HttpClientHandler
            {
                AllowAutoRedirect = false,
                AutomaticDecompression = DecompressionMethods.All,
            };
            return new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(30) };
        }

        public sealed class FetchRequest
        {
            public string Method { get; set; } = "GET";
            public string Url { get; set; } = string.Empty;
            public Dictionary<string, string> Headers { get; set; } = new();
            public string? BodyBase64 { get; set; }
        }

        public sealed class FetchResponse
        {
            public int Status { get; set; }
            public Dictionary<string, string> Headers { get; set; } = new();
            public string BodyBase64 { get; set; } = string.Empty;
            public string? Error { get; set; }
        }

        private static readonly JsonSerializerOptions JsonOptions = new()
        {
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
            PropertyNameCaseInsensitive = true,
        };

        /// <summary>Decode the base64url JSON request sent by the phone.</summary>
        public static FetchRequest DecodeRequest(string encoded)
        {
            string b64 = (encoded ?? string.Empty).Trim()
                .Replace('-', '+').Replace('_', '/');
            switch (b64.Length % 4)
            {
                case 2: b64 += "=="; break;
                case 3: b64 += "="; break;
            }
            string json = Encoding.UTF8.GetString(Convert.FromBase64String(b64));
            return JsonSerializer.Deserialize<FetchRequest>(json, JsonOptions)
                ?? throw new InvalidOperationException("empty request");
        }

        /// <summary>Only http/https may be fetched from the computer.</summary>
        public static bool IsAllowedUrl(string url)
        {
            return Uri.TryCreate(url, UriKind.Absolute, out var uri)
                && (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps);
        }

        /// <summary>Chinese explanation for a failed fetch.</summary>
        public static string DescribeError(Exception ex, string url)
        {
            string host = Uri.TryCreate(url, UriKind.Absolute, out var uri)
                ? uri.Authority : url;
            if (ex is TaskCanceledException)
                return "連線 " + host + " 逾時：網站可能還在啟動，等一下再重新整理。";
            string message = ex.Message;
            if (message.Contains("refused", StringComparison.OrdinalIgnoreCase)
                || message.Contains("actively refused", StringComparison.OrdinalIgnoreCase))
                return "連不上 " + host + "：電腦上這個 port 沒有網站，確認開發伺服器有啟動（例如 npm run dev）再重新整理。";
            if (message.Contains("No such host", StringComparison.OrdinalIgnoreCase)
                || message.Contains("Name or service not known", StringComparison.OrdinalIgnoreCase))
                return "找不到 " + host + "：請檢查網址有沒有打錯。";
            return "無法載入 " + host + "：" + message;
        }

        /// <summary>Perform the fetch; never throws, errors ride the JSON.</summary>
        public static async Task<FetchResponse> FetchAsync(FetchRequest request)
        {
            if (!IsAllowedUrl(request.Url))
            {
                return new FetchResponse
                {
                    Status = 0,
                    Error = "只支援 http / https 網址：" + request.Url,
                };
            }
            try
            {
                using var message = new HttpRequestMessage(
                    new HttpMethod(string.IsNullOrWhiteSpace(request.Method) ? "GET" : request.Method),
                    request.Url);
                byte[]? body = string.IsNullOrEmpty(request.BodyBase64)
                    ? null
                    : Convert.FromBase64String(request.BodyBase64);
                if (body is not null)
                    message.Content = new ByteArrayContent(body);
                foreach (var header in request.Headers)
                {
                    // Content headers belong on the content, the rest on
                    // the request; TryAddWithoutValidation keeps odd
                    // browser headers from throwing.
                    if (!message.Headers.TryAddWithoutValidation(header.Key, header.Value)
                        && message.Content is not null)
                    {
                        message.Content.Headers.TryAddWithoutValidation(header.Key, header.Value);
                    }
                }
                using var response = await Client.SendAsync(
                    message, HttpCompletionOption.ResponseHeadersRead);
                var headers = new Dictionary<string, string>();
                foreach (var header in response.Headers)
                    headers[header.Key] = string.Join(", ", header.Value);
                foreach (var header in response.Content.Headers)
                    headers[header.Key] = string.Join(", ", header.Value);
                byte[] bytes = await response.Content.ReadAsByteArrayAsync();
                if (bytes.Length > MaxBodyBytes)
                {
                    return new FetchResponse
                    {
                        Status = 0,
                        Error = "回應太大（超過 16 MB），瀏覽器分頁無法載入。",
                    };
                }
                return new FetchResponse
                {
                    Status = (int)response.StatusCode,
                    Headers = headers,
                    BodyBase64 = Convert.ToBase64String(bytes),
                };
            }
            catch (Exception ex)
            {
                return new FetchResponse
                {
                    Status = 0,
                    Error = DescribeError(ex, request.Url),
                };
            }
        }

        /// <summary>Exec entry point: decode, fetch, write JSON to stdout.</summary>
        public static int Run(string encoded, Stream stdout, Stream stderr)
        {
            FetchResponse response;
            try
            {
                var request = DecodeRequest(encoded);
                response = FetchAsync(request).GetAwaiter().GetResult();
            }
            catch (Exception ex)
            {
                response = new FetchResponse
                {
                    Status = 0,
                    Error = "電腦端瀏覽器轉發失敗：" + ex.Message,
                };
            }
            byte[] json = JsonSerializer.SerializeToUtf8Bytes(response, JsonOptions);
            stdout.Write(json, 0, json.Length);
            stdout.Flush();
            return response.Error is null ? 0 : 1;
        }
    }
}
