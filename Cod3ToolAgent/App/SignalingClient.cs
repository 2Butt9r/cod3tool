using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;

namespace Cod3ToolAgent.App;

/// <summary>
/// WebSocket signaling client used by the desktop agent in the Easy Setup flow.
/// Connects to the Go signaling server ({serverUrl}/ws), registers this computer
/// as the first message, keeps the link alive with periodic heartbeats, and
/// surfaces connection state and pairing events to the UI layer.
/// Wire format: {"type": &lt;kind&gt;, "deviceId": &lt;string&gt;, "payload": { "&lt;kind&gt;": { ... } }}.
/// All socket writes are serialized; events are always raised on the thread pool.
/// </summary>
public sealed class SignalingClient : IAsyncDisposable
{
    private const string ClientVersion = "0.1.0";
    private const int HeartbeatIntervalMs = 25_000;
    private const int ReceiveBufferSize = 16_384;
    private static readonly TimeSpan ConnectTimeout = TimeSpan.FromSeconds(10);

    private readonly string _serverUrl;
    private readonly string _deviceId;
    private readonly string _deviceName;

    private readonly SemaphoreSlim _writeLock = new(1, 1);
    private readonly CancellationTokenSource _lifespanCts = new();
    private CancellationTokenSource _sessionCts = new();

    private ClientWebSocket? _socket;
    private Task? _receiveTask;
    private Task? _heartbeatTask;
    private Task? _reconnectTask;
    private volatile bool _connected;
    private int _disconnectedRaised; // 0 = not yet, 1 = raised (Interlocked guard)
    private int _connecting;         // 0 = idle, 1 = ConnectAsync in flight (Interlocked guard)

    /// <summary>Raised after the server acknowledged registration. Argument: server-assigned deviceId.</summary>
    public event Action<string>? Connected;

    /// <summary>Raised when a phone presents a pairing code and awaits approval.
    /// Arguments: (code, phoneId, phoneProtocolVersion). The version is 0 when
    /// the phone is too old to report one (DECISIONS.md §18).</summary>
    public event Action<string, string, int>? PairingRequested;

    /// <summary>Raised when a pending pairing is decided. Arguments: (code, phoneId, "approved"|"rejected", pairingToken).</summary>
    public event Action<string, string, string, string>? PairingResult;

    /// <summary>Raised when the signaling connection is lost or closed.</summary>
    public event Action<string>? Disconnected;

    /// <summary>Raised while the client is waiting before a reconnect attempt.</summary>
    public event Action? Reconnecting;

    /// <summary>Raised when the server sends an error message. Argument: human-readable message.</summary>
    public event Action<string>? ErrorReceived;

    /// <summary>True after registerAck has been received and before the socket closes.</summary>
    public bool IsConnected => _connected;

    /// <summary>
    /// The agent's SSH host public key in OpenSSH format, included in the register
    /// message so the backend can store it. Public key only — never the private key.
    /// </summary>
    public string HostPublicKey { get; set; } = string.Empty;

    /// <summary>
    /// SHA-256 fingerprint (base64url, no padding) of the signaling
    /// server certificate observed on the current/last connection.
    /// The pairing QR code carries it as fp= so the phone pins exactly
    /// this certificate (DECISIONS section 19). Null until a wss
    /// connection has presented a certificate.
    /// </summary>
    public string? ServerCertFingerprint { get; private set; }

    /// <summary>
    /// Creates the client. <paramref name="serverUrl"/> is the WebSocket base URL
    /// (e.g. "ws://127.0.0.1:18443"); the client appends "/ws" to it.
    /// </summary>
    public SignalingClient(string serverUrl, string deviceId, string deviceName)
    {
        _serverUrl = serverUrl ?? throw new ArgumentNullException(nameof(serverUrl));
        _deviceId = deviceId ?? throw new ArgumentNullException(nameof(deviceId));
        _deviceName = deviceName ?? string.Empty;
    }

