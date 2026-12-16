using System.Security.Cryptography;

namespace Cod3ToolAgent.App;

/// <summary>A phone device that has been approved and bound to this computer.</summary>
public struct PairedDevice
{
    /// <summary>Stable phone device id assigned during pairing.</summary>
    public string DeviceId { get; init; }

    /// <summary>Display name reported by the phone.</summary>
    public string Name { get; init; }

    /// <summary>When the pairing was approved.</summary>
    public DateTimeOffset PairedAt { get; init; }

    /// <summary>Base64 32-byte ed25519 public key of this host.</summary>
    public string HostPublicKey { get; init; }

    /// <summary>One-time pairing token issued by the backend (used for one-click connect).</summary>
    public string Token { get; init; }
}

/// <summary>
/// Desktop-side pairing logic: one-time 6-digit codes (5-minute expiry,
/// invalidated after 5 wrong guesses), approve/reject flow, and the
/// persisted list of bound phone devices.
/// </summary>
public class PairingService
{
    private const int CodeLength = 6;
    private const int MaxGuesses = 5;
    private readonly TimeSpan _codeLifetime;
    private readonly Func<DateTimeOffset> _now;
    private readonly string _dataDir;

    private readonly object _gate = new();

    private readonly List<PairedDevice> _devices = new();
    private string? _currentCode;
    private DateTimeOffset _codeCreatedAt;
    private int _wrongGuesses;
    private bool _codeInvalidated;
    private (string PhoneName, string PhoneDeviceId)? _pendingRequest;

    /// <summary>Raised when a phone presents a valid code and awaits approval (phoneName, phoneDeviceId).</summary>
    public event Action<string, string>? PairingRequested;

    /// <summary>Raised after the user approves a pending request (phoneDeviceId, phoneName, hostPublicKey).</summary>
    public event Action<string, string, string>? Paired;

    /// <summary>Base64-encoded 32-byte ed25519 public key of this host (0x04 prefix stripped).</summary>
    public string HostPublicKey { get; }

    /// <summary>Currently bound phone devices.</summary>
    public IReadOnlyList<PairedDevice> Devices
    {
        get { lock (_gate) return _devices.ToArray(); }
    }

    /// <summary>Creates the service, generates the host ed25519 key pair and loads bound devices from disk.</summary>
    public PairingService() : this(TimeSpan.FromMinutes(5), () => DateTimeOffset.UtcNow, DefaultDataDir())
    {
    }

    /// <summary>
    /// Creates the service with a custom code lifetime, clock and data directory.
    /// Exposed for unit tests so code expiry can be exercised deterministically and
    /// the on-disk key/devices are isolated from the user's real %LOCALAPPDATA%;
    /// production uses the parameterless constructor (5-minute lifetime, wall clock,
    /// %LOCALAPPDATA%\Cod3Tool).
    /// </summary>
    internal PairingService(TimeSpan codeLifetime, Func<DateTimeOffset> now, string dataDir)
    {
        _codeLifetime = codeLifetime;
        _now = now;
        _dataDir = dataDir;
        HostPublicKey = EnsureHostKey();
        LoadDevices();
    }

    private static string DefaultDataDir() =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Cod3Tool");

    private string KeyDir => _dataDir;

    private string KeyPath => Path.Combine(_dataDir, "device_ed25519");

    private string PubKeyPath => Path.Combine(_dataDir, "device_ed25519.pub");

    /// <summary>
    /// Returns the base64 ed25519 public key of this host. Reuses an existing key pair
    /// under %LOCALAPPDATA%\Cod3Tool, otherwise generates one via the system ssh-keygen.
    /// </summary>
    private string EnsureHostKey()
    {
        if (File.Exists(PubKeyPath))
            return ReadPublicKey();

        Directory.CreateDirectory(KeyDir);

        string sshKeygen = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "OpenSSH", "ssh-keygen.exe");
        if (!File.Exists(sshKeygen))
            throw new Exception("找不到 ssh-keygen.exe（C:\\Windows\\System32\\OpenSSH\\ssh-keygen.exe），無法產生裝置金鑰。請確認 Windows 已安裝 OpenSSH 元件。");

        var psi = new System.Diagnostics.ProcessStartInfo
        {
            FileName = sshKeygen,
            RedirectStandardError = true,
            RedirectStandardOutput = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        psi.ArgumentList.Add("-t");
        psi.ArgumentList.Add("ed25519");
        psi.ArgumentList.Add("-N");
        psi.ArgumentList.Add(string.Empty);
        psi.ArgumentList.Add("-C");
        psi.ArgumentList.Add("cod3tool-device");
        psi.ArgumentList.Add("-f");
        psi.ArgumentList.Add(KeyPath);

        try
        {
            using var proc = System.Diagnostics.Process.Start(psi);
            if (proc is null)
                throw new Exception("無法啟動 ssh-keygen.exe，無法產生裝置金鑰。");
            string error = proc.StandardError.ReadToEnd();
            proc.WaitForExit();
            if (proc.ExitCode != 0 || !File.Exists(PubKeyPath))
                throw new Exception("ssh-keygen 產生 ed25519 金鑰失敗：" + (error.Trim() == string.Empty ? "未知錯誤" : error.Trim()));
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or System.IO.IOException)
        {
            throw new Exception("無法執行 ssh-keygen.exe 產生裝置金鑰：" + ex.Message);
        }

        return ReadPublicKey();
    }

