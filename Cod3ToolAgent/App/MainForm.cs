using System.Drawing.Imaging;
using QRCoder;

namespace Cod3ToolAgent.App;

/// <summary>
/// Main window of the Cod3Tool desktop agent: SSH status, pairing (6-digit code
/// + QR), paired device list, and the auto-start toggle.
/// </summary>
public class MainForm : Form
{
    private readonly SshServerService _ssh;
    private readonly PairingService _pairing;
    private readonly SignalingClient _signaling;

    private readonly Label _statusLabel;
    private readonly Label _signalingStatusLabel;
    private readonly Label _codeLabel;
    private readonly PictureBox _qrBox;
    private readonly Label _pairingStatusLabel;
    private readonly ListBox _deviceList;
    private readonly CheckBox _autoStartBox;
    private readonly NotifyIcon _trayIcon;

    private string? _currentCode;
    private string? _lastSignalingError;
    private bool _exiting;

    /// <summary>Creates the main window. The SSH server starts when the form loads.</summary>
    public MainForm(SshServerService ssh, PairingService pairing)
    {
        _ssh = ssh;
        _pairing = pairing;

        _signaling = new SignalingClient(
            Environment.GetEnvironmentVariable("COD3TOOL_SIGNALING") ?? "wss://chung-cht1.taiwanfrp.me:18443",
            GetOrCreateDeviceId(),
            Environment.MachineName);
        _signaling.HostPublicKey = pairing.HostPublicKey;

        Text = "Cod3Tool 電腦端";
        StartPosition = FormStartPosition.CenterScreen;
        MinimumSize = new Size(460, 520);
        Size = new Size(460, 520);

        _statusLabel = new Label
        {
            AutoSize = true,
            Dock = DockStyle.Top,
            Height = 30,
            TextAlign = ContentAlignment.MiddleLeft,
            Padding = new Padding(8, 6, 8, 0),
            Text = "Cod3Tool 電腦端",
            Font = new Font(Font.FontFamily, 11f, FontStyle.Bold),
        };

        _signalingStatusLabel = new Label
        {
            AutoSize = true,
            Dock = DockStyle.Top,
            Height = 24,
            TextAlign = ContentAlignment.MiddleLeft,
            Padding = new Padding(8, 0, 8, 0),
            Text = "信令：連線中…",
            Font = new Font(Font.FontFamily, 9f),
            ForeColor = Color.Gray,
        };

        var pairingPanel = new Panel
        {
            Dock = DockStyle.Top,
            Height = 240,
            Padding = new Padding(8),
        };

        _codeLabel = new Label
        {
            AutoSize = true,
            Text = "— — — — — —",
            Font = new Font(Font.FontFamily, 26f, FontStyle.Bold),
            TextAlign = ContentAlignment.MiddleCenter,
            Location = new Point(10, 30),
        };

        var codeCaption = new Label
        {
            AutoSize = true,
            Text = "配對碼：",
            Font = new Font(Font.FontFamily, 10f),
            Location = new Point(10, 8),
        };

        var newCodeButton = new Button
        {
            Text = "產生新碼",
            AutoSize = true,
            Location = new Point(10, 100),
            MinimumSize = new Size(100, 44),
        };
        newCodeButton.Click += OnNewCodeClicked;

        _qrBox = new PictureBox
        {
            Size = new Size(160, 160),
            SizeMode = PictureBoxSizeMode.Zoom,
            Location = new Point(250, 10),
            BorderStyle = BorderStyle.FixedSingle,
            BackColor = Color.White,
        };

        _pairingStatusLabel = new Label
        {
            AutoSize = true,
            Text = "等手機掃描",
            Font = new Font(Font.FontFamily, 10f),
            Location = new Point(10, 160),
        };

        pairingPanel.Controls.Add(codeCaption);
        pairingPanel.Controls.Add(_codeLabel);
        pairingPanel.Controls.Add(newCodeButton);
        pairingPanel.Controls.Add(_qrBox);
        pairingPanel.Controls.Add(_pairingStatusLabel);

        var deviceCaption = new Label
        {
            AutoSize = true,
            Dock = DockStyle.Top,
            Text = "已配對裝置",
            Padding = new Padding(8, 10, 8, 2),
            Font = new Font(Font.FontFamily, 10f, FontStyle.Bold),
        };

        _deviceList = new ListBox
        {
            Dock = DockStyle.Fill,
            Margin = new Padding(8),
            Font = new Font(Font.FontFamily, 10f),
        };

        _autoStartBox = new CheckBox
        {
            AutoSize = true,
            Text = "開機自動啟動",
            Checked = AutoStart.IsEnabled(),
            Dock = DockStyle.Top,
            Height = 34,
            Padding = new Padding(8, 6, 8, 0),
            Font = new Font(Font.FontFamily, 10f),
        };
        _autoStartBox.CheckedChanged += OnAutoStartToggled;

        var body = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            RowCount = 3,
        };
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, 240f));
        body.RowStyles.Add(new RowStyle(SizeType.Percent, 100f));
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, 34f));
        body.Controls.Add(pairingPanel, 0, 0);
        body.SetColumnSpan(pairingPanel, 2);
        body.Controls.Add(_deviceList, 0, 1);
        body.SetColumnSpan(_deviceList, 2);
        body.Controls.Add(_autoStartBox, 0, 2);
        var checkUpdateButton = new Button
        {
            Text = "檢查更新",
            AutoSize = true,
            Dock = DockStyle.Fill,
            Padding = new Padding(8, 0, 8, 0),
        };
        checkUpdateButton.Click += (_, _) => CheckForUpdates();
        body.Controls.Add(checkUpdateButton, 1, 2);

        Controls.Add(_statusLabel);
        Controls.Add(_signalingStatusLabel);
        Controls.Add(body);

        _pairing.PairingRequested += OnPairingRequested;
        _pairing.Paired += OnPaired;

        _signaling.Connected += OnSignalingConnected;
        _signaling.Disconnected += OnSignalingDisconnected;
        _signaling.PairingRequested += OnSignalingPairingRequested;
        _signaling.PairingResult += OnSignalingPairingResult;
        _signaling.Reconnecting += OnSignalingReconnecting;
        _signaling.ErrorReceived += OnSignalingError;

        // System tray: the agent keeps running when the window is closed;
        // only the tray "Exit" item actually terminates the process.
        _trayIcon = new NotifyIcon
        {
            Text = "Cod3Tool 電腦端",
            Icon = SystemIcons.Application,
            Visible = true,
        };
        var trayMenu = new ContextMenuStrip();
        var showItem = new ToolStripMenuItem("顯示主視窗");
        showItem.Click += (_, _) => ShowFromTray();
        var checkUpdateItem = new ToolStripMenuItem("檢查更新");
        checkUpdateItem.Click += (_, _) => CheckForUpdates();
        var exitItem = new ToolStripMenuItem("離開");
        exitItem.Click += (_, _) => ExitApp();
        trayMenu.Items.Add(showItem);
        trayMenu.Items.Add(checkUpdateItem);
        trayMenu.Items.Add(exitItem);
        _trayIcon.ContextMenuStrip = trayMenu;
        _trayIcon.DoubleClick += (_, _) => ShowFromTray();

        Load += OnFormLoaded;
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        // Closing the window minimizes to the tray instead of exiting.
        if (!_exiting && e.CloseReason == CloseReason.UserClosing)
        {
            e.Cancel = true;
            Hide();
            return;
        }

        if (_exiting)
        {
            _pairing.PairingRequested -= OnPairingRequested;
            _pairing.Paired -= OnPaired;
            _signaling.Connected -= OnSignalingConnected;
            _signaling.Disconnected -= OnSignalingDisconnected;
            _signaling.PairingRequested -= OnSignalingPairingRequested;
            _signaling.PairingResult -= OnSignalingPairingResult;
            _signaling.Reconnecting -= OnSignalingReconnecting;
            _signaling.ErrorReceived -= OnSignalingError;
            _ = _signaling.DisconnectAsync();
            _ssh.Stop();
            _trayIcon.Visible = false;
            _trayIcon.Dispose();
        }

        base.OnFormClosing(e);
    }

    private void ShowFromTray()
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            Show();
            WindowState = FormWindowState.Normal;
            Activate();
        });
    }

    private void ExitApp()
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            _exiting = true;
            Close();
        });
    }

    private void OnFormLoaded(object? sender, EventArgs e)
    {
        try
        {
            _ssh.Start();
            _statusLabel.Text = $"Cod3Tool 電腦端｜SSH server 執行中：127.0.0.1:{_ssh.Port}";
        }
        catch (Exception ex)
        {
            _statusLabel.Text = $"Cod3Tool 電腦端｜SSH server 啟動失敗：{ex.Message}";
        }

        _currentCode = _pairing.NewCode();
        UpdateCodeAndQr();
        RefreshDeviceList();

        _ = _signaling.ConnectAsync();
        BroadcastCurrentCode();
    }

    private void OnNewCodeClicked(object? sender, EventArgs e)
    {
        _currentCode = _pairing.NewCode();
        UpdateCodeAndQr();
        _pairingStatusLabel.Text = "等手機掃描";
        BroadcastCurrentCode();
    }

    // Push the freshly generated pairing code to the signaling server so phones
    // that are already connected can see it. No-op when not connected.
    private void BroadcastCurrentCode()
    {
        if (_currentCode is null) return;
        if (_signaling.IsConnected)
        {
            _ = _signaling.SendPairingCodeAsync(_currentCode);
        }
    }

    // Pairing events may fire off the UI thread; marshal everything back.
    private void OnPairingRequested(string phoneName, string phoneDeviceId)
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            _pairingStatusLabel.Text = "等電腦這邊按允許";
            var result = MessageBox.Show(
                this,
                $"有一支手機想配對：{phoneName}\n\n要允許這支手機配對嗎？",
                "Cod3Tool 配對請求",
                MessageBoxButtons.YesNo,
                MessageBoxIcon.Question);
            if (result == DialogResult.Yes)
            {
                _pairing.Approve();
            }
            else
            {
                _pairing.Reject();
                _pairingStatusLabel.Text = "已拒絕配對";
            }
        });
    }

    private void OnPaired(string phoneDeviceId, string phoneName, string hostPublicKey)
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            _pairingStatusLabel.Text = $"已配對：{phoneName}";
            RefreshDeviceList();
        });
    }

    private void OnAutoStartToggled(object? sender, EventArgs e)
    {
        if (_autoStartBox.Checked)
            AutoStart.Enable();
        else
            AutoStart.Disable();
    }

    /// <summary>Latest release download page, opened by the 檢查更新 entry
    /// (DECISIONS.md §18). The agent has no built-in update mechanism; the
    /// user downloads the newest build from GitHub Releases.</summary>
    private const string ReleasesUrl = "https://github.com/2Butt9r/Cod3Tool/releases";

    private void CheckForUpdates()
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            try
            {
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(ReleasesUrl) { UseShellExecute = true });
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, $"無法開啟下載頁面：{ex.Message}", "Cod3Tool",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        });
    }

    // ---- Signaling client events (marshalled back to the UI thread) ----

    private void OnSignalingConnected(string _serverUrl)
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            _lastSignalingError = null;
            _signalingStatusLabel.Text = "信令：已連線";
            _signalingStatusLabel.ForeColor = Color.Green;
            // 連上後才知道伺服器憑證指紋，QR 要重畫帶 fp=（§19）。
            UpdateCodeAndQr();
            BroadcastCurrentCode();
        });
    }

    private void OnSignalingDisconnected(string _reason)
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            _signalingStatusLabel.Text = "信令：離線";
            _signalingStatusLabel.ForeColor = Color.Gray;
        });
    }

    private void OnSignalingPairingRequested(string code, string phoneId, int phoneProtocolVersion)
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            // Version check (DECISIONS.md §18): incompatible phone version →
            // auto-reject with the plain-Chinese reason (forwarded to the
            // phone) and show the same copy locally.
            string? incompatible = ProtocolVersion.IncompatibilityMessage(phoneProtocolVersion);
            if (incompatible is not null)
            {
                _ = _signaling.SendPairingDecisionAsync(code, phoneId, false, reason: incompatible);
                _pairingStatusLabel.Text = $"已拒絕：{incompatible}";
                MessageBox.Show(this, incompatible, "Cod3Tool 配對", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            _pairingStatusLabel.Text = "等電腦這邊按允許";
            var result = MessageBox.Show(
                this,
                $"有一支手機想配對（配對碼 {code}）\n\n要允許這支手機配對嗎？",
                "Cod3Tool 配對請求",
                MessageBoxButtons.YesNo,
                MessageBoxIcon.Question);
            bool approved = result == DialogResult.Yes;
            _ = _signaling.SendPairingDecisionAsync(code, phoneId, approved);
            if (!approved)
            {
                _pairingStatusLabel.Text = "已拒絕配對";
            }
        });
    }

    private void OnSignalingReconnecting()
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            // Keep the last failure reason visible so the user sees why the
            // relay is unreachable, not just "reconnecting".
            _signalingStatusLabel.Text = _lastSignalingError is null
                ? "信令：重新連線中…"
                : $"信令：重新連線中…（{_lastSignalingError}）";
            _signalingStatusLabel.ForeColor = Color.Orange;
        });
    }

    private void OnSignalingPairingResult(string _code, string phoneId, string action, string token)
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            if (action == "approved" && !string.IsNullOrEmpty(token))
            {
                // Persist the backend-issued token so one-click connect works later.
                _pairing.BindToken(phoneId, token);
                _pairingStatusLabel.Text = $"已配對：{phoneId}";
                RefreshDeviceList();
            }
        });
    }

    private void OnSignalingError(string message)
    {
        if (IsDisposed) return;
        BeginInvoke(() =>
        {
            _lastSignalingError = message;
            _signalingStatusLabel.Text = $"信令：{message}";
            _signalingStatusLabel.ForeColor = Color.Red;
        });
    }

    /// <summary>
    /// Returns a stable per-machine device id: the machine name plus a GUID that is
    /// generated once and persisted in %LOCALAPPDATA%\Cod3Tool\agent-id.txt.
    /// </summary>
    private static string GetOrCreateDeviceId()
    {
        try
        {
            var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Cod3Tool");
            Directory.CreateDirectory(dir);
            var file = Path.Combine(dir, "agent-id.txt");
            if (File.Exists(file))
            {
                var existing = File.ReadAllText(file).Trim();
                if (existing.Length > 0) return existing;
            }
            var id = Environment.MachineName + "-" + Guid.NewGuid().ToString("N");
            File.WriteAllText(file, id);
            return id;
        }
        catch
        {
            return Environment.MachineName + "-" + Guid.NewGuid().ToString("N");
        }
    }

    private void UpdateCodeAndQr()
    {
        if (_currentCode is null) return;
        _codeLabel.Text = _currentCode;

        string payload = $"cod3tool://pair?code={_currentCode}&host={Uri.EscapeDataString(_pairing.HostPublicKey)}";
        // QR 指紋 pinning（DECISIONS §19）：手機只認這張憑證。
        if (!string.IsNullOrEmpty(_signaling.ServerCertFingerprint))
            payload += $"&fp={_signaling.ServerCertFingerprint}";
        try
        {
            using var generator = new QRCodeGenerator();
            using var data = generator.CreateQrCode(payload, QRCodeGenerator.ECCLevel.L);
            using var png = new PngByteQRCode(data);
            byte[] bytes = png.GetGraphic(5);
            using var stream = new MemoryStream(bytes);
            _qrBox.Image?.Dispose();
            _qrBox.Image = new Bitmap(stream);
        }
        catch
        {
            _qrBox.Image?.Dispose();
            _qrBox.Image = null;
        }
    }

    private void RefreshDeviceList()
    {
        _deviceList.BeginUpdate();
        _deviceList.Items.Clear();
        foreach (var device in _pairing.Devices)
        {
            _deviceList.Items.Add($"{device.Name}（已配對，上線狀態依中繼顯示）");
        }
        _deviceList.EndUpdate();
    }
}
