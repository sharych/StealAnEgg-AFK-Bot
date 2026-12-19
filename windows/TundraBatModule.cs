using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Media;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

// Completely isolated Tundra AFK (F9) & Bat Switch Only (F10) module.
// Does not share state, capture bitmaps, input helpers, or settings with Fishing/Treadmill.
public sealed class TundraBatModule : IDisposable
{
    [DllImport("user32.dll")]
    private static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, int dwExtraInfo);

    [DllImport("user32.dll")]
    private static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, int dwExtraInfo);

    [DllImport("user32.dll")]
    private static extern uint MapVirtualKey(uint uCode, uint uMapType);

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int vKey);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    private const uint MOUSEEVENTF_MOVE      = 0x0001;
    private const uint MOUSEEVENTF_LEFTDOWN  = 0x0002;
    private const uint MOUSEEVENTF_LEFTUP    = 0x0004;
    private const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
    private const uint MOUSEEVENTF_RIGHTUP   = 0x0010;
    private const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    private const uint KEYEVENTF_KEYUP       = 0x0002;
    private const int  VK_LBUTTON            = 0x01;

    private enum ModuleMode
    {
        Idle,
        Tundra,
        BatSwitchOnly
    }

    private struct TundraSettings
    {
        public bool ScanEnabled;
        public int ScanMode; // 0 = Auto (HP Red + Vibrant), 1 = HP Red Only, 2 = Custom Color
        public int CustomR;
        public int CustomG;
        public int CustomB;
        public int ColorTol;
        public bool BatCycleEnabled;
        public string BatSlots;
        public int BatSwingsPerSlot;
        public int BatSwingDelayMs;
        public int BatSwitchDelayMs;
        public bool BatOnlyAutoClick;
        public bool PatrolEnabled;
        public int IdleSec;
        public int MoveHoldMs;
        public bool JumpEnabled;
    }

    private readonly Form hostForm;
    private readonly Action<string> log;
    private readonly Func<bool> isHostRunning;
    private readonly Action<bool> setHostButtonsEnabled;

    // Isolated UI Controls (Tab 4 only)
    private Button btnToggleTundra;
    private Button btnToggleBatSwitch;
    private Label lblTundraCount;
    private Label lblTundraStatus;
    private Label lblTundraRadar;
    private CheckBox chkTundraScan;
    private ComboBox cmbTundraScanMode;
    private Button btnPickCreatureColor;
    private Panel pnlColorSwatch;
    private Label lblPickedColor;
    private NumericUpDown numTundraColorTol;
    private Button btnTestCreatureScan;
    private CheckBox chkBatCycle;
    private TextBox txtBatSlots;
    private CheckBox chkBatOnlyAutoClick;
    private NumericUpDown numBatSwings;
    private NumericUpDown numBatSwingMs;
    private NumericUpDown numBatSwitchMs;
    private CheckBox chkTundraPatrol;
    private NumericUpDown numTundraIdleSec;
    private NumericUpDown numTundraMoveMs;
    private CheckBox chkTundraJump;

    // Isolated State
    private readonly object stateLock = new object();
    private ModuleMode _activeMode = ModuleMode.Idle;
    private long _runGeneration = 0;
    private Thread workerThread = null;

    private readonly object settingsLock = new object();
    private TundraSettings cachedSettings;
    private bool isLoadingSettings = false;

    private readonly object randLock = new object();
    private readonly Random rand = new Random();

    private readonly object scanLock = new object();
    private Bitmap scanBmp = new Bitmap(640, 360, PixelFormat.Format24bppRgb);
    private Graphics scanGraphics;

    private int customColorR = 220;
    private int customColorG = 55;
    private int customColorB = 55;
    private int tundraCycles = 0;
    private int manualBatSwitches = 0;
    private bool disposed = false;

    public TundraBatModule(
        Form hostForm,
        Action<string> log,
        Func<bool> isHostRunning,
        Action<bool> setHostButtonsEnabled)
    {
        this.hostForm = hostForm;
        this.log = log;
        this.isHostRunning = isHostRunning;
        this.setHostButtonsEnabled = setHostButtonsEnabled;
        this.scanGraphics = Graphics.FromImage(this.scanBmp);
        this.cachedSettings = GetDefaultSettings();
    }

    public bool IsRunning
    {
        get
        {
            lock (stateLock)
            {
                return _activeMode != ModuleMode.Idle;
            }
        }
    }

    private static TundraSettings GetDefaultSettings()
    {
        TundraSettings s = new TundraSettings();
        s.ScanEnabled = true;
        s.ScanMode = 0;
        s.CustomR = 220;
        s.CustomG = 55;
        s.CustomB = 55;
        s.ColorTol = 40;
        s.BatCycleEnabled = true;
        s.BatSlots = "1,3,4,5";
        s.BatSwingsPerSlot = 1;
        s.BatSwingDelayMs = 160;
        s.BatSwitchDelayMs = 85;
        s.BatOnlyAutoClick = false;
        s.PatrolEnabled = true;
        s.IdleSec = 30;
        s.MoveHoldMs = 450;
        s.JumpEnabled = false;
        return s;
    }

    public void BuildTab(TabPage tab)
    {
        tab.BackColor = Color.FromArgb(30, 30, 46);

        // Header row inside Tab 4 (leaves Fishing/Treadmill header untouched)
        btnToggleTundra = new Button();
        btnToggleTundra.Text = "START TUNDRA (F9)";
        btnToggleTundra.Location = new Point(14, 10);
        btnToggleTundra.Size = new Size(185, 34);
        btnToggleTundra.BackColor = Color.FromArgb(250, 179, 135);
        btnToggleTundra.ForeColor = Color.FromArgb(17, 17, 27);
        btnToggleTundra.FlatStyle = FlatStyle.Flat;
        btnToggleTundra.FlatAppearance.BorderSize = 0;
        btnToggleTundra.Font = new Font("Segoe UI", 9.5f, FontStyle.Bold);
        btnToggleTundra.Cursor = Cursors.Hand;
        btnToggleTundra.Click += delegate { ToggleTundra(); };
        tab.Controls.Add(btnToggleTundra);

        btnToggleBatSwitch = new Button();
        btnToggleBatSwitch.Text = "BAT SWITCH ONLY (F10)";
        btnToggleBatSwitch.Location = new Point(208, 10);
        btnToggleBatSwitch.Size = new Size(185, 34);
        btnToggleBatSwitch.BackColor = Color.FromArgb(203, 166, 247);
        btnToggleBatSwitch.ForeColor = Color.FromArgb(17, 17, 27);
        btnToggleBatSwitch.FlatStyle = FlatStyle.Flat;
        btnToggleBatSwitch.FlatAppearance.BorderSize = 0;
        btnToggleBatSwitch.Font = new Font("Segoe UI", 9.25f, FontStyle.Bold);
        btnToggleBatSwitch.Cursor = Cursors.Hand;
        btnToggleBatSwitch.Click += delegate { ToggleBatSwitch(); };
        tab.Controls.Add(btnToggleBatSwitch);

        lblTundraCount = new Label();
        lblTundraCount.Text = "Cycles / Switches: 0";
        lblTundraCount.Font = new Font("Segoe UI", 9.5f, FontStyle.Bold);
        lblTundraCount.ForeColor = Color.FromArgb(137, 220, 235);
        lblTundraCount.Location = new Point(404, 18);
        lblTundraCount.AutoSize = true;
        tab.Controls.Add(lblTundraCount);

        lblTundraStatus = new Label();
        lblTundraStatus.Text = "Tundra Status: IDLE (F9 = Tundra AFK | F10 = Bat Switch Only)";
        lblTundraStatus.Font = new Font("Segoe UI", 9f, FontStyle.Bold);
        lblTundraStatus.ForeColor = Color.FromArgb(249, 226, 175);
        lblTundraStatus.Location = new Point(14, 49);
        lblTundraStatus.Size = new Size(595, 19);
        tab.Controls.Add(lblTundraStatus);

        lblTundraRadar = new Label();
        lblTundraRadar.Text = "Creature Radar: Ready";
        lblTundraRadar.Font = new Font("Segoe UI", 8.75f, FontStyle.Bold);
        lblTundraRadar.ForeColor = Color.FromArgb(148, 226, 213);
        lblTundraRadar.Location = new Point(14, 70);
        lblTundraRadar.Size = new Size(595, 18);
        tab.Controls.Add(lblTundraRadar);

        chkTundraScan = new CheckBox();
        chkTundraScan.Text = "Enable Screen Scan to Steer & Walk Toward Creatures (F9 Tundra Mode)";
        chkTundraScan.Checked = true;
        chkTundraScan.Location = new Point(14, 94);
        chkTundraScan.AutoSize = true;
        tab.Controls.Add(chkTundraScan);

        AddLabel(tab, "Scan Mode:", 14, 123);
        cmbTundraScanMode = new ComboBox();
        cmbTundraScanMode.DropDownStyle = ComboBoxStyle.DropDownList;
        cmbTundraScanMode.Location = new Point(92, 120);
        cmbTundraScanMode.Size = new Size(205, 24);
        cmbTundraScanMode.BackColor = Color.FromArgb(49, 50, 68);
        cmbTundraScanMode.ForeColor = Color.White;
        cmbTundraScanMode.Items.Add("Auto (HP Red + Vibrant Mob)");
        cmbTundraScanMode.Items.Add("Health Bar Red Only");
        cmbTundraScanMode.Items.Add("Custom Color (Eyedropper)");
        cmbTundraScanMode.SelectedIndex = 0;
        tab.Controls.Add(cmbTundraScanMode);

        btnPickCreatureColor = new Button();
        btnPickCreatureColor.Text = "Pick Color (3s)";
        btnPickCreatureColor.Location = new Point(305, 119);
        btnPickCreatureColor.Size = new Size(115, 26);
        btnPickCreatureColor.BackColor = Color.FromArgb(49, 50, 68);
        btnPickCreatureColor.ForeColor = Color.White;
        btnPickCreatureColor.FlatStyle = FlatStyle.Flat;
        btnPickCreatureColor.Click += delegate { PickCreatureColor(); };
        tab.Controls.Add(btnPickCreatureColor);

        pnlColorSwatch = new Panel();
        pnlColorSwatch.Location = new Point(428, 120);
        pnlColorSwatch.Size = new Size(22, 22);
        pnlColorSwatch.BorderStyle = BorderStyle.FixedSingle;
        pnlColorSwatch.BackColor = Color.FromArgb(customColorR, customColorG, customColorB);
        tab.Controls.Add(pnlColorSwatch);

        lblPickedColor = new Label();
        lblPickedColor.Location = new Point(456, 123);
        lblPickedColor.AutoSize = true;
        lblPickedColor.Text = string.Format("({0},{1},{2})", customColorR, customColorG, customColorB);
        tab.Controls.Add(lblPickedColor);

        AddLabel(tab, "Tolerance:", 14, 153);
        numTundraColorTol = CreateNum(tab, 86, 150, 60, 10, 120, 40);

        btnTestCreatureScan = new Button();
        btnTestCreatureScan.Text = "Test Creature Scan Now";
        btnTestCreatureScan.Location = new Point(160, 149);
        btnTestCreatureScan.Size = new Size(175, 26);
        btnTestCreatureScan.BackColor = Color.FromArgb(137, 220, 235);
        btnTestCreatureScan.ForeColor = Color.FromArgb(17, 17, 27);
        btnTestCreatureScan.FlatStyle = FlatStyle.Flat;
        btnTestCreatureScan.Font = new Font("Segoe UI", 8.75f, FontStyle.Bold);
        btnTestCreatureScan.Click += delegate { TestCreatureScanNow(); };
        tab.Controls.Add(btnTestCreatureScan);

        chkTundraJump = new CheckBox();
        chkTundraJump.Text = "Jump (Space) on idle patrol";
        chkTundraJump.Checked = false;
        chkTundraJump.Location = new Point(348, 152);
        chkTundraJump.AutoSize = true;
        tab.Controls.Add(chkTundraJump);

        chkBatCycle = new CheckBox();
        chkBatCycle.Text = "Switch Bat Slots on Swing:";
        chkBatCycle.Checked = true;
        chkBatCycle.Location = new Point(14, 184);
        chkBatCycle.AutoSize = true;
        tab.Controls.Add(chkBatCycle);

        txtBatSlots = new TextBox();
        txtBatSlots.Text = "1,3,4,5";
        txtBatSlots.Location = new Point(204, 182);
        txtBatSlots.Size = new Size(98, 24);
        txtBatSlots.BackColor = Color.FromArgb(49, 50, 68);
        txtBatSlots.ForeColor = Color.White;
        tab.Controls.Add(txtBatSlots);

        chkBatOnlyAutoClick = new CheckBox();
        chkBatOnlyAutoClick.Text = "Auto-Click in F10 (OFF = manual clicks)";
        chkBatOnlyAutoClick.Checked = false;
        chkBatOnlyAutoClick.Location = new Point(312, 184);
        chkBatOnlyAutoClick.AutoSize = true;
        tab.Controls.Add(chkBatOnlyAutoClick);

        AddLabel(tab, "Swings/Bat:", 14, 215);
        numBatSwings = CreateNum(tab, 92, 212, 55, 1, 20, 1);
        AddLabel(tab, "Swing ms:", 160, 215);
        numBatSwingMs = CreateNum(tab, 226, 212, 62, 50, 2000, 160);
        AddLabel(tab, "Switch ms:", 302, 215);
        numBatSwitchMs = CreateNum(tab, 372, 212, 62, 35, 1000, 85);

        chkTundraPatrol = new CheckBox();
        chkTundraPatrol.Text = "Move W/S if Idle For:";
        chkTundraPatrol.Checked = true;
        chkTundraPatrol.Location = new Point(14, 244);
        chkTundraPatrol.AutoSize = true;
        tab.Controls.Add(chkTundraPatrol);

        numTundraIdleSec = CreateNum(tab, 168, 242, 58, 5, 180, 30);
        AddLabel(tab, "sec", 232, 245);
        AddLabel(tab, "Move ms:", 268, 245);
        numTundraMoveMs = CreateNum(tab, 332, 242, 65, 100, 2500, 450);

        Label lblTundraNote = new Label();
        lblTundraNote.Text = "TUNDRA (F9): Scans creatures, steers & walks, switches bats on swing, steps W/S if idle.\nBAT SWITCH (F10): Manual fight assist — every Left-Click swaps to your next bat slot (zero auto-walk).";
        lblTundraNote.ForeColor = Color.FromArgb(148, 226, 213);
        lblTundraNote.Location = new Point(14, 274);
        lblTundraNote.Size = new Size(595, 48);
        tab.Controls.Add(lblTundraNote);

        LoadSettingsFromDisk();
        HookSettingsEvents();
        SyncSettingsFromUI(false);
    }

    public void SetHostBusy(bool hostBusy)
    {
        InvokeAction(delegate {
            if (btnToggleTundra == null || btnToggleBatSwitch == null) return;
            if (!IsRunning)
            {
                btnToggleTundra.Enabled = !hostBusy;
                btnToggleBatSwitch.Enabled = !hostBusy;
            }
        });
    }

    public void ToggleTundra()
    {
        if (IsRunning)
        {
            Stop();
            return;
        }
        if (isHostRunning())
        {
            log("Stop Fishing/Treadmill first before starting Tundra AFK (F9).");
            return;
        }
        StartMode(ModuleMode.Tundra);
    }

    public void ToggleBatSwitch()
    {
        if (IsRunning)
        {
            Stop();
            return;
        }
        if (isHostRunning())
        {
            log("Stop Fishing/Treadmill first before starting Bat Switch Only (F10).");
            return;
        }
        StartMode(ModuleMode.BatSwitchOnly);
    }

    private void StartMode(ModuleMode mode)
    {
        SyncSettingsFromUI(true);
        long runId = 0;
        lock (stateLock)
        {
            if (_activeMode != ModuleMode.Idle) return;
            _activeMode = mode;
            _runGeneration++;
            runId = _runGeneration;
        }

        setHostButtonsEnabled(false);
        InvokeAction(delegate {
            if (mode == ModuleMode.Tundra)
            {
                btnToggleTundra.Text = "STOP TUNDRA (F9)";
                btnToggleTundra.BackColor = Color.FromArgb(243, 139, 168);
                btnToggleBatSwitch.Enabled = false;
                lblTundraCount.Text = string.Format("Tundra Cycles: {0}", tundraCycles);
                lblTundraStatus.Text = "Tundra Status: RUNNING (Press F9 to Stop)";
                lblTundraStatus.ForeColor = Color.FromArgb(166, 227, 161);
            }
            else
            {
                btnToggleBatSwitch.Text = "STOP BAT SWITCH (F10)";
                btnToggleBatSwitch.BackColor = Color.FromArgb(243, 139, 168);
                btnToggleTundra.Enabled = false;
                lblTundraCount.Text = string.Format("Bat Switches: {0}", manualBatSwitches);
                lblTundraStatus.Text = "Tundra Status: BAT SWITCH ONLY ACTIVE (Press F10 to Stop)";
                lblTundraStatus.ForeColor = Color.FromArgb(203, 166, 247);
            }
        });

        if (mode == ModuleMode.Tundra)
        {
            log("Tundra AFK (F9) STARTED! Auto-scanning & switching bats on swing...");
            workerThread = new Thread(delegate() { TundraBotLoop(runId); });
        }
        else
        {
            log("Bat Switch Only (F10) STARTED! Left-Click in Roblox to auto-cycle bats.");
            workerThread = new Thread(delegate() { BatSwitchOnlyLoop(runId); });
        }
        SystemSounds.Asterisk.Play();
        workerThread.IsBackground = true;
        workerThread.Start();
    }

    public void Stop()
    {
        bool wasRunning = false;
        lock (stateLock)
        {
            if (_activeMode != ModuleMode.Idle)
            {
                wasRunning = true;
                _activeMode = ModuleMode.Idle;
                _runGeneration++;
            }
        }
        if (!wasRunning) return;

        InvokeAction(delegate {
            if (btnToggleTundra != null)
            {
                btnToggleTundra.Text = "START TUNDRA (F9)";
                btnToggleTundra.BackColor = Color.FromArgb(250, 179, 135);
                btnToggleTundra.Enabled = true;
            }
            if (btnToggleBatSwitch != null)
            {
                btnToggleBatSwitch.Text = "BAT SWITCH ONLY (F10)";
                btnToggleBatSwitch.BackColor = Color.FromArgb(203, 166, 247);
                btnToggleBatSwitch.Enabled = true;
            }
            if (lblTundraStatus != null)
            {
                lblTundraStatus.Text = "Tundra Status: STOPPED (F9 = Tundra AFK | F10 = Bat Switch Only)";
                lblTundraStatus.ForeColor = Color.FromArgb(249, 226, 175);
            }
            if (lblTundraRadar != null)
            {
                lblTundraRadar.Text = "Creature Radar: Ready";
                lblTundraRadar.ForeColor = Color.FromArgb(148, 226, 213);
            }
        });
        setHostButtonsEnabled(true);
        log("Tundra / Bat Switch STOPPED.");
        SystemSounds.Exclamation.Play();
    }

    // ================= Isolated Settings Persistence =================
    private static string GetSettingsFilePath()
    {
        string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        return Path.Combine(Path.Combine(appData, "StealAnEgg_AFK_Bot"), "tundra_settings.cfg");
    }

    private void HookSettingsEvents()
    {
        EventHandler onChanged = delegate {
            if (!isLoadingSettings) SyncSettingsFromUI(true);
        };
        chkTundraScan.CheckedChanged += onChanged;
        cmbTundraScanMode.SelectedIndexChanged += onChanged;
        numTundraColorTol.ValueChanged += onChanged;
        chkBatCycle.CheckedChanged += onChanged;
        txtBatSlots.TextChanged += onChanged;
        chkBatOnlyAutoClick.CheckedChanged += onChanged;
        numBatSwings.ValueChanged += onChanged;
        numBatSwingMs.ValueChanged += onChanged;
        numBatSwitchMs.ValueChanged += onChanged;
        chkTundraPatrol.CheckedChanged += onChanged;
        numTundraIdleSec.ValueChanged += onChanged;
        numTundraMoveMs.ValueChanged += onChanged;
        chkTundraJump.CheckedChanged += onChanged;
    }

    private TundraSettings ReadSettingsFromUI()
    {
        TundraSettings s = GetDefaultSettings();
        s.ScanEnabled = chkTundraScan.Checked;
        s.ScanMode = cmbTundraScanMode.SelectedIndex >= 0 ? cmbTundraScanMode.SelectedIndex : 0;
        s.CustomR = customColorR;
        s.CustomG = customColorG;
        s.CustomB = customColorB;
        s.ColorTol = (int)numTundraColorTol.Value;
        s.BatCycleEnabled = chkBatCycle.Checked;
        s.BatSlots = string.IsNullOrEmpty(txtBatSlots.Text) ? "1,3,4,5" : txtBatSlots.Text.Trim();
        s.BatSwingsPerSlot = (int)numBatSwings.Value;
        s.BatSwingDelayMs = (int)numBatSwingMs.Value;
        s.BatSwitchDelayMs = (int)numBatSwitchMs.Value;
        s.BatOnlyAutoClick = chkBatOnlyAutoClick.Checked;
        s.PatrolEnabled = chkTundraPatrol.Checked;
        s.IdleSec = (int)numTundraIdleSec.Value;
        s.MoveHoldMs = (int)numTundraMoveMs.Value;
        s.JumpEnabled = chkTundraJump.Checked;
        return s;
    }

    private TundraSettings GetCurrentSettings()
    {
        lock (settingsLock)
        {
            return cachedSettings;
        }
    }

    private void SyncSettingsFromUI(bool save)
    {
        TundraSettings snap = ReadSettingsFromUI();
        lock (settingsLock)
        {
            cachedSettings = snap;
        }
        if (save)
        {
            SaveSettingsToDisk(snap);
        }
    }

    private void SaveSettingsToDisk(TundraSettings s)
    {
        try
        {
            string path = GetSettingsFilePath();
            string dir = Path.GetDirectoryName(path);
            if (!Directory.Exists(dir)) Directory.CreateDirectory(dir);
            string[] lines = new string[] {
                "scanEnabled=" + (s.ScanEnabled ? "1" : "0"),
                "scanMode=" + s.ScanMode.ToString(CultureInfo.InvariantCulture),
                "customR=" + s.CustomR.ToString(CultureInfo.InvariantCulture),
                "customG=" + s.CustomG.ToString(CultureInfo.InvariantCulture),
                "customB=" + s.CustomB.ToString(CultureInfo.InvariantCulture),
                "colorTol=" + s.ColorTol.ToString(CultureInfo.InvariantCulture),
                "batCycle=" + (s.BatCycleEnabled ? "1" : "0"),
                "batSlots=" + s.BatSlots,
                "batSwings=" + s.BatSwingsPerSlot.ToString(CultureInfo.InvariantCulture),
                "batSwingMs=" + s.BatSwingDelayMs.ToString(CultureInfo.InvariantCulture),
                "batSwitchMs=" + s.BatSwitchDelayMs.ToString(CultureInfo.InvariantCulture),
                "batOnlyAutoClick=" + (s.BatOnlyAutoClick ? "1" : "0"),
                "patrolEnabled=" + (s.PatrolEnabled ? "1" : "0"),
                "idleSec=" + s.IdleSec.ToString(CultureInfo.InvariantCulture),
                "moveHoldMs=" + s.MoveHoldMs.ToString(CultureInfo.InvariantCulture),
                "jumpEnabled=" + (s.JumpEnabled ? "1" : "0")
            };
            File.WriteAllLines(path, lines);
        }
        catch { }
    }

    private void LoadSettingsFromDisk()
    {
        string path = GetSettingsFilePath();
        if (!File.Exists(path)) return;
        isLoadingSettings = true;
        try
        {
            string[] lines = File.ReadAllLines(path);
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i];
                int eq = line.IndexOf('=');
                if (eq <= 0) continue;
                string key = line.Substring(0, eq).Trim();
                string val = line.Substring(eq + 1).Trim();
                int iv;
                if (key == "scanEnabled") chkTundraScan.Checked = (val == "1");
                else if (key == "scanMode" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv))
                {
                    if (iv >= 0 && iv < cmbTundraScanMode.Items.Count) cmbTundraScanMode.SelectedIndex = iv;
                }
                else if (key == "customR" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv)) customColorR = Clamp(iv, 0, 255);
                else if (key == "customG" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv)) customColorG = Clamp(iv, 0, 255);
                else if (key == "customB" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv)) customColorB = Clamp(iv, 0, 255);
                else if (key == "colorTol" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv)) SetNumClamped(numTundraColorTol, iv);
                else if (key == "batCycle") chkBatCycle.Checked = (val == "1");
                else if (key == "batSlots" && val.Length > 0) txtBatSlots.Text = val;
                else if (key == "batSwings" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv)) SetNumClamped(numBatSwings, iv);
                else if (key == "batSwingMs" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv)) SetNumClamped(numBatSwingMs, iv);
                else if (key == "batSwitchMs" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv)) SetNumClamped(numBatSwitchMs, iv);
                else if (key == "batOnlyAutoClick") chkBatOnlyAutoClick.Checked = (val == "1");
                else if (key == "patrolEnabled") chkTundraPatrol.Checked = (val == "1");
                else if (key == "idleSec" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv)) SetNumClamped(numTundraIdleSec, iv);
                else if (key == "moveHoldMs" && int.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv)) SetNumClamped(numTundraMoveMs, iv);
                else if (key == "jumpEnabled") chkTundraJump.Checked = (val == "1");
            }
            UpdateCustomColorUI();
        }
        catch { }
        finally
        {
            isLoadingSettings = false;
        }
    }

    // ================= Eyedropper & Test Scan =================
    private void PickCreatureColor()
    {
        log("Hover mouse directly over a Tundra creature in Roblox! Sampling color in 3 seconds...");
        System.Windows.Forms.Timer cdTimer = new System.Windows.Forms.Timer();
        cdTimer.Interval = 3000;
        cdTimer.Tick += delegate {
            cdTimer.Stop();
            cdTimer.Dispose();
            Point cur = Cursor.Position;
            try
            {
                using (Bitmap bmp = new Bitmap(5, 5, PixelFormat.Format24bppRgb))
                {
                    using (Graphics g = Graphics.FromImage(bmp))
                    {
                        g.CopyFromScreen(cur.X - 2, cur.Y - 2, 0, 0, new Size(5, 5), CopyPixelOperation.SourceCopy);
                    }
                    int sumR = 0, sumG = 0, sumB = 0;
                    for (int py = 0; py < 5; py++)
                    {
                        for (int px = 0; px < 5; px++)
                        {
                            Color c = bmp.GetPixel(px, py);
                            sumR += c.R;
                            sumG += c.G;
                            sumB += c.B;
                        }
                    }
                    customColorR = sumR / 25;
                    customColorG = sumG / 25;
                    customColorB = sumB / 25;
                }
                UpdateCustomColorUI();
                cmbTundraScanMode.SelectedIndex = 2;
                SyncSettingsFromUI(true);
                SystemSounds.Beep.Play();
                log(string.Format("Picked Creature Color at ({0},{1}): RGB({2}, {3}, {4}) [Mode -> Custom Color]",
                    cur.X, cur.Y, customColorR, customColorG, customColorB));
            }
            catch (Exception ex)
            {
                log("Color sample error: " + ex.Message);
            }
        };
        cdTimer.Start();
    }

    private void UpdateCustomColorUI()
    {
        pnlColorSwatch.BackColor = Color.FromArgb(
            Clamp(customColorR, 0, 255),
            Clamp(customColorG, 0, 255),
            Clamp(customColorB, 0, 255));
        lblPickedColor.Text = string.Format("({0},{1},{2})", customColorR, customColorG, customColorB);
    }

    private void TestCreatureScanNow()
    {
        SyncSettingsFromUI(true);
        TundraSettings s = GetCurrentSettings();
        int tx, ty, clusterPx;
        bool found = ScanForCreatureCluster(s, out tx, out ty, out clusterPx);
        string modeName = (cmbTundraScanMode.SelectedItem != null) ? cmbTundraScanMode.SelectedItem.ToString() : "Auto";
        string msg = found
            ? string.Format("Creature Cluster FOUND!\nMode: {0}\nCenter: X={1}, Y={2}\nCluster Density: {3} px", modeName, tx, ty, clusterPx)
            : string.Format("No creature cluster detected right now.\nMode: {0}\nTip: Use 'Pick Color (3s)' directly on a monster if Auto mode ignores its colors.", modeName);
        log(msg.Replace("\n", " | "));
        MessageBox.Show(msg, "Creature Scan Test", MessageBoxButtons.OK, found ? MessageBoxIcon.Information : MessageBoxIcon.Warning);
    }

    // ================= Isolated Creature Cluster Scanner =================
    private bool ScanForCreatureCluster(TundraSettings settings, out int targetScreenX, out int targetScreenY, out int clusterPx)
    {
        targetScreenX = 0;
        targetScreenY = 0;
        clusterPx = 0;

        lock (scanLock)
        {
            try
            {
                if (scanBmp == null || scanGraphics == null) return false;
                Rectangle screen = Screen.PrimaryScreen.Bounds;
                int minX = (int)(screen.Width * 0.10);
                int maxX = (int)(screen.Width * 0.90);
                int minY = (int)(screen.Height * 0.16);
                int maxY = (int)(screen.Height * 0.78);

                int width = maxX - minX;
                int height = maxY - minY;
                if (width <= 0 || height <= 0) return false;

                if (scanBmp.Width != width || scanBmp.Height != height)
                {
                    scanGraphics.Dispose();
                    scanBmp.Dispose();
                    scanBmp = new Bitmap(width, height, PixelFormat.Format24bppRgb);
                    scanGraphics = Graphics.FromImage(scanBmp);
                }

                scanGraphics.CopyFromScreen(minX, minY, 0, 0, new Size(width, height), CopyPixelOperation.SourceCopy);

                BitmapData data = scanBmp.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
                int bytes = Math.Abs(data.Stride) * height;
                byte[] rgbValues = new byte[bytes];
                Marshal.Copy(data.Scan0, rgbValues, 0, bytes);
                scanBmp.UnlockBits(data);

                const int cellSize = 32;
                int cols = Math.Max(1, (width + cellSize - 1) / cellSize);
                int rows = Math.Max(1, (height + cellSize - 1) / cellSize);
                int[] cellCounts = new int[cols * rows];
                long[] cellSumX = new long[cols * rows];
                long[] cellSumY = new long[cols * rows];

                int mode = settings.ScanMode;
                int tol = settings.ColorTol;
                int tR = settings.CustomR;
                int tG = settings.CustomG;
                int tB = settings.CustomB;

                int stride = data.Stride;
                for (int y = 0; y < height; y += 4)
                {
                    int rowIdx = y * stride;
                    int cy = y / cellSize;
                    for (int x = 0; x < width; x += 4)
                    {
                        int idx = rowIdx + (x * 3);
                        int b = rgbValues[idx];
                        int g = rgbValues[idx + 1];
                        int r = rgbValues[idx + 2];

                        bool match = false;
                        if (mode == 2)
                        {
                            if (Math.Abs(r - tR) <= tol && Math.Abs(g - tG) <= tol && Math.Abs(b - tB) <= tol)
                            {
                                match = true;
                            }
                        }
                        else if (mode == 1)
                        {
                            if (r > 195 && g < 90 && b < 90 && (r - Math.Max(g, b)) > 105)
                            {
                                match = true;
                            }
                        }
                        else
                        {
                            if (r > 195 && g < 85 && b < 85 && (r - Math.Max(g, b)) > 105)
                            {
                                match = true;
                            }
                            else
                            {
                                int maxC = Math.Max(r, Math.Max(g, b));
                                int minC = Math.Min(r, Math.Min(g, b));
                                int sat = maxC - minC;
                                bool isPaleSky = (r > 145 && g > 180 && b > 215);
                                if (sat >= 90 && maxC >= 110 && !isPaleSky)
                                {
                                    match = true;
                                }
                            }
                        }

                        if (match)
                        {
                            int cx = x / cellSize;
                            int cellIdx = cy * cols + cx;
                            cellCounts[cellIdx]++;
                            cellSumX[cellIdx] += x;
                            cellSumY[cellIdx] += y;
                        }
                    }
                }

                int bestScore = 0;
                int bestCx = -1;
                int bestCy = -1;
                for (int cy = 0; cy < rows; cy++)
                {
                    for (int cx = 0; cx < cols; cx++)
                    {
                        int score = 0;
                        for (int dy = -1; dy <= 1; dy++)
                        {
                            int ny = cy + dy;
                            if (ny < 0 || ny >= rows) continue;
                            for (int dx = -1; dx <= 1; dx++)
                            {
                                int nx = cx + dx;
                                if (nx < 0 || nx >= cols) continue;
                                score += cellCounts[ny * cols + nx];
                            }
                        }
                        if (score > bestScore)
                        {
                            bestScore = score;
                            bestCx = cx;
                            bestCy = cy;
                        }
                    }
                }

                if (bestScore < 8 || bestCx < 0) return false;

                long totalX = 0;
                long totalY = 0;
                int totalPts = 0;
                for (int dy = -1; dy <= 1; dy++)
                {
                    int ny = bestCy + dy;
                    if (ny < 0 || ny >= rows) continue;
                    for (int dx = -1; dx <= 1; dx++)
                    {
                        int nx = bestCx + dx;
                        if (nx < 0 || nx >= cols) continue;
                        int ci = ny * cols + nx;
                        totalX += cellSumX[ci];
                        totalY += cellSumY[ci];
                        totalPts += cellCounts[ci];
                    }
                }

                if (totalPts <= 0) return false;
                targetScreenX = minX + (int)(totalX / totalPts);
                targetScreenY = minY + (int)(totalY / totalPts);
                clusterPx = totalPts;
                return true;
            }
            catch
            {
                return false;
            }
        }
    }

    // ================= Bat Switch Only Loop (F10) =================
    private void BatSwitchOnlyLoop(long runId)
    {
        int batIndex = 0;
        bool wasLeftDown = false;
        DateTime lastSwitchTime = DateTime.MinValue;

        while (IsActiveRun(runId))
        {
            try
            {
                TundraSettings settings = GetCurrentSettings();
                List<byte> batKeys = ParseBatKeys(settings.BatSlots);
                if (batKeys.Count == 0)
                {
                    if (!SleepInterruptibly(100, runId)) break;
                    continue;
                }

                bool botWindowFocused = false;
                try
                {
                    if (hostForm != null && !hostForm.IsDisposed && hostForm.IsHandleCreated)
                    {
                        botWindowFocused = (GetForegroundWindow() == hostForm.Handle);
                    }
                }
                catch { }

                if (settings.BatOnlyAutoClick)
                {
                    if (!botWindowFocused)
                    {
                        byte keyToEquip = batKeys[batIndex % batKeys.Count];
                        batIndex = (batIndex + 1) % batKeys.Count;

                        mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, 0);
                        Thread.Sleep(22);
                        mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, 0);

                        int swDelay = settings.BatSwitchDelayMs;
                        if (!SleepInterruptibly(swDelay, runId)) break;

                        PressKeyScan(keyToEquip, 35);
                        manualBatSwitches++;
                        int countSnapshot = manualBatSwitches;
                        InvokeAction(delegate {
                            lblTundraCount.Text = string.Format("Bat Switches: {0}", countSnapshot);
                        });

                        int swingGap = Math.Max(40, settings.BatSwingDelayMs - swDelay);
                        if (!SleepInterruptibly(swingGap, runId)) break;
                    }
                    else
                    {
                        if (!SleepInterruptibly(80, runId)) break;
                    }
                }
                else
                {
                    bool isLeftDown = !botWindowFocused && ((GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0);
                    DateTime now = DateTime.UtcNow;
                    bool newClickEdge = isLeftDown && !wasLeftDown;
                    bool heldRepeat = isLeftDown && (now - lastSwitchTime).TotalMilliseconds >= Math.Max(120, settings.BatSwingDelayMs + settings.BatSwitchDelayMs);
                    wasLeftDown = isLeftDown;

                    if (newClickEdge || heldRepeat)
                    {
                        int waitBeforeSwap = Math.Max(35, settings.BatSwitchDelayMs + NextRand(-10, 12));
                        if (!SleepInterruptibly(waitBeforeSwap, runId)) break;

                        byte nextBatKey = batKeys[batIndex % batKeys.Count];
                        batIndex = (batIndex + 1) % batKeys.Count;

                        PressKeyScan(nextBatKey, 35);
                        lastSwitchTime = DateTime.UtcNow;
                        manualBatSwitches++;
                        int countSnapshot = manualBatSwitches;
                        InvokeAction(delegate {
                            lblTundraCount.Text = string.Format("Bat Switches: {0}", countSnapshot);
                        });
                    }
                    Thread.Sleep(10);
                }
            }
            catch (Exception ex)
            {
                log("Bat switch loop error: " + ex.Message);
                SleepInterruptibly(200, runId);
            }
        }
    }

    // ================= Tundra AFK Loop (F9) =================
    private void TundraBotLoop(long runId)
    {
        if (!SleepInterruptibly(1500, runId)) return;

        int batIndex = 0;
        bool nextForward = true;
        DateTime lastActiveTime = DateTime.UtcNow;
        DateTime lastSearchPan = DateTime.UtcNow;

        while (IsActiveRun(runId))
        {
            try
            {
                TundraSettings settings = GetCurrentSettings();
                List<byte> batKeys = ParseBatKeys(settings.BatSlots);

                if (settings.ScanEnabled)
                {
                    int targetX, targetY, clusterPx;
                    bool found = ScanForCreatureCluster(settings, out targetX, out targetY, out clusterPx);
                    int idleSecLeft = Math.Max(0, settings.IdleSec - (int)(DateTime.UtcNow - lastActiveTime).TotalSeconds);

                    InvokeAction(delegate {
                        if (found)
                        {
                            lblTundraRadar.Text = string.Format("Creature Radar: LOCKED at ({0},{1}) [{2} px]", targetX, targetY, clusterPx);
                            lblTundraRadar.ForeColor = Color.FromArgb(166, 227, 161);
                        }
                        else
                        {
                            lblTundraRadar.Text = string.Format("Creature Radar: Scanning... (Idle step in {0}s)", idleSecLeft);
                            lblTundraRadar.ForeColor = Color.FromArgb(148, 226, 213);
                        }
                    });

                    if (found)
                    {
                        lastActiveTime = DateTime.UtcNow;
                        Rectangle screen = Screen.PrimaryScreen.Bounds;
                        int centerX = screen.Width / 2;
                        int dx = targetX - centerX;

                        InvokeAction(delegate {
                            lblTundraStatus.Text = string.Format("Tundra Status: Moving to Creature (dx={0}, {1}px)", dx, clusterPx);
                            lblTundraStatus.ForeColor = Color.FromArgb(166, 227, 161);
                        });

                        if (Math.Abs(dx) > 75)
                        {
                            int steerPx = Math.Max(-95, Math.Min(95, (int)(dx * 0.28)));
                            SteerCameraHorizontal(steerPx, runId);
                            if (!IsActiveRun(runId)) break;
                        }

                        if (clusterPx < 65 || targetY < (int)(screen.Height * 0.42))
                        {
                            HoldKeyInterruptibly((byte)Keys.W, 320, runId);
                            if (!IsActiveRun(runId)) break;
                        }

                        ExecuteBatCycle(settings, runId, batKeys, ref batIndex);
                    }
                    else
                    {
                        double idleElapsed = (DateTime.UtcNow - lastActiveTime).TotalSeconds;
                        if (settings.PatrolEnabled && idleElapsed >= settings.IdleSec)
                        {
                            PerformIdleForwardBackStep(settings, runId, ref nextForward);
                            lastActiveTime = DateTime.UtcNow;
                            lastSearchPan = DateTime.UtcNow;
                            if (!IsActiveRun(runId)) break;
                            ExecuteBatCycle(settings, runId, batKeys, ref batIndex);
                        }
                        else
                        {
                            if ((DateTime.UtcNow - lastSearchPan).TotalSeconds >= 6.0)
                            {
                                SteerCameraHorizontal(65, runId);
                                lastSearchPan = DateTime.UtcNow;
                            }
                            if (!SleepInterruptibly(180, runId)) break;
                        }
                    }
                }
                else
                {
                    int idleSecLeft = Math.Max(0, settings.IdleSec - (int)(DateTime.UtcNow - lastActiveTime).TotalSeconds);
                    InvokeAction(delegate {
                        lblTundraStatus.Text = string.Format("Tundra Status: Bat Switch Active (Idle step in {0}s)", idleSecLeft);
                        lblTundraStatus.ForeColor = Color.FromArgb(137, 220, 235);
                        lblTundraRadar.Text = "Creature Radar: OFF (Continuous Bat Switch + Idle Move)";
                        lblTundraRadar.ForeColor = Color.FromArgb(166, 173, 200);
                    });

                    ExecuteBatCycle(settings, runId, batKeys, ref batIndex);
                    if (!IsActiveRun(runId)) break;

                    double idleElapsed = (DateTime.UtcNow - lastActiveTime).TotalSeconds;
                    if (settings.PatrolEnabled && idleElapsed >= settings.IdleSec)
                    {
                        PerformIdleForwardBackStep(settings, runId, ref nextForward);
                        lastActiveTime = DateTime.UtcNow;
                    }
                }
            }
            catch (Exception ex)
            {
                log("Tundra loop error: " + ex.Message);
                SleepInterruptibly(250, runId);
            }
        }
    }

    private void ExecuteBatCycle(TundraSettings settings, long runId, List<byte> batKeys, ref int batIndex)
    {
        Rectangle screen = Screen.PrimaryScreen.Bounds;
        int clickX = screen.Width / 2;
        int clickY = (int)(screen.Height * 0.48);

        int swings = Math.Max(1, settings.BatSwingsPerSlot);
        for (int s = 0; s < swings; s++)
        {
            if (!IsActiveRun(runId)) return;

            Cursor.Position = new Point(clickX, clickY);
            mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, 0);
            Thread.Sleep(22);
            mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, 0);

            int swingDelay = Math.Max(45, settings.BatSwingDelayMs + NextRand(-15, 20));
            if (!SleepInterruptibly(swingDelay, runId)) return;
        }

        if (settings.BatCycleEnabled && batKeys.Count > 0)
        {
            byte keyToEquip = batKeys[batIndex % batKeys.Count];
            batIndex = (batIndex + 1) % batKeys.Count;

            PressKeyScan(keyToEquip, 40);
            int swDelay = Math.Max(35, settings.BatSwitchDelayMs + NextRand(-10, 15));
            if (!SleepInterruptibly(swDelay, runId)) return;
        }

        tundraCycles++;
        int countSnapshot = tundraCycles;
        InvokeAction(delegate {
            lblTundraCount.Text = string.Format("Tundra Cycles: {0}", countSnapshot);
        });
    }

    private void PerformIdleForwardBackStep(TundraSettings settings, long runId, ref bool nextForward)
    {
        byte moveKey = nextForward ? (byte)Keys.W : (byte)Keys.S;
        string dirName = nextForward ? "FORWARD (W)" : "BACKWARD (S)";
        nextForward = !nextForward;

        int holdMs = Math.Max(100, settings.MoveHoldMs + NextRand(-50, 70));
        log(string.Format("Tundra idle ({0}s) -> stepping {1} for {2}ms...", settings.IdleSec, dirName, holdMs));

        InvokeAction(delegate {
            lblTundraStatus.Text = string.Format("Tundra Status: Patrol Step {0}...", dirName);
            lblTundraStatus.ForeColor = Color.FromArgb(249, 226, 175);
        });

        HoldKeyInterruptibly(moveKey, holdMs, runId);
        if (!IsActiveRun(runId)) return;

        if (settings.JumpEnabled)
        {
            PressKeyScan((byte)Keys.Space, 55);
            if (!SleepInterruptibly(150, runId)) return;
        }

        if (settings.ScanEnabled)
        {
            int pan = NextRand(0, 2) == 0 ? 95 : -95;
            SteerCameraHorizontal(pan, runId);
        }
    }

    private void SteerCameraHorizontal(int totalDeltaPx, long runId)
    {
        if (totalDeltaPx == 0 || !IsActiveRun(runId)) return;
        bool rightDown = false;
        try
        {
            Rectangle screen = Screen.PrimaryScreen.Bounds;
            Cursor.Position = new Point(screen.Width / 2, (int)(screen.Height * 0.42));
            if (!SleepInterruptibly(30, runId)) return;

            mouse_event(MOUSEEVENTF_RIGHTDOWN, 0, 0, 0, 0);
            rightDown = true;
            if (!SleepInterruptibly(30, runId)) return;

            int steps = 6;
            int stepDx = totalDeltaPx / steps;
            int remDx = totalDeltaPx - (stepDx * steps);
            for (int i = 0; i < steps; i++)
            {
                if (!IsActiveRun(runId)) break;
                int d = stepDx + (i == 0 ? remDx : 0);
                if (d != 0) mouse_event(MOUSEEVENTF_MOVE, d, 0, 0, 0);
                if (!SleepInterruptibly(14, runId)) break;
            }
            Thread.Sleep(25);
        }
        finally
        {
            if (rightDown) mouse_event(MOUSEEVENTF_RIGHTUP, 0, 0, 0, 0);
        }
    }

    // ================= Isolated Input & Helper Functions =================
    private static bool IsExtendedKey(byte vk)
    {
        return vk == (byte)Keys.Left || vk == (byte)Keys.Right ||
               vk == (byte)Keys.Up || vk == (byte)Keys.Down;
    }

    private static void SetKeyState(byte vk, bool down)
    {
        byte scan = (byte)MapVirtualKey(vk, 0);
        uint flags = IsExtendedKey(vk) ? KEYEVENTF_EXTENDEDKEY : 0;
        if (!down) flags |= KEYEVENTF_KEYUP;
        keybd_event(vk, scan, flags, 0);
    }

    private static void PressKeyScan(byte vk, int holdMs)
    {
        SetKeyState(vk, true);
        try
        {
            Thread.Sleep(holdMs);
        }
        finally
        {
            SetKeyState(vk, false);
        }
    }

    private void HoldKeyInterruptibly(byte vk, int holdMs, long runId)
    {
        if (!IsActiveRun(runId)) return;
        SetKeyState(vk, true);
        try
        {
            SleepInterruptibly(holdMs, runId);
        }
        finally
        {
            SetKeyState(vk, false);
        }
    }

    private static List<byte> ParseBatKeys(string text)
    {
        List<byte> result = new List<byte>();
        if (string.IsNullOrEmpty(text)) return result;

        string[] parts = text.Split(new char[] { ',', ' ', ';', '-', '|' }, StringSplitOptions.RemoveEmptyEntries);
        for (int i = 0; i < parts.Length; i++)
        {
            string p = parts[i].Trim();
            if (p.Length == 0) continue;
            char c = char.ToUpper(p[0]);
            if (c >= '0' && c <= '9') result.Add((byte)(0x30 + (c - '0')));
            else if (c >= 'A' && c <= 'Z') result.Add((byte)(0x41 + (c - 'A')));
        }
        return result;
    }

    private bool IsActiveRun(long runId)
    {
        lock (stateLock)
        {
            return _activeMode != ModuleMode.Idle && _runGeneration == runId;
        }
    }

    private bool SleepInterruptibly(int ms, long runId)
    {
        if (ms <= 0) return IsActiveRun(runId);
        DateTime deadline = DateTime.UtcNow.AddMilliseconds(ms);
        while (IsActiveRun(runId))
        {
            double remainingMs = (deadline - DateTime.UtcNow).TotalMilliseconds;
            if (remainingMs <= 0) return true;
            int slice = remainingMs > 40 ? 40 : (int)Math.Ceiling(remainingMs);
            if (slice > 0) Thread.Sleep(slice);
        }
        return false;
    }

    private int NextRand(int minInclusive, int maxExclusive)
    {
        lock (randLock)
        {
            return rand.Next(minInclusive, maxExclusive);
        }
    }

    private static int Clamp(int value, int min, int max)
    {
        if (value < min) return min;
        if (value > max) return max;
        return value;
    }

    private static void SetNumClamped(NumericUpDown ctrl, int val)
    {
        decimal clamped = val;
        if (clamped < ctrl.Minimum) clamped = ctrl.Minimum;
        if (clamped > ctrl.Maximum) clamped = ctrl.Maximum;
        ctrl.Value = clamped;
    }

    private static void AddLabel(Control parent, string text, int x, int y)
    {
        Label lbl = new Label();
        lbl.Text = text;
        lbl.Location = new Point(x, y);
        lbl.AutoSize = true;
        parent.Controls.Add(lbl);
    }

    private static NumericUpDown CreateNum(Control parent, int x, int y, int width, int min, int max, int val)
    {
        NumericUpDown num = new NumericUpDown();
        num.Location = new Point(x, y);
        num.Size = new Size(width, 24);
        num.Minimum = min;
        num.Maximum = max;
        num.Value = val;
        num.BackColor = Color.FromArgb(49, 50, 68);
        num.ForeColor = Color.White;
        parent.Controls.Add(num);
        return num;
    }

    private void InvokeAction(Action act)
    {
        try
        {
            if (hostForm == null || hostForm.IsDisposed || !hostForm.IsHandleCreated) return;
            hostForm.BeginInvoke(act);
        }
        catch { }
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;

        lock (stateLock)
        {
            _activeMode = ModuleMode.Idle;
            _runGeneration++;
        }

        try
        {
            if (workerThread != null && workerThread.IsAlive)
            {
                workerThread.Join(300);
            }
        }
        catch { }

        lock (scanLock)
        {
            if (scanGraphics != null) { scanGraphics.Dispose(); scanGraphics = null; }
            if (scanBmp != null) { scanBmp.Dispose(); scanBmp = null; }
        }
    }
}