    /// <summary>
    /// Connects to the signaling server, sends the register message first, then
    /// starts the receive loop and the 25-second heartbeat loop, and starts the
    /// auto-reconnect loop. <see cref="IsConnected"/> becomes true once registerAck
    /// arrives. Connection loss triggers automatic reconnects with 2s → 5s → 10s →
    /// 30s backoff (capped at 30s) until <see cref="DisposeAsync"/> is called.
    /// </summary>
    public async Task ConnectAsync(CancellationToken ct = default)
    {
        // Each ConnectAsync starts a fresh session: cancel any previous
        // reconnect loop before opening a new socket.
        _sessionCts.Cancel();
        _sessionCts.Dispose();
        _sessionCts = new CancellationTokenSource();
        try
        {
            await TryConnectAsync(ct);
        }
        catch (OperationCanceledException)
        {
            // Caller cancelled; nothing to report.
        }
        catch (Exception ex)
        {
            // First attempt failed (network down, server unreachable): surface
            // the reason so the UI never pretends we are connected. The
            // reconnect loop keeps retrying in the background.
            OnThread(() => ErrorReceived?.Invoke(DescribeConnectFailure(ex)));
        }
        if (_reconnectTask is null || _reconnectTask.IsCompleted)
            // The loop follows the session token so DisconnectAsync can stop it.
            _reconnectTask = Task.Run(() => ReconnectLoopAsync(_sessionCts.Token));
    }