    private string ReadPublicKey()
    {
        string content = File.ReadAllText(PubKeyPath).Trim();
        string[] tokens = content.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (tokens.Length < 2)
            throw new Exception("裝置公開金鑰檔格式錯誤（device_ed25519.pub），請刪除後重試。");
        return tokens[1];
    }

    /// <summary>Generates a fresh 6-digit pairing code and invalidates any previous one.</summary>
    public string NewCode()
    {
        byte[] bytes = new byte[CodeLength];
        RandomNumberGenerator.Fill(bytes);
        var code = new string(bytes.Select(b => (char)('0' + b % 10)).ToArray());
        lock (_gate)
        {
            _currentCode = code;
            _codeCreatedAt = _now();
            _wrongGuesses = 0;
            _codeInvalidated = false;
            _pendingRequest = null;
        }
        return code;
    }

    /// <summary>
    /// Validates a presented pairing code. On success the code is consumed, a pending
    /// request is recorded and <see cref="PairingRequested"/> is raised (user must still
    /// press Approve). On failure the wrong-guess counter increases; after 5 wrong
    /// guesses the code is invalidated.
    /// </summary>
    public bool TryConsume(string code, string phoneName, string phoneDeviceId)
    {
        string? pendingName = null;
        string? pendingId = null;
        lock (_gate)
        {
            if (_currentCode is null || _codeInvalidated)
                return false;
            if (_now() - _codeCreatedAt > _codeLifetime)
            {
                _currentCode = null;
                return false;
            }
            if (!CryptographicOperations.FixedTimeEquals(
                    System.Text.Encoding.UTF8.GetBytes(code ?? string.Empty),
                    System.Text.Encoding.UTF8.GetBytes(_currentCode)))
            {
                _wrongGuesses++;
                if (_wrongGuesses >= MaxGuesses)
                {
                    _currentCode = null;
                    _codeInvalidated = true;
                }
                return false;
            }

            _currentCode = null;
            _pendingRequest = (phoneName, phoneDeviceId);
            pendingName = phoneName;
            pendingId = phoneDeviceId;
        }

        if (pendingName is not null && pendingId is not null)
            PairingRequested?.Invoke(pendingName, pendingId);
        return true;
    }

    /// <summary>Approves the pending pairing request: binds the device, persists it and raises <see cref="Paired"/>.</summary>
    public void Approve()
    {
        string? phoneId = null;
        string? phoneName = null;
        lock (_gate)
        {
            if (_pendingRequest is not (var name, var id))
                return;
            _pendingRequest = null;
            phoneId = id;
            phoneName = name;
            _devices.Add(new PairedDevice
            {
                DeviceId = id,
                Name = name,
                PairedAt = DateTimeOffset.UtcNow,
                HostPublicKey = HostPublicKey,
            });
        }

        SaveDevices();
        if (phoneId is not null && phoneName is not null)
            Paired?.Invoke(phoneId, phoneName, HostPublicKey);
    }

    /// <summary>Rejects the pending pairing request without binding anything.</summary>
    public void Reject()
    {
        lock (_gate)
        {
            _pendingRequest = null;
        }
    }

    /// <summary>
    /// Stores the backend-issued pairing token for an already bound device and
    /// persists the change. Called when the server confirms a pairing as approved.
    /// </summary>
    public void BindToken(string phoneDeviceId, string token)
    {
        lock (_gate)
        {
            var existing = _devices.FirstOrDefault(d => d.DeviceId == phoneDeviceId);
            var updated = existing.DeviceId == phoneDeviceId
                ? new PairedDevice
                {
                    DeviceId = existing.DeviceId,
                    Name = existing.Name,
                    PairedAt = existing.PairedAt,
                    HostPublicKey = existing.HostPublicKey,
                    Token = token,
                }
                : new PairedDevice
                {
                    DeviceId = phoneDeviceId,
                    Name = phoneDeviceId,
                    PairedAt = DateTimeOffset.UtcNow,
                    HostPublicKey = HostPublicKey,
                    Token = token,
                };
            _devices.RemoveAll(d => d.DeviceId == phoneDeviceId);
            _devices.Add(updated);
        }
        SaveDevices();
    }

    /// <summary>Removes a bound device by id and persists the change.</summary>
    public void Unbind(string phoneDeviceId)
    {
        lock (_gate)
        {
            _devices.RemoveAll(d => d.DeviceId == phoneDeviceId);
        }
        SaveDevices();
    }

    private string DevicesPath => Path.Combine(_dataDir, "devices.json");

    private void LoadDevices()
    {
        try
        {
            string path = DevicesPath;
            if (!File.Exists(path))
                return;
            var list = System.Text.Json.JsonSerializer.Deserialize<List<PairedDevice>>(File.ReadAllText(path));
            if (list is not null)
                lock (_gate) _devices.AddRange(list);
        }
        catch
        {
            // Corrupt or unreadable file: start with an empty device list.
        }
    }

    private void SaveDevices()
    {
        List<PairedDevice> snapshot;
        lock (_gate) snapshot = _devices.ToList();
        try
        {
            string path = DevicesPath;
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path,
                System.Text.Json.JsonSerializer.Serialize(snapshot, new System.Text.Json.JsonSerializerOptions { WriteIndented = true }),
                System.Text.Encoding.UTF8);
        }
        catch
        {
            // Persistence failure is non-fatal; in-memory state remains authoritative.
        }
    }
}
