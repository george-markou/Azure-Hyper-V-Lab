using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Navigation;
using System.Windows.Threading;

namespace LabStudio;

public partial class MainWindow : Window
{
    private const string Root = @"F:\VMS\Scenarios";
    private const string Iso = @"F:\VMS\ISO\WindowsServer2025Eval.iso";
    private const string BaseDisk = @"F:\VMS\Templates\WS2025-Base.vhdx";
    private static readonly string Runs = Path.Combine(Root, "Runs");
    private static readonly string ActiveRecord = Path.Combine(Runs, "active-run.json");
    private static readonly string LastRecord = Path.Combine(Runs, "last-run.json");
    private static readonly UnicodeEncoding Utf16 = new(false, true);
    private static readonly Regex RunIdPattern = new(@"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$");
    private static readonly Regex PrefixPattern = new(@"^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,7}[a-zA-Z0-9])?$");
    private static readonly Regex VmNamePattern = new(@"^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,13}[a-zA-Z0-9])?$");
    private static readonly Regex DcIpPattern = new(@"^172\.16\.0\.(?:[2-9]|10[1-9]|1[1-9][0-9]|2[0-4][0-9]|25[0-4])$");
    private static readonly Dictionary<string, Scenario> Scenarios = new()
    {
        ["bootstrap"] = new("Lab bootstrap", "Prepare your lab", "A one-time setup before you begin.", "Downloads the evaluation ISO and prepares the shared base disk. Existing files are reused.", "Initialize-Lab.ps1", false),
        ["ad"] = new("Active Directory lab", "Active Directory", "Build your domain and start practicing.", "Creates a domain controller, member servers and sample users.", "Deploy-ADScenario.ps1", false),
        ["web"] = new("IIS and SQL lab", "Web + SQL", "Add an application to your domain.", "Creates a web server and SQL Server Express for the sample app.", "Deploy-WebSqlScenario.ps1", false),
        ["arc"] = new("Azure Arc lab", "Azure Arc", "Manage your lab servers in Azure.", "Connect running VMs to Azure Arc. Review the subscription and target list before confirming.", "Deploy-ArcScenario.ps1", true),
        ["client"] = new("Windows 11 client lab", "Windows 11", "Add desktops to your domain.", "Creates Windows 11 evaluation clients with Secure Boot and TPM.", "Deploy-ClientScenario.ps1", false)
    };
    private static readonly Dictionary<string, string[]> Steps = new()
    {
        ["bootstrap"] = ["Prepare evaluation ISO", "Prepare reusable base disk", "Verify bootstrap files"],
        ["ad"] = ["Check prerequisites", "Use the prepared base disk", "Prepare domain controller", "Configure environment DNS", "Create and join member servers", "Add sample users and Group Policy"],
        ["web"] = ["Check existing AD environment", "Create and join SQL server", "Create and join web server", "Install SQL Server Express", "Configure database and firewall", "Install IIS and Zava application", "Verify application and database"],
        ["arc"] = ["Check Azure access", "Review and check guests", "Connect guests to Azure Arc", "Verify Azure connections"],
        ["client"] = ["Check the AD lab", "Prepare Windows 11 disks", "Start clients with Secure Boot and TPM", "Join clients to the domain"]
    };
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(1) };
    private RunRecord? activeRun;
    private string? selected;
    private string? promptId;
    private bool supportsCancellation;
    private bool cancellationRequested;
    private bool exitAfterStop;
    private bool allowClose;
    private bool restoredRun;
    private bool responseSent;
    private bool inventoryRunning;
    private string? bootstrapResult;
    private string? phaseKey;
    private int readFailures;

    public MainWindow()
    {
        InitializeComponent();
        VersionText.Text = $"v{typeof(MainWindow).Assembly.GetName().Version?.ToString(3)}";
        ArcTargetBox.SelectedIndex = 0;
        foreach (TextBox input in new[] { PrefixBox, DomainBox, NetBiosBox, DcIpBox })
            input.TextChanged += (_, _) => UpdateSettingsSummary();
        timer.Tick += (_, _) => Poll();
        Loaded += (_, _) =>
        {
            UpdateViewportScale();
            InitializeLauncher();
        };
    }

    private void Reset_Click(object sender, RoutedEventArgs e)
    {
        if (activeRun is not null) return;
        HomeView.Visibility = Visibility.Collapsed;
        DetailView.Visibility = Visibility.Collapsed;
        ResetView.Visibility = Visibility.Visible;
        ResetItems.ItemsSource = null;
        ResetRemoveButton.IsEnabled = false;
        ResetStatus.Text = "Select Scan host VMs to review the current inventory.";
        SetNotice("");
    }

    private void ResetBack_Click(object sender, RoutedEventArgs e)
    {
        ResetView.Visibility = Visibility.Collapsed;
        HomeView.Visibility = Visibility.Visible;
        RefreshFiles();
    }

    private async void ResetRefresh_Click(object sender, RoutedEventArgs e)
    {
        string outputPath = Path.Combine(Path.GetTempPath(), $"labstudio-inventory-{Guid.NewGuid():N}.json");
        Stopwatch watch = Stopwatch.StartNew();
        inventoryRunning = true;
        ResetRefreshButton.IsEnabled = false;
        ResetBackButton.IsEnabled = false;
        ResetRemoveButton.IsEnabled = false;
        ResetProgress.Visibility = Visibility.Visible;
        ResetItems.ItemsSource = null;
        ResetStatus.Text = "Approve Windows elevation to scan the host. No resources will be changed.";
        try
        {
            if (activeRun is not null || File.Exists(ActiveRecord))
                throw new InvalidOperationException("A scenario may be active. Wait for it to finish before scanning.");
            string script = Path.Combine(Root, "Get-LabResetInventory.ps1");
            if (!File.Exists(script)) throw new FileNotFoundException("Inventory script is missing. Copy the current script to the host.", script);
            var start = new ProcessStartInfo
            {
                FileName = PowerShellPath("bootstrap"),
                Arguments = $"-NoProfile -WindowStyle Hidden -File \"{script}\" -OutputPath \"{outputPath}\"",
                WorkingDirectory = Root,
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden
            };
            using Process process = Process.Start(start) ?? throw new InvalidOperationException("Windows did not start the inventory scan.");
            Task wait = process.WaitForExitAsync();
            while (!wait.IsCompleted)
            {
                await Task.WhenAny(wait, Task.Delay(1000));
                ResetStatus.Text = $"Scanning host VMs... Elapsed: {watch.Elapsed:hh\\:mm\\:ss}.";
            }
            await wait;
            if (!File.Exists(outputPath)) throw new InvalidDataException($"Inventory process exited with code {process.ExitCode} without producing a result.");
            using JsonDocument document = JsonDocument.Parse(File.ReadAllText(outputPath));
            JsonElement result = document.RootElement;
            if (RequiredString(result, "status") != "completed")
                throw new InvalidDataException("Inventory failed: " + RequiredString(result, "message"));
            if (process.ExitCode != 0) throw new InvalidDataException($"Inventory process exited with code {process.ExitCode}.");
            JsonElement vms = result.GetProperty("vms");
            if (vms.ValueKind != JsonValueKind.Array) throw new InvalidDataException("Inventory VM list is invalid.");
            var rows = new List<InventoryRow>();
            foreach (JsonElement vm in vms.EnumerateArray())
            {
                string id = RequiredString(vm, "id");
                if (!Guid.TryParse(id, out _)) throw new InvalidDataException("Inventory contains an invalid VM identifier.");
                JsonElement disks = vm.GetProperty("disks");
                if (disks.ValueKind != JsonValueKind.Array || disks.EnumerateArray().Any(d => d.ValueKind != JsonValueKind.String))
                    throw new InvalidDataException("Inventory contains an invalid disk list.");
                string[] paths = disks.EnumerateArray().Select(d => d.GetString()!).ToArray();
                rows.Add(new InventoryRow(id, RequiredString(vm, "name"), RequiredString(vm, "state"), paths));
            }
            ResetItems.ItemsSource = rows;
            ResetRemoveButton.IsEnabled = rows.Count > 0;
            ResetStatus.Text = $"Scan completed: {rows.Count} VM(s). Duration: {watch.Elapsed:hh\\:mm\\:ss}. No resources changed.";
        }
        catch (Exception ex) when (IsExpected(ex))
        {
            ResetStatus.Text = $"Scan failed after {watch.Elapsed:hh\\:mm\\:ss}: {ex.Message}";
        }
        finally
        {
            try { if (File.Exists(outputPath)) File.Delete(outputPath); }
            catch (Exception ex) when (IsExpected(ex)) { ResetStatus.Text += $" Could not remove temporary inventory file {outputPath}: {ex.Message}"; }
            ResetProgress.Visibility = Visibility.Collapsed;
            ResetRefreshButton.IsEnabled = true;
            ResetBackButton.IsEnabled = true;
            inventoryRunning = false;
        }
    }

    private async void ResetRemove_Click(object sender, RoutedEventArgs e)
    {
        var rows = (ResetItems.ItemsSource as IEnumerable<InventoryRow>)?.Where(row => row.IsSelected).ToArray() ?? [];
        if (rows.Length is < 1 or > 20)
        {
            ResetStatus.Text = "Select between 1 and 20 VMs to review for removal.";
            return;
        }
        string review = string.Join("\n\n", rows.Select(row => row.Heading + "\n" + row.Disks));
        var confirmation = new ResetConfirmationWindow(review) { Owner = this };
        if (confirmation.ShowDialog() != true) return;

        string outputPath = Path.Combine(Path.GetTempPath(), $"labstudio-removal-{Guid.NewGuid():N}.json");
        Stopwatch watch = Stopwatch.StartNew();
        inventoryRunning = true;
        ResetRefreshButton.IsEnabled = false;
        ResetBackButton.IsEnabled = false;
        ResetRemoveButton.IsEnabled = false;
        ResetItems.IsEnabled = false;
        ResetProgress.Visibility = Visibility.Visible;
        ResetStatus.Text = "Approve Windows elevation to check and remove the selected VMs.";
        try
        {
            if (activeRun is not null || File.Exists(ActiveRecord))
                throw new InvalidOperationException("A scenario may be active. Wait for it to finish before removal.");
            string script = Path.Combine(Root, "Remove-LabSelectedVMs.ps1");
            if (!File.Exists(script)) throw new FileNotFoundException("Removal script is missing. Update the launcher and scripts together.", script);
            string request = JsonSerializer.Serialize(new
            {
                vms = rows.Select(row => new { id = row.Id, name = row.Name, disks = row.DiskPaths }).ToArray()
            });
            string encoded = Convert.ToBase64String(Encoding.UTF8.GetBytes(request));
            if (encoded.Length > 24000) throw new InvalidDataException("Selection is too large; remove fewer VMs at a time.");
            var start = new ProcessStartInfo
            {
                FileName = PowerShellPath("bootstrap"),
                Arguments = $"-NoProfile -WindowStyle Hidden -File \"{script}\" -RequestBase64 \"{encoded}\" -OutputPath \"{outputPath}\" -Confirmed",
                WorkingDirectory = Root,
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden
            };
            using Process process = Process.Start(start) ?? throw new InvalidOperationException("Windows did not start the removal process.");
            Task wait = process.WaitForExitAsync();
            while (!wait.IsCompleted)
            {
                await Task.WhenAny(wait, Task.Delay(1000));
                if (!File.Exists(outputPath)) continue;
                try
                {
                    using JsonDocument progress = JsonDocument.Parse(File.ReadAllText(outputPath));
                    ResetStatus.Text = $"{RequiredString(progress.RootElement, "message")}\nElapsed: {watch.Elapsed:hh\\:mm\\:ss}.";
                }
                catch (Exception ex) when (IsExpected(ex))
                {
                    ResetStatus.Text = $"Cannot read removal progress: {ex.Message}";
                }
            }
            await wait;
            if (!File.Exists(outputPath))
                throw new InvalidDataException($"Removal process exited with code {process.ExitCode} without a result. Check VM and disk state before retrying.");
            using JsonDocument document = JsonDocument.Parse(File.ReadAllText(outputPath));
            JsonElement result = document.RootElement;
            string status = RequiredString(result, "status");
            string message = RequiredString(result, "message");
            string[] stoppedVMs = ReadResetItems(result, "stoppedVMs");
            string[] removedVMs = ReadResetItems(result, "removedVMs");
            string[] removedDisks = ReadResetItems(result, "removedDisks");
            if (status is not ("completed" or "failed"))
                throw new InvalidDataException("Removal ended without a final status. Check VM and disk state before retrying.");
            string summary = $"VMs stopped: {(stoppedVMs.Length == 0 ? "None" : string.Join(", ", stoppedVMs))}\n" +
                $"VMs removed: {(removedVMs.Length == 0 ? "None" : string.Join(", ", removedVMs))}\n" +
                $"Disks removed: {(removedDisks.Length == 0 ? "None" : "\n" + string.Join("\n", removedDisks))}";
            bool completed = status == "completed" && process.ExitCode == 0;
            string warning = completed ? "" : "\nOnly confirmed actions are listed. Check current VM and disk state before retrying.";
            ResetStatus.Text = $"{(completed ? "Completed" : "Removal did not complete")}: {message}\n{summary}{warning}\nElapsed: {watch.Elapsed:hh\\:mm\\:ss}.";
        }
        catch (Exception ex) when (IsExpected(ex))
        {
            ResetStatus.Text = $"Removal could not be completed: {ex.Message} Check VM and disk state before retrying.";
        }
        finally
        {
            try
            {
                if (File.Exists(outputPath)) File.Delete(outputPath);
                if (File.Exists(outputPath + ".tmp")) File.Delete(outputPath + ".tmp");
            }
            catch (Exception ex) when (IsExpected(ex)) { ResetStatus.Text += $" Could not remove temporary status file: {ex.Message}"; }
            ResetItems.ItemsSource = null;
            ResetItems.IsEnabled = true;
            ResetProgress.Visibility = Visibility.Collapsed;
            ResetRefreshButton.IsEnabled = true;
            ResetBackButton.IsEnabled = true;
            inventoryRunning = false;
        }
    }

    private static string[] ReadResetItems(JsonElement result, string name)
    {
        JsonElement items = result.GetProperty(name);
        if (items.ValueKind != JsonValueKind.Array || items.EnumerateArray().Any(item => item.ValueKind != JsonValueKind.String))
            throw new InvalidDataException($"Removal result has an invalid {name} list.");
        return items.EnumerateArray().Select(item => item.GetString()!).ToArray();
    }

    private void MainScroll_SizeChanged(object sender, SizeChangedEventArgs e) => UpdateViewportScale();

    private void UpdateViewportScale()
    {
        if (MainScroll is null || ContentScale is null) return;
        double scale = ViewportScale.ForSize(MainScroll.ActualWidth, MainScroll.ActualHeight, SystemParameters.VerticalScrollBarWidth);
        ContentScale.ScaleX = scale;
        ContentScale.ScaleY = scale;
    }

    private void InitializeLauncher()
    {
        RefreshFiles();
        try
        {
            string path = File.Exists(ActiveRecord) ? ActiveRecord : LastRecord;
            if (File.Exists(path))
            {
                MonitorRun(ReadRecord(path), true);
                Poll();
            }
        }
        catch (Exception ex) when (IsExpected(ex))
        {
            SetNotice("Cannot restore the saved run: " + ex.Message + " Inspect the run records before starting another build.");
            DisableCards();
        }
    }

    private static bool IsExpected(Exception ex) =>
        ex is IOException or UnauthorizedAccessException or JsonException or InvalidDataException or Win32Exception
            or ArgumentException or InvalidOperationException or KeyNotFoundException or FormatException or OverflowException
            or System.Security.SecurityException;

    private void RefreshFiles()
    {
        bool iso = File.Exists(Iso);
        bool disk = File.Exists(BaseDisk);
        string bootstrapStatus = bootstrapResult == "failed" ? "Needs attention" :
            iso && disk ? (bootstrapResult == "completed" ? "Ready" : "Files found") : "Not completed";
        BootstrapCardStatus.Text = bootstrapStatus;
        HeaderStatus.Text = bootstrapStatus == "Not completed" ? "Getting started" : "Bootstrap: " + bootstrapStatus;
        IsoStatus.Text = $"Windows Server ISO: {(iso ? "Found" : "Missing")} — {Iso}";
        DiskStatus.Text = $"Server base disk: {(disk ? "Found" : "Missing")} — {BaseDisk}";
        if (selected == "bootstrap" && activeRun is null)
        {
            StartButton.IsEnabled = !(iso && disk);
            StartButton.Content = iso && disk ? "Files already present" : "Start Bootstrap";
        }
        foreach (var (id, button) in new[] { ("bootstrap", BootstrapCard), ("ad", AdCard), ("web", WebCard), ("arc", ArcCard), ("client", ClientCard) })
        {
            string? missing = MissingRequirement(id);
            button.IsEnabled = activeRun is null && missing is null;
            button.ToolTip = missing;
        }
    }

    private static string PowerShellPath(string id)
    {
        if (Scenarios[id].PowerShell7)
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "PowerShell", "7", "pwsh.exe");
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "WindowsPowerShell", "v1.0", "powershell.exe");
    }

    private static string? MissingRequirement(string id)
    {
        string script = Path.Combine(Root, Scenarios[id].File);
        if (!File.Exists(script)) return $"Script missing: {script}";
        string runner = Path.Combine(Root, "Invoke-LabScenario.ps1");
        if (!File.Exists(runner)) return $"Runner missing: {runner}";
        string exe = PowerShellPath(id);
        if (!File.Exists(exe)) return $"PowerShell missing: {exe}";
        if (id is "ad" or "web" && !File.Exists(BaseDisk)) return $"Run Bootstrap first to prepare {BaseDisk}.";
        if (id == "arc" && !File.Exists(Path.Combine(Root, "LabLauncher.config.json"))) return "Launcher configuration is missing. Rerun host setup.";
        return null;
    }

    private void Scenario_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string id } && Scenarios.ContainsKey(id)) ShowScenario(id, false);
    }

    private void ShowScenario(string id, bool reconnecting)
    {
        selected = id;
        Scenario scenario = Scenarios[id];
        HomeView.Visibility = Visibility.Collapsed;
        ResetView.Visibility = Visibility.Collapsed;
        DetailView.Visibility = Visibility.Visible;
        string icon = id switch { "bootstrap" => "Bootstrap", "ad" => "Ad", "web" => "Web", "arc" => "Arc", _ => "Client" };
        DetailIcon.SetResourceReference(System.Windows.Shapes.Path.DataProperty, icon + "Icon");
        DetailIcon.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, icon + "IconStroke");
        DetailIconTile.SetResourceReference(Border.BackgroundProperty, icon + "IconBackground");
        DetailTitle.Text = scenario.Title;
        DetailSubtitle.Text = scenario.Subtitle;
        DetailDescription.Text = scenario.Description;
        Prerequisite.Text = id switch
        {
            "web" or "client" => "Active Directory is required. Start the matching domain controller and use the same domain settings and password.",
            "arc" => "Standalone servers can connect without AD. Domain-joined VMs require their AD environment.",
            _ => ""
        };
        Prerequisite.Visibility = Prerequisite.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        BootstrapFields.Visibility = id == "bootstrap" ? Visibility.Visible : Visibility.Collapsed;
        CountFields.Visibility = id is "ad" or "client" ? Visibility.Visible : Visibility.Collapsed;
        CountLabel.Text = id == "client" ? "Windows 11 clients" : "AD member servers";
        CountBox.ItemsSource = id == "client" ? new[] { 1, 2 } : new[] { 1, 2, 3, 4 };
        CountBox.SelectedItem = id == "client" ? 1 : 2;
        ArcFields.Visibility = id == "arc" ? Visibility.Visible : Visibility.Collapsed;
        if (id == "arc") ArcPrefixBox.Text = PrefixBox.Text;
        AdvancedFields.Visibility = id is "ad" or "web" or "client" ? Visibility.Visible : Visibility.Collapsed;
        AdvancedFields.IsExpanded = false;
        UpdateSettingsSummary();
        if (reconnecting) SettingsSummary.Text = "Reconnected to a saved run. Settings shown in this form were not restored.";
        StartButton.Content = id switch { "bootstrap" => "Start Bootstrap", "arc" => "Connect servers", "client" => "Add clients", _ => "Start build" };
        StartButton.IsEnabled = !reconnecting;
        Monitor.Visibility = Visibility.Collapsed;
        SetNotice("");
        RefreshFiles();
        if (reconnecting) StartButton.IsEnabled = false;
        BackButton.Focus();
    }

    private void UpdateSettingsSummary()
    {
        if (selected is null || activeRun is not null) return;
        SettingsSummary.Text = selected switch
        {
            "bootstrap" => "One-time setup · Internet and free disk space required.",
            "arc" => "Targets must be running. Azure services may incur costs.",
            _ => $"Settings: {PrefixBox.Text} / {DomainBox.Text} / {NetBiosBox.Text} / DC {DcIpBox.Text}. Expand Advanced settings to change them."
        };
    }

    private void Back_Click(object sender, RoutedEventArgs e)
    {
        if (activeRun is not null) return;
        if (selected == "arc") PrefixBox.Text = ArcPrefixBox.Text;
        selected = null;
        DetailView.Visibility = Visibility.Collapsed;
        HomeView.Visibility = Visibility.Visible;
        SetNotice("");
        RefreshFiles();
    }

    private void ArcTarget_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (ArcNamesFields is null || ArcPrefixBox is null) return;
        bool explicitNames = ArcTargetBox.SelectedIndex == 1;
        ArcNamesFields.Visibility = explicitNames ? Visibility.Visible : Visibility.Collapsed;
        ArcPrefixBox.IsEnabled = !explicitNames && activeRun is null;
    }

    private Dictionary<string, object> BuildOptions(string id)
    {
        if (id == "bootstrap") return [];
        if (id == "arc" && ArcTargetBox.SelectedIndex == 1)
        {
            string[] names = ArcNamesBox.Text.Split(',').Select(s => s.Trim()).ToArray();
            if (names.Length is < 1 or > 50 || names.Any(n => !VmNamePattern.IsMatch(n)) ||
                names.Distinct(StringComparer.OrdinalIgnoreCase).Count() != names.Length)
                throw new InvalidDataException("Enter up to 50 unique Windows VM names, separated by commas, without wildcards.");
            return new() { ["vmNames"] = names };
        }
        if (id == "arc" && ArcTargetBox.SelectedIndex != 0) throw new InvalidDataException("Choose a valid Arc targeting mode.");
        string prefix = (id == "arc" ? ArcPrefixBox.Text : PrefixBox.Text).Trim();
        if (!PrefixPattern.IsMatch(prefix)) throw new InvalidDataException("VM prefix must contain 1–9 letters or numbers, with internal hyphens only.");
        if (id == "arc") return new() { ["vmPrefix"] = prefix.ToUpperInvariant() };
        string domain = DomainBox.Text.Trim();
        string[] labels = domain.Split('.');
        if (domain.Length > 253 || labels.Length < 2 || labels.Any(l => l.Length is < 1 or > 63 || !VmNamePatternForDomain(l)))
            throw new InvalidDataException("Enter a valid multi-label DNS domain name.");
        string netbios = NetBiosBox.Text.Trim();
        if (!VmNamePattern.IsMatch(netbios)) throw new InvalidDataException("Enter a valid NetBIOS domain name.");
        string dcIp = DcIpBox.Text.Trim();
        if (!DcIpPattern.IsMatch(dcIp)) throw new InvalidDataException("Use a unique DC IP in 172.16.0.2–9 or 172.16.0.101–254.");
        var result = new Dictionary<string, object> { ["domainName"] = domain, ["netBiosName"] = netbios, ["vmPrefix"] = prefix.ToUpperInvariant(), ["dcIp"] = dcIp };
        if (id is "ad" or "client")
        {
            if (CountBox.SelectedItem is not int count || count < 1 || count > (id == "ad" ? 4 : 2))
                throw new InvalidDataException("Choose a valid number of guests.");
            result[id == "ad" ? "memberCount" : "clientCount"] = count;
        }
        return result;
    }

    private static bool VmNamePatternForDomain(string label) =>
        Regex.IsMatch(label, @"^[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?$");

    private void Start_Click(object sender, RoutedEventArgs e)
    {
        if (selected is null || activeRun is not null) return;
        RunRecord? record = null;
        bool launched = false;
        try
        {
            if (File.Exists(ActiveRecord))
            {
                MonitorRun(ReadRecord(ActiveRecord), true);
                Poll();
                SetNotice("Another build is active. Reconnected instead of starting another.");
                return;
            }
            if (selected == "bootstrap" && File.Exists(Iso) && File.Exists(BaseDisk))
            {
                RefreshFiles();
                SetNotice("Both Bootstrap files already exist. Nothing was started; file presence does not verify their contents.");
                return;
            }
            string? missing = MissingRequirement(selected);
            if (missing is not null) throw new InvalidDataException(missing);
            Dictionary<string, object> options = BuildOptions(selected);
            string message = selected == "bootstrap"
                ? "Prepare the lab files? Windows elevation, internet access and free disk space are required. No lab password is needed."
                : "Start this scenario? Approve Windows elevation and enter the lab password only in the native Windows dialog. Azure costs and evaluation terms may apply.";
            if (MessageBox.Show(this, message, "Confirm setup", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes) return;
            Directory.CreateDirectory(Runs);
            string id = Guid.NewGuid().ToString();
            string directory = Path.Combine(Runs, id);
            Directory.CreateDirectory(directory);
            WriteJson(Path.Combine(directory, "request.json"), options, false);
            record = new(id, selected, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
            WriteJson(LastRecord, record, true);
            MonitorRun(record, false);
            var start = new ProcessStartInfo
            {
                FileName = PowerShellPath(selected),
                Arguments = $"-NoProfile -WindowStyle Hidden -File \"{Path.Combine(Root, "Invoke-LabScenario.ps1")}\" -Scenario {selected} -RunId {id}",
                WorkingDirectory = Root,
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden
            };
            using Process? process = Process.Start(start);
            if (process is null) throw new InvalidOperationException("Windows did not start the scenario runner.");
            launched = true;
            Poll();
        }
        catch (Exception ex) when (IsExpected(ex))
        {
            if (record is not null && !launched)
            {
                timer.Stop();
                activeRun = null;
                SetBusy(false);
                try
                {
                    if (File.Exists(LastRecord) && ReadRecord(LastRecord).RunId == record.RunId) File.Delete(LastRecord);
                }
                catch (Exception cleanup) when (IsExpected(cleanup)) { SetNotice($"Could not start: {ex.Message} Could not clear the run record: {cleanup.Message}"); return; }
            }
            SetNotice("Could not start the build: " + ex.Message);
        }
    }

    private static void WriteJson(string path, object value, bool overwrite)
    {
        string temporary = path + ".tmp";
        File.WriteAllText(temporary, JsonSerializer.Serialize(value), Utf16);
        File.Move(temporary, path, overwrite);
    }

    private static RunRecord ReadRecord(string path)
    {
        using JsonDocument document = JsonDocument.Parse(File.ReadAllText(path));
        JsonElement root = document.RootElement;
        string id = RequiredString(root, "runId");
        string scenario = RequiredString(root, "scenario");
        long started = root.GetProperty("started").GetInt64();
        if (!RunIdPattern.IsMatch(id) || !Scenarios.ContainsKey(scenario) || started <= 0 || started > DateTimeOffset.MaxValue.ToUnixTimeMilliseconds())
            throw new InvalidDataException($"Invalid saved run record: {path}");
        return new(id, scenario, started);
    }

    private void MonitorRun(RunRecord record, bool reconnecting)
    {
        ShowScenario(record.Scenario, reconnecting);
        activeRun = record;
        restoredRun = reconnecting;
        readFailures = 0;
        supportsCancellation = false;
        cancellationRequested = false;
        promptId = null;
        responseSent = false;
        exitAfterStop = false;
        Monitor.Visibility = Visibility.Visible;
        StageText.Text = reconnecting ? "Restoring your build..." : "Approve Windows elevation to continue.";
        Progress.IsIndeterminate = true;
        ProgressText.Text = "Starting setup";
        AlertText.Text = "";
        LogText.Text = "";
        phaseKey = null;
        UpdatePhases(record, "starting", -1, null);
        RunPathText.Text = "Run folder: " + RunDirectory(record);
        PromptFields.Visibility = Visibility.Collapsed;
        SetBusy(true);
        timer.Start();
    }

    private static string RunDirectory(RunRecord record) => Path.Combine(Runs, record.RunId);

    private void SetBusy(bool busy)
    {
        BackButton.IsEnabled = !busy;
        StartButton.IsEnabled = !busy;
        CountBox.IsEnabled = !busy;
        ArcTargetBox.IsEnabled = !busy;
        ArcPrefixBox.IsEnabled = !busy && ArcTargetBox.SelectedIndex == 0;
        ArcNamesBox.IsEnabled = !busy;
        AdvancedFields.IsEnabled = !busy;
        RefreshFiles();
    }

    private static string RequiredString(JsonElement obj, string name)
    {
        if (!obj.TryGetProperty(name, out JsonElement value) || value.ValueKind != JsonValueKind.String)
            throw new InvalidDataException($"Runner status has an invalid {name} field.");
        return value.GetString()!;
    }

    private static bool IsTerminal(string status) => status is "completed" or "failed" or "cancelled";

    private void Poll()
    {
        if (activeRun is null) return;
        RunRecord record = activeRun;
        try
        {
            UpdateElapsed(record, DateTimeOffset.UtcNow);
            CheckCancellation(record);
            string directory = RunDirectory(record);
            string failure = Path.Combine(directory, "failure.json");
            string path = File.Exists(failure) ? failure : Path.Combine(directory, "status.json");
            if (!File.Exists(path))
            {
                if (DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() - record.Started > 120000)
                    SetNotice("No runner status after two minutes. Elevation may have been declined; inspect the host before starting another build. Run folder: " + directory);
                return;
            }
            using JsonDocument document = JsonDocument.Parse(File.ReadAllText(path));
            JsonElement state = document.RootElement;
            string status = RequiredString(state, "status");
            string message = RequiredString(state, "message");
            string activity = RequiredString(state, "activity");
            if (status is not ("starting" or "running" or "waiting" or "stopping" or "completed" or "failed" or "cancelled"))
                throw new InvalidDataException("Runner returned an unknown status.");
            int percent = state.GetProperty("percent").GetInt32();
            if (percent is < -1 or > 100 || status == "completed" && percent != 100) throw new InvalidDataException("Runner returned invalid progress.");
            JsonElement logs = state.GetProperty("logs");
            if (logs.ValueKind != JsonValueKind.Array || logs.EnumerateArray().Any(x => x.ValueKind != JsonValueKind.String))
                throw new InvalidDataException("Runner returned invalid log entries.");
            if (state.TryGetProperty("supportsCancellation", out JsonElement capability))
            {
                if (capability.ValueKind is not (JsonValueKind.True or JsonValueKind.False)) throw new InvalidDataException("Invalid cancellation capability.");
                supportsCancellation = capability.GetBoolean();
            }
            if (status == "stopping") cancellationRequested = true;
            readFailures = 0;
            SetNotice("");
            if (cancellationRequested && !IsTerminal(status))
                SetNotice("Stop requested. Waiting for the runner; dismiss any native credential or sign-in dialog.");
            else if (!IsTerminal(status) && state.TryGetProperty("updatedAt", out JsonElement lastUpdated) &&
                     lastUpdated.ValueKind == JsonValueKind.String &&
                     DateTimeOffset.TryParse(lastUpdated.GetString(), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out DateTimeOffset lastUpdate) &&
                     DateTimeOffset.UtcNow - lastUpdate > TimeSpan.FromMinutes(2))
                SetNotice("Runner status is over two minutes old. Check any credential or sign-in dialogs and the host; the build may still be running.");
            string? alert = StatusPresentation.Alert(status, message);
            StageText.Text = status switch
            {
                "completed" => "Setup completed.",
                "failed" => "Setup could not finish.",
                "cancelled" => "Setup cancelled.",
                "waiting" => "Review the confirmation below.",
                "stopping" => "Stopping setup...",
                _ => alert is not null || string.IsNullOrWhiteSpace(message) ? activity : $"{activity}: {message}"
            };
            Progress.IsIndeterminate = percent < 0;
            if (percent >= 0) Progress.Value = percent;
            ProgressText.Text = percent < 0 ? status : $"{percent}% · {status}";
            bool hasStep = state.TryGetProperty("stepIndex", out JsonElement stepElement);
            bool hasCount = state.TryGetProperty("stepCount", out JsonElement countElement);
            bool hasStepMessage = state.TryGetProperty("stepMessage", out JsonElement stepMessage);
            int? stepIndex = null;
            if (hasStep || hasCount || hasStepMessage)
            {
                if (!hasStep || !hasCount || !hasStepMessage || stepMessage.ValueKind != JsonValueKind.String)
                    throw new InvalidDataException("Runner returned incomplete setup steps.");
                int step = stepElement.GetInt32();
                int count = countElement.GetInt32();
                if (!(step == -1 && count == 0 || count == Steps[record.Scenario].Length && step >= 0 && step <= count))
                    throw new InvalidDataException("Runner returned invalid setup steps.");
                stepIndex = step;
            }
            int phaseCount = PhaseTimeline.CompletedCount(Steps[record.Scenario].Length, record.Scenario, status, percent, stepIndex);
            ProgressText.Text += phaseCount < 0 ? " · Step count unavailable" : $" · {phaseCount} of {Steps[record.Scenario].Length} steps completed";
            UpdatePhases(record, status, percent, stepIndex);
            AlertText.SetResourceReference(TextBlock.ForegroundProperty,
                IsTerminal(status) || message.TrimStart().StartsWith("ERROR:", StringComparison.OrdinalIgnoreCase) ? "ErrorText" : "WarningText");
            AlertText.Text = alert ?? "";
            if (status == "failed" && record.Scenario is "ad" or "web" or "client") AlertText.Text += "\nGuest disks may remain at F:\\VMS\\Disks.";
            LogText.Text = string.Join(Environment.NewLine, logs.EnumerateArray().Select(x => x.GetString()));
            if (!IsTerminal(status) && !cancellationRequested && state.TryGetProperty("prompt", out JsonElement prompt) && prompt.ValueKind != JsonValueKind.Null)
            {
                string newPromptId = RequiredString(prompt, "id");
                if (promptId != newPromptId)
                {
                    promptId = newPromptId;
                    responseSent = false;
                    PromptInput.Clear();
                }
                PromptText.Text = RequiredString(prompt, "text");
                PromptFields.Visibility = Visibility.Visible;
                SendButton.IsEnabled = !responseSent;
            }
            else
            {
                promptId = null;
                PromptFields.Visibility = Visibility.Collapsed;
                PromptInput.Clear();
            }
            if (!IsTerminal(status)) return;
            if (state.TryGetProperty("blockedByActiveRun", out JsonElement blocked) && blocked.ValueKind == JsonValueKind.True && File.Exists(ActiveRecord))
            {
                RunRecord owner = ReadRecord(ActiveRecord);
                if (owner.RunId != record.RunId) { MonitorRun(owner, true); Poll(); SetNotice("Reconnected to the original active build."); return; }
            }
            if (state.TryGetProperty("updatedAt", out JsonElement updated) && updated.ValueKind == JsonValueKind.String &&
                DateTimeOffset.TryParse(updated.GetString(), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out DateTimeOffset end))
                UpdateElapsed(record, end, true);
            else ElapsedText.Text = "Duration unavailable";
            timer.Stop();
            if (record.Scenario == "bootstrap") bootstrapResult = status;
            activeRun = null;
            SetBusy(false);
            if (restoredRun) StartButton.IsEnabled = false;
            if (status == "failed") SetNotice("The last build failed. Review the error and setup activity before retrying.");
            if (exitAfterStop && status != "failed") ScheduleClose();
        }
        catch (Exception ex) when (IsExpected(ex))
        {
            readFailures++;
            if (readFailures >= 3) SetNotice("Cannot read build progress: " + ex.Message + " The build may still be running; do not restart it. Retrying.");
        }
    }

    private void UpdatePhases(RunRecord record, string status, int percent, int? stepIndex)
    {
        string key = $"{record.Scenario}|{status}|{(stepIndex.HasValue ? stepIndex.Value.ToString(CultureInfo.InvariantCulture) : $"legacy:{percent}")}";
        if (key == phaseKey) return;
        PhaseItems.ItemsSource = PhaseTimeline.Build(Steps[record.Scenario], record.Scenario, status, percent, stepIndex);
        phaseKey = key;
    }

    private void UpdateElapsed(RunRecord record, DateTimeOffset end, bool terminal = false)
    {
        TimeSpan elapsed = end - DateTimeOffset.FromUnixTimeMilliseconds(record.Started);
        if (elapsed < TimeSpan.Zero) { ElapsedText.Text = terminal ? "Duration unavailable" : "Elapsed time unavailable"; return; }
        ElapsedText.Text = $"{(terminal ? "Duration" : "Elapsed")}: {(int)elapsed.TotalHours}h {elapsed.Minutes}m {elapsed.Seconds}s";
    }

    private void CheckCancellation(RunRecord record)
    {
        string path = Path.Combine(RunDirectory(record), "cancel.json");
        if (!File.Exists(path)) return;
        using JsonDocument document = JsonDocument.Parse(File.ReadAllText(path));
        JsonElement root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object || root.EnumerateObject().Count() != 1 || RequiredString(root, "runId") != record.RunId)
            throw new InvalidDataException("Cancellation request does not match the active run.");
        cancellationRequested = true;
        promptId = null;
        PromptFields.Visibility = Visibility.Collapsed;
    }

    private void Send_Click(object sender, RoutedEventArgs e)
    {
        if (activeRun is null || promptId is null) return;
        try
        {
            CheckCancellation(activeRun);
            if (cancellationRequested) return;
            WriteJson(Path.Combine(RunDirectory(activeRun), "response.json"), new { id = promptId, value = PromptInput.Text }, false);
            responseSent = true;
            SendButton.IsEnabled = false;
            SetNotice("Response sent. Waiting for the build to continue.");
        }
        catch (Exception ex) when (IsExpected(ex)) { SetNotice("Could not send the response: " + ex.Message); }
    }

    private void Exit_Click(object sender, RoutedEventArgs e) => Close();

    private void Window_Closing(object? sender, CancelEventArgs e)
    {
        if (inventoryRunning)
        {
            e.Cancel = true;
            SetNotice("Please wait for the VM operation to finish.");
            return;
        }
        if (activeRun is null || allowClose) return;
        e.Cancel = true;
        try
        {
            CheckCancellation(activeRun);
            if (cancellationRequested || !supportsCancellation)
            {
                if (MessageBox.Show(this, "A build may still be running. Exit and reconnect later? A queued stop is not undone.", "Build active", MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes)
                ScheduleClose();
                return;
            }
            MessageBoxResult choice = MessageBox.Show(this, "Stop the build and exit when it stops?\n\nYes: request stop and wait.\nNo: keep it running and exit.\nCancel: stay here.", "Build active", MessageBoxButton.YesNoCancel, MessageBoxImage.Warning);
            if (choice == MessageBoxResult.No) { ScheduleClose(); return; }
            if (choice != MessageBoxResult.Yes) return;
            WriteJson(Path.Combine(RunDirectory(activeRun), "cancel.json"), new { runId = activeRun.RunId }, false);
            cancellationRequested = true;
            exitAfterStop = true;
            promptId = null;
            PromptFields.Visibility = Visibility.Collapsed;
            SetNotice("Stop requested. Waiting for the runner; dismiss any native credential or sign-in dialog.");
            Poll();
        }
        catch (Exception ex) when (IsExpected(ex)) { SetNotice("Could not request or check a stop: " + ex.Message); }
    }

    private void ScheduleClose()
    {
        allowClose = true;
        Dispatcher.BeginInvoke(new Action(Close));
    }

    private void Link_RequestNavigate(object sender, RequestNavigateEventArgs e)
    {
        try { Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true }); }
        catch (Exception ex) when (IsExpected(ex)) { SetNotice("Could not open the link: " + ex.Message); }
        e.Handled = true;
    }

    private void SetNotice(string text)
    {
        NoticeText.Text = text;
        Notice.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void DisableCards()
    {
        BootstrapCard.IsEnabled = AdCard.IsEnabled = WebCard.IsEnabled = ArcCard.IsEnabled = ClientCard.IsEnabled = false;
    }

    private sealed record Scenario(string Name, string Title, string Subtitle, string Description, string File, bool PowerShell7);
    public sealed class InventoryRow(string id, string name, string state, string[] diskPaths)
    {
        public string Id { get; } = id;
        public string Name { get; } = name;
        public string[] DiskPaths { get; } = diskPaths;
        public bool IsSelected { get; set; }
        public string Heading { get; } = $"{name}  ·  {state}  ·  {id}";
        public string Disks { get; } = diskPaths.Length == 0 ? "No attached hard disks reported." : "Attached disks:\n" + string.Join("\n", diskPaths);
    }
    private sealed record RunRecord(
        [property: System.Text.Json.Serialization.JsonPropertyName("runId")] string RunId,
        [property: System.Text.Json.Serialization.JsonPropertyName("scenario")] string Scenario,
        [property: System.Text.Json.Serialization.JsonPropertyName("started")] long Started);
}