    /// <summary>
    /// Performs a single connect attempt (socket open + register + loops).
    /// Returns true when the socket is open; registerAck may still be pending.
    /// </summary>
    private async Task<bool> TryConnectAsync(CancellationToken ct)
    {
        if (_socket is not null && _socket.State == WebSocketState.Open)
            return true;
        if (Interlocked.Exchange(ref _connecting, 1) == 1)
            return false; // another attempt is already in flight

        try
        {
            using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _sessionCts.Token);
            var socket = new ClientWebSocket();
            socket.Options.KeepAliveInterval = TimeSpan.FromSeconds(30);
            // Self-signed signaling certificate (DECISIONS section 19):
            // record its fingerprint for the pairing QR code. The phone
            // is the pinning side; the agent only reports what it saw.
            socket.Options.RemoteCertificateValidationCallback =
                (sender, certificate, chain, errors) =>
                {
                    if (certificate is not null)
                    {
                        byte[] hash = System.Security.Cryptography.SHA256.HashData(
                            certificate.GetRawCertData());
                        ServerCertFingerprint = Convert.ToBase64String(hash)
                            .Replace('+', '-').Replace('/', '_').TrimEnd('=');
                    }
                    return true;
                };

            string wsUrl = _serverUrl.TrimEnd('/') + "/ws";
            try
            {
                using var connectCts = CancellationTokenSource.CreateLinkedTokenSource(linked.Token);
                connectCts.CancelAfter(ConnectTimeout);
                await socket.ConnectAsync(new Uri(wsUrl), connectCts.Token);
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested)
            {
                socket.Dispose();
                throw new TimeoutException($"連線信令伺服器逾時（10 秒）：{wsUrl}");
            }
            catch
            {
                socket.Dispose();
                throw;
            }

            _socket = socket;
            _disconnectedRaised = 0;
            _connected = false;

            // Register must be the FIRST message on the socket.
            await SendRawAsync(BuildMessage("register", new { register = new { name = _deviceName, os = "windows", version = ClientVersion, protocolVersion = ProtocolVersion.Current, hostKey = HostPublicKey } }), linked.Token);

            _receiveTask = Task.Run(() => ReceiveLoopAsync(socket, linked.Token));
            _heartbeatTask = Task.Run(() => HeartbeatLoopAsync(socket, linked.Token));
            return true;
        }
        finally
        {
            Interlocked.Exchange(ref _connecting, 0);
        }
    }

    /// <summary>
    /// Keeps the signaling link alive: whenever the socket drops, waits with
    /// exponential backoff (2s → 5s → 10s → 30s, capped) and retries until
    /// disposed. Raises <see cref="Reconnecting"/> before each backoff wait.
    /// </summary>
    private async Task ReconnectLoopAsync(CancellationToken ct)
    {
        TimeSpan[] backoff =
        {
            TimeSpan.FromSeconds(2), TimeSpan.FromSeconds(5),
            TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(30),
        };
        int step = 0;

        while (!ct.IsCancellationRequested)
        {
            if (IsConnected)
            {
                step = 0;
                try
                {
                    await Task.Delay(1000, ct);
                }
                catch (OperationCanceledException)
                {
                    return;
                }
                continue;
            }

            // Socket open but registerAck never arrived: give it a short grace
            // period, then force-close so the next attempt re-registers.
            if (await WaitForConnectedOrClosedAsync(15_000, ct))
                continue;
            var stale = _socket;
            if (stale is not null && stale.State == WebSocketState.Open)
            {
                try { stale.Abort(); } catch { /* best effort */ }
            }

            try
            {
                var delay = backoff[Math.Min(step, backoff.Length - 1)];
                step++;
                // Tell the UI we are in the reconnecting state before every wait.
                OnThread(() => Reconnecting?.Invoke());
                await Task.Delay(delay, ct);
            }
            catch (OperationCanceledException)
            {
                return;
            }

            if (ct.IsCancellationRequested)
                return;

            try
            {
                await TryConnectAsync(ct);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (Exception ex)
            {
                // Connection failed (network down, server unreachable): tell
                // the UI why, then loop again and retry with the next backoff
                // step.
                OnThread(() => ErrorReceived?.Invoke(DescribeConnectFailure(ex)));
            }
        }
    }

    /// <summary>
    /// Waits until <see cref="IsConnected"/> is true, the socket closes, or the
    /// timeout elapses. Returns true only when the connection was established.
    /// </summary>
    private async Task<bool> WaitForConnectedOrClosedAsync(int timeoutMs, CancellationToken ct)
    {
        var deadline = Environment.TickCount64 + timeoutMs;
        while (!ct.IsCancellationRequested && Environment.TickCount64 < deadline)
        {
            if (IsConnected)
                return true;
            var socket = _socket;
            if (socket is null || socket.State != WebSocketState.Open)
                return false;
            await Task.Delay(250, ct);
        }
        return IsConnected;
    }

    /// <summary>Sends a freshly generated pairing code to the server.</summary>
    public Task SendPairingCodeAsync(string code, int ttlSeconds = 300, CancellationToken ct = default)
        => SendRawAsync(BuildMessage("pairingCode", new { pairingCode = new { code, ttlSeconds } }), ct);

    /// <summary>Sends the user's approve/reject decision for a pending pairing request.
    /// The agent's protocol version is always included so the server can echo it
    /// back to the phone (version check, DECISIONS.md §18). An optional
    /// <paramref name="reason"/> is forwarded to the phone on reject
    /// (e.g. the Chinese "手機端太舊，請更新 App").</summary>
    public Task SendPairingDecisionAsync(string code, string phoneId, bool approved, string? reason = null, CancellationToken ct = default)
    {
        object decision = string.IsNullOrEmpty(reason)
            ? new { code, phoneId, action = approved ? "approved" : "rejected", agentProtocolVersion = ProtocolVersion.Current }
            : new { code, phoneId, action = approved ? "approved" : "rejected", agentProtocolVersion = ProtocolVersion.Current, reason };
        return SendRawAsync(BuildMessage("pairingDecision", new { pairingDecision = decision }), ct);
    }

    /// <summary>Sends a disconnect message, closes the socket and clears <see cref="IsConnected"/>.</summary>
    public async Task DisconnectAsync()
    {
        var socket = _socket;
        if (socket is not null)
        {
            try
            {
                if (socket.State == WebSocketState.Open)
                {
                    await SendRawAsync(BuildMessage("disconnect", new { }), CancellationToken.None);
                    using var closeCts = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                    await socket.CloseAsync(WebSocketCloseStatus.NormalClosure, "client disconnect", closeCts.Token);
                }
            }
            catch
            {
                // Best effort; the receive loop also marks us disconnected.
            }
        }

        MarkDisconnected();
        // Intentional close: stop the auto-reconnect loop so the client
        // stays offline until ConnectAsync is called again.
        _sessionCts.Cancel();
    }

    /// <summary>Cancels background loops and closes the socket if still open.</summary>
    public async ValueTask DisposeAsync()
    {
        _lifespanCts.Cancel();
        _sessionCts.Cancel();
        try
        {
            var socket = _socket;
            if (socket is not null)
            {
                if (socket.State == WebSocketState.Open)
                {
                    using var closeCts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
                    await socket.CloseAsync(WebSocketCloseStatus.NormalClosure, "disposing", closeCts.Token);
                }
                socket.Dispose();
            }
        }
        catch
        {
            // Ignore close failures during disposal.
        }

        if (_receiveTask is not null)
        {
            try { await _receiveTask; } catch { /* loop already swallowed its exceptions */ }
        }
        if (_heartbeatTask is not null)
        {
            try { await _heartbeatTask; } catch { /* loop already swallowed its exceptions */ }
        }
        if (_reconnectTask is not null)
        {
            try { await _reconnectTask; } catch { /* loop already swallowed its exceptions */ }
        }

        _lifespanCts.Dispose();
        _sessionCts.Dispose();
        _writeLock.Dispose();
    }

    private async Task ReceiveLoopAsync(ClientWebSocket socket, CancellationToken ct)
    {
        var buffer = new byte[ReceiveBufferSize];
        try
        {
            while (!ct.IsCancellationRequested && socket.State == WebSocketState.Open)
            {
                using var message = new MemoryStream();
                WebSocketReceiveResult result;
                do
                {
                    result = await socket.ReceiveAsync(buffer, ct);
                    if (result.MessageType == WebSocketMessageType.Close)
                    {
                        await CloseSocketAsync(socket, WebSocketCloseStatus.NormalClosure, "server closed");
                        return;
                    }
                    message.Write(buffer, 0, result.Count);
                } while (!result.EndOfMessage);

                if (message.Length == 0)
                    continue;

                try
                {
                    using var doc = JsonDocument.Parse(message.ToArray());
                    Dispatch(doc.RootElement);
                }
                catch (JsonException)
                {
                    // Malformed frame: ignore it, keep the connection alive.
                }
            }
        }
        catch (OperationCanceledException)
        {
            // Normal shutdown via DisposeAsync.
        }
        catch
        {
            // Network error or socket fault: fall through to MarkDisconnected.
        }
        finally
        {
            MarkDisconnected();
        }
    }

    private async Task HeartbeatLoopAsync(ClientWebSocket socket, CancellationToken ct)
    {
        try
        {
            while (!ct.IsCancellationRequested && socket.State == WebSocketState.Open)
            {
                await Task.Delay(HeartbeatIntervalMs, ct);
                await SendRawAsync(BuildMessage("heartbeat", new { }), ct);
            }
        }
        catch (OperationCanceledException)
        {
            // Normal shutdown.
        }
        catch
        {
            // Socket died; the receive loop raises Disconnected.
        }
    }

    private void Dispatch(JsonElement root)
    {
        if (!root.TryGetProperty("type", out var typeEl) || typeEl.ValueKind != JsonValueKind.String)
            return;

        string type = typeEl.GetString() ?? string.Empty;
        JsonElement payload = root.TryGetProperty("payload", out var p) ? p : default;

        switch (type)
        {
            case "registerAck":
                string? ackedId = payload.ValueKind == JsonValueKind.Object
                    && payload.TryGetProperty("registerAck", out var ra)
                    && ra.TryGetProperty("deviceId", out var id)
                        ? id.GetString()
                        : null;
                _connected = true;
                string finalId = ackedId ?? _deviceId;
                OnThread(() => Connected?.Invoke(finalId));
                break;

            case "pairingStatus":
                if (payload.ValueKind == JsonValueKind.Object && payload.TryGetProperty("pairingStatus", out var ps))
                {
                    string code = GetString(ps, "code");
                    string phoneId = GetString(ps, "phoneId");
                    string action = GetString(ps, "action");
                    string token = GetString(ps, "pairingToken");
                    // Phone protocol version (DECISIONS.md §18); 0 when the
                    // phone is too old to report one.
                    int phoneProtocolVersion = ps.ValueKind == JsonValueKind.Object
                        && ps.TryGetProperty("phoneProtocolVersion", out var pv)
                        && pv.ValueKind == JsonValueKind.Number
                            ? pv.GetInt32()
                            : 0;
                    if (action == "requested")
                        OnThread(() => PairingRequested?.Invoke(code, phoneId, phoneProtocolVersion));
                    else if (action == "approved" || action == "rejected")
                        OnThread(() => PairingResult?.Invoke(code, phoneId, action, token));
                }
                break;

            case "error":
                if (payload.ValueKind == JsonValueKind.Object && payload.TryGetProperty("error", out var err))
                {
                    string code = GetString(err, "code");
                    string msg = GetString(err, "message");
                    string human = string.IsNullOrEmpty(msg) ? code : (string.IsNullOrEmpty(code) ? msg : $"{code}: {msg}");
                    OnThread(() => ErrorReceived?.Invoke(human));
                }
                break;

            // status / computers / heartbeatAck: no action needed on the desktop side.
            default:
                break;
        }
    }

    private async Task SendRawAsync(string json, CancellationToken ct)
    {
        var socket = _socket;
        if (socket is null || socket.State != WebSocketState.Open)
            return;

        byte[] data = Encoding.UTF8.GetBytes(json);
        await _writeLock.WaitAsync(ct);
        try
        {
            await socket.SendAsync(data, WebSocketMessageType.Text, endOfMessage: true, ct);
        }
        finally
        {
            _writeLock.Release();
        }
    }

    private string BuildMessage(string type, object? payload)
    {
        var envelope = new { type, deviceId = _deviceId, payload = payload ?? new { } };
        return JsonSerializer.Serialize(envelope);
    }

    private static Task CloseSocketAsync(ClientWebSocket socket, WebSocketCloseStatus status, string reason)
    {
        return Task.Run(async () =>
        {
            try
            {
                if (socket.State is WebSocketState.Open or WebSocketState.CloseReceived)
                {
                    using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                    await socket.CloseAsync(status, reason, cts.Token);
                }
            }
            catch
            {
                // Best effort.
            }
        });
    }

    /// <summary>
    /// Maps a connect failure to a user-facing Chinese message so the UI can
    /// clearly show why the relay is unreachable (never pretend we are
    /// connected).
    /// </summary>
    private static string DescribeConnectFailure(Exception ex)
    {
        if (ex is TimeoutException)
            return ex.Message; // already Chinese: 連線信令伺服器逾時（10 秒）
        if (ex is WebSocketException wse)
            return $"WebSocket 連線失敗：{wse.Message}";
        if (ex is SocketException se)
        {
            return se.SocketErrorCode switch
            {
                SocketError.HostNotFound => "找不到伺服器網域（DNS 解析失敗），請檢查網路有沒有連上",
                SocketError.TimedOut => "連線逾時，請檢查網路有沒有連上、或防火牆有沒有擋",
                SocketError.ConnectionRefused => "伺服器拒絕連線，請確認中繼（FRP）有沒有在跑",
                _ => $"網路連線失敗（{se.SocketErrorCode}）：{se.Message}",
            };
        }
        if (ex is UriFormatException)
            return "伺服器位址格式錯誤，請檢查設定";
        return $"連線失敗：{ex.Message}";
    }

    private void MarkDisconnected()
    {
        if (!_connected)
            return;
        _connected = false;
        if (Interlocked.Exchange(ref _disconnectedRaised, 1) == 0)
            OnThread(() => Disconnected?.Invoke(string.Empty));
    }

    private static void OnThread(Action action)
    {
        // Events are always raised on the thread pool so handlers never run on
        // the socket I/O path; handler exceptions must not take down the client.
        _ = Task.Run(() =>
        {
            try
            {
                action();
            }
            catch
            {
                // Never throw from event dispatch.
            }
        });
    }

    private static string GetString(JsonElement el, string name) =>
        el.ValueKind == JsonValueKind.Object
        && el.TryGetProperty(name, out var v)
        && v.ValueKind == JsonValueKind.String
            ? v.GetString() ?? string.Empty
            : string.Empty;
}
