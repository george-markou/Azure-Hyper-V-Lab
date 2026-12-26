[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('ad', 'web', 'arc')][string]$Scenario,
    [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z')][string]$RunId
)

$ErrorActionPreference = 'Stop'
$script:LabStatus = $null
$script:LabStatusPath = $null
$script:LabStatusLogs = [System.Collections.Generic.List[string]]::new()

function Write-LabStatus {
    param([Parameter(Mandatory)]$Status)

    $Status.updatedAt = [DateTime]::UtcNow.ToString('o')
    $Status.logs = @($script:LabStatusLogs.ToArray())
    $json = ConvertTo-Json -InputObject $Status -Depth 6
    $temporaryPath = "$($script:LabStatusPath).tmp"
    [System.IO.File]::WriteAllText($temporaryPath, $json, [System.Text.Encoding]::Unicode)
    if ([System.IO.File]::Exists($script:LabStatusPath)) {
        $replaced = $false
        $lastError = $null
        for ($attempt = 0; $attempt -lt 10 -and -not $replaced; $attempt++) {
            try {
                if ($env:OS -eq 'Windows_NT') {
                    # $null is coerced to an empty string here; File.Replace requires a real null backup path.
                    [System.IO.File]::Replace($temporaryPath, $script:LabStatusPath, [NullString]::Value)
                }
                else {
                    [System.IO.File]::Move($temporaryPath, $script:LabStatusPath, $true)
                }
                $replaced = $true
            }
            catch {
                $lastError = $_
                if ($attempt -lt 9) { Start-Sleep -Milliseconds 100 }
            }
        }
        if (-not $replaced) { throw $lastError }
    }
    else {
        [System.IO.File]::Move($temporaryPath, $script:LabStatusPath)
    }
}

function Write-LabFailureStatus {
    param([Parameter(Mandatory)]$Status)

    $failurePath = Join-Path (Split-Path -Parent $script:LabStatusPath) 'failure.json'
    $temporaryPath = "$failurePath.tmp"
    $Status.updatedAt = [DateTime]::UtcNow.ToString('o')
    $Status.logs = @($script:LabStatusLogs.ToArray())
    $json = ConvertTo-Json -InputObject $Status -Depth 6
    [System.IO.File]::WriteAllText($temporaryPath, $json, [System.Text.Encoding]::Unicode)
    if ([System.IO.File]::Exists($failurePath)) {
        if ($env:OS -eq 'Windows_NT') {
            [System.IO.File]::Replace($temporaryPath, $failurePath, [NullString]::Value)
        }
        else {
            [System.IO.File]::Move($temporaryPath, $failurePath, $true)
        }
    }
    else {
        [System.IO.File]::Move($temporaryPath, $failurePath)
    }
}

function Add-LabLog {
    param([AllowEmptyString()][string]$Text)

    if ($null -eq $Text) { return }
    $script:LabStatusLogs.Add($Text)
    while ($script:LabStatusLogs.Count -gt 200) { $script:LabStatusLogs.RemoveAt(0) }
    if ($script:LabStatus) {
        $script:LabStatus.message = $Text
        Write-LabStatus $script:LabStatus
    }
}

function Set-LabProgressState {
    param([string]$ScenarioName, $Event)

    $script:LabStatus.activity = $Event.Activity
    $script:LabStatus.message = $Event.Text
    $stageActivity = @{ ad = 'Active Directory lab'; web = 'IIS and SQL lab' }[$ScenarioName]
    if ($stageActivity -and $Event.Activity -eq $stageActivity) {
        $script:LabStatus.percent = $Event.Percent
    }
}

function Get-LabJsonFields {
    param([Parameter(Mandatory)]$Value)

    if ($Value -is [System.Array] -or $Value -is [string] -or $Value -is [ValueType]) {
        throw 'JSON input must be an object.'
    }
    @($Value.PSObject.Properties | Where-Object { $_.MemberType -eq 'NoteProperty' } |
        ForEach-Object { $_.Name })
}

function Assert-LabFields {
    param([string[]]$Actual, [string[]]$Allowed, [string]$Source)

    $unknown = @($Actual | Where-Object { $_ -notin $Allowed })
    if ($unknown.Count) { throw "Unknown $Source field(s): $($unknown -join ', ')." }
}

function Test-LabDomainName {
    param([string]$Value)

    if ($Value.Length -gt 253) { return $false }
    $labels = $Value.Split('.')
    if ($labels.Count -lt 2) { return $false }
    foreach ($label in $labels) {
        if ($label.Length -lt 1 -or $label.Length -gt 63 -or
            $label -notmatch '\A[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?\z') { return $false }
    }
    return $true
}

function Test-LabArcConfirmationDeclined {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Response, [string[]]$Logs)

    return ($Response -ine 'yes' -and @($Logs | Where-Object { $_ -ceq 'Stopped. Nothing was changed.' }).Count -gt 0)
}

function ConvertFrom-LabScenarioRequest {
    param([Parameter(Mandatory)][string]$Json, [Parameter(Mandatory)][string]$ScenarioName)

    try { $request = ConvertFrom-Json -InputObject $Json -ErrorAction Stop }
    catch { throw "request.json is not valid JSON: $($_.Exception.Message)" }
    $fields = @(Get-LabJsonFields $request)
    switch ($ScenarioName) {
        'ad' {
            Assert-LabFields $fields @('domainName', 'netBiosName', 'memberCount') 'AD request'
            $domainName = 'corp.lab.internal'
            $netBiosName = 'CORP'
            $memberCount = 2
            if ($fields -contains 'domainName') {
                if ($request.domainName -isnot [string] -or -not (Test-LabDomainName $request.domainName)) {
                    throw 'domainName must be a valid multi-label DNS name.'
                }
                $domainName = $request.domainName
            }
            if ($fields -contains 'netBiosName') {
                if ($request.netBiosName -isnot [string] -or
                    $request.netBiosName -notmatch '\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,13}[a-zA-Z0-9])?\z') {
                    throw 'netBiosName must contain 1-15 letters, digits, or internal hyphens.'
                }
                $netBiosName = $request.netBiosName
            }
            if ($fields -contains 'memberCount') {
                if (($request.memberCount -isnot [int] -and $request.memberCount -isnot [long]) -or
                    $request.memberCount -lt 1 -or $request.memberCount -gt 4) {
                    throw 'memberCount must be an integer from 1 through 4.'
                }
                $memberCount = [int]$request.memberCount
            }
            return @{ DomainName = $domainName; NetBiosName = $netBiosName; MemberCount = $memberCount }
        }
        'web' {
            Assert-LabFields $fields @('domainName', 'netBiosName') 'web request'
            $domainName = 'corp.lab.internal'
            $netBiosName = 'CORP'
            if ($fields -contains 'domainName') {
                if ($request.domainName -isnot [string] -or -not (Test-LabDomainName $request.domainName)) {
                    throw 'domainName must be a valid multi-label DNS name.'
                }
                $domainName = $request.domainName
            }
            if ($fields -contains 'netBiosName') {
                if ($request.netBiosName -isnot [string] -or
                    $request.netBiosName -notmatch '\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,13}[a-zA-Z0-9])?\z') {
                    throw 'netBiosName must contain 1-15 letters, digits, or internal hyphens.'
                }
                $netBiosName = $request.netBiosName
            }
            return @{ DomainName = $domainName; NetBiosName = $netBiosName }
        }
        'arc' {
            Assert-LabFields $fields @() 'Arc request'
            return @{}
        }
    }
}

function Protect-LabRunPath {
    param([Parameter(Mandatory)][string]$Path)

    if (-not $IsWindows -and $env:OS -ne 'Windows_NT') { return }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principals = @(
        $identity.User,
        [Security.Principal.SecurityIdentifier]::new('S-1-5-18'),
        [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    )
    $acl = Get-Acl -LiteralPath $Path
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($rule in @($acl.Access)) { [void]$acl.RemoveAccessRuleAll($rule) }
    foreach ($principal in $principals) {
        $inheritance = if ((Get-Item -LiteralPath $Path).PSIsContainer) {
            [Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
                [Security.AccessControl.InheritanceFlags]::ObjectInherit
        }
        else { [Security.AccessControl.InheritanceFlags]::None }
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            $principal, [Security.AccessControl.FileSystemRights]::FullControl,
            $inheritance, [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow)
        [void]$acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}

function Initialize-LabScenarioHostTypes {
    if ('LabScenarioHost' -as [type]) { return }
    $source = @'
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Runtime.InteropServices;
using System.Security;
using System.Text;
using System.Threading;

public sealed class LabHostEvent {
    public string Kind;
    public string Text;
    public string Activity;
    public int Percent;
    public string Id;
}

public sealed class LabScenarioBridge {
    private readonly Queue<LabHostEvent> events = new Queue<LabHostEvent>();
    private readonly object gate = new object();
    private readonly AutoResetEvent eventSignal = new AutoResetEvent(false);
    private ManualResetEvent inputSignal;
    private string inputValue;
    private Exception inputError;
    private string activePromptId;
    private string pendingPromptText = "";

    public void Log(string text) { Enqueue(new LabHostEvent { Kind = "log", Text = text ?? "" }); }
    public void AppendPromptText(string text) { lock (gate) { pendingPromptText += text ?? ""; } }
    public void Progress(string activity, string text, int percent) {
        Enqueue(new LabHostEvent { Kind = "progress", Activity = activity ?? "", Text = text ?? "", Percent = percent });
    }
    private void Enqueue(LabHostEvent item) { lock (gate) { events.Enqueue(item); } eventSignal.Set(); }
    public LabHostEvent[] Drain() {
        lock (gate) {
            LabHostEvent[] result = events.ToArray();
            events.Clear();
            return result;
        }
    }
    public bool WaitForEvent(int milliseconds) { return eventSignal.WaitOne(milliseconds); }
    public string ReadLine(string prompt) {
        lock (gate) {
            if (String.IsNullOrEmpty(prompt)) prompt = pendingPromptText;
            pendingPromptText = "";
        }
        if (String.IsNullOrEmpty(prompt)) prompt = "Input required";
        string id = Guid.NewGuid().ToString("D").ToLowerInvariant();
        lock (gate) {
            activePromptId = id;
            inputValue = null;
            inputError = null;
            inputSignal = new ManualResetEvent(false);
            events.Enqueue(new LabHostEvent { Kind = "prompt", Text = prompt ?? "", Id = id });
        }
        eventSignal.Set();
        inputSignal.WaitOne();
        lock (gate) {
            string value = inputValue;
            Exception error = inputError;
            inputSignal.Dispose();
            inputSignal = null;
            activePromptId = null;
            if (error != null) throw error;
            return value;
        }
    }
    public void SubmitInput(string id, string value) {
        lock (gate) {
            if (inputSignal == null || activePromptId != id) throw new InvalidOperationException("The prompt is no longer active.");
            inputValue = value;
            inputSignal.Set();
        }
    }
    public void RejectInput(string id, string reason) {
        lock (gate) {
            if (inputSignal == null || activePromptId != id) return;
            inputError = new InvalidOperationException(reason);
            inputSignal.Set();
        }
    }
}

public sealed class LabScenarioRawUI : PSHostRawUserInterface {
    private ConsoleColor foreground = ConsoleColor.Gray;
    private ConsoleColor background = ConsoleColor.Black;
    public override ConsoleColor BackgroundColor { get { return background; } set { background = value; } }
    public override Size BufferSize { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
    public override Coordinates CursorPosition { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
    public override int CursorSize { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
    public override ConsoleColor ForegroundColor { get { return foreground; } set { foreground = value; } }
    public override bool KeyAvailable { get { return false; } }
    public override Coordinates WindowPosition { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
    public override Size WindowSize { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
    public override Size MaxWindowSize { get { throw new NotSupportedException(); } }
    public override Size MaxPhysicalWindowSize { get { throw new NotSupportedException(); } }
    public override string WindowTitle { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
    public override void FlushInputBuffer() { throw new NotSupportedException(); }
    public override BufferCell[,] GetBufferContents(Rectangle rectangle) { throw new NotSupportedException(); }
    public override KeyInfo ReadKey(ReadKeyOptions options) { throw new NotSupportedException(); }
    public override void ScrollBufferContents(Rectangle source, Coordinates destination, Rectangle clip, BufferCell fill) { throw new NotSupportedException(); }
    public override void SetBufferContents(Coordinates origin, BufferCell[,] contents) { throw new NotSupportedException(); }
    public override void SetBufferContents(Rectangle rectangle, BufferCell fill) { throw new NotSupportedException(); }
}

public sealed class LabScenarioUI : PSHostUserInterface {
    private readonly LabScenarioBridge bridge;
    private readonly LabScenarioRawUI raw = new LabScenarioRawUI();
    public LabScenarioUI(LabScenarioBridge value) { bridge = value; }
    public override PSHostRawUserInterface RawUI { get { return raw; } }
    public override void Write(string value) { bridge.AppendPromptText(value); bridge.Log(value); }
    public override void Write(ConsoleColor foregroundColor, ConsoleColor backgroundColor, string value) { bridge.Log(value); }
    public override void WriteLine(string value) { bridge.Log(value); }
    public override void WriteLine() { bridge.Log(""); }
    public override void WriteLine(ConsoleColor foregroundColor, ConsoleColor backgroundColor, string value) { bridge.Log(value); }
    public override void WriteErrorLine(string value) { bridge.Log("ERROR: " + value); }
    public override void WriteDebugLine(string message) { bridge.Log("DEBUG: " + message); }
    public override void WriteVerboseLine(string message) { bridge.Log("VERBOSE: " + message); }
    public override void WriteWarningLine(string message) { bridge.Log("WARNING: " + message); }
    public override void WriteProgress(long sourceId, ProgressRecord record) {
        int percent = record.PercentComplete < 0 || record.PercentComplete > 100 ? -1 : record.PercentComplete;
        bridge.Progress(record.Activity, record.StatusDescription, percent);
    }
    public override string ReadLine() { return bridge.ReadLine(null); }
    public override SecureString ReadLineAsSecureString() { throw new NotSupportedException("Secret input is not supported by the launcher prompt bridge."); }
    public override Dictionary<string, PSObject> Prompt(string caption, string message, Collection<FieldDescription> descriptions) {
        if (descriptions == null || descriptions.Count != 1) throw new NotSupportedException("Only a single non-secret text prompt is supported.");
        FieldDescription field = descriptions[0];
        string typeName = field.ParameterAssemblyFullName ?? "";
        string name = field.Name ?? "";
        if (typeName.IndexOf("SecureString", StringComparison.OrdinalIgnoreCase) >= 0 ||
            name.IndexOf("password", StringComparison.OrdinalIgnoreCase) >= 0 ||
            name.IndexOf("secret", StringComparison.OrdinalIgnoreCase) >= 0 ||
            name.IndexOf("credential", StringComparison.OrdinalIgnoreCase) >= 0) {
            throw new NotSupportedException("Secret input is not supported by the launcher prompt bridge.");
        }
        string prompt = !String.IsNullOrEmpty(message) ? message :
            (!String.IsNullOrEmpty(caption) ? caption :
            (!String.IsNullOrEmpty(field.Label) ? field.Label :
            (!String.IsNullOrEmpty(field.Name) ? field.Name : null)));
        return new Dictionary<string, PSObject> { { field.Name, PSObject.AsPSObject(bridge.ReadLine(prompt)) } };
    }
    public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName) {
        throw new NotSupportedException("Credential prompts from scenario scripts are not supported.");
    }
    public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName, PSCredentialTypes allowedCredentialTypes, PSCredentialUIOptions options) {
        throw new NotSupportedException("Credential prompts from scenario scripts are not supported.");
    }
    public override int PromptForChoice(string caption, string message, Collection<ChoiceDescription> choices, int defaultChoice) {
        throw new NotSupportedException("Choice prompts are not supported by the launcher.");
    }
}

public sealed class LabScenarioHost : PSHost {
    private readonly Guid id = Guid.NewGuid();
    private readonly LabScenarioUI ui;
    private int exitCode;
    private bool exitRequested;
    public LabScenarioHost(LabScenarioBridge bridge) { ui = new LabScenarioUI(bridge); }
    public int ExitCode { get { return exitCode; } }
    public bool ExitRequested { get { return exitRequested; } }
    public override Guid InstanceId { get { return id; } }
    public override string Name { get { return "Azure Hyper-V Lab Scenario Runner"; } }
    public override Version Version { get { return new Version(1, 0); } }
    public override CultureInfo CurrentCulture { get { return CultureInfo.CurrentCulture; } }
    public override CultureInfo CurrentUICulture { get { return CultureInfo.CurrentUICulture; } }
    public override PSHostUserInterface UI { get { return ui; } }
    public override PSObject PrivateData { get { return PSObject.AsPSObject(new object()); } }
    public override void SetShouldExit(int value) { exitCode = value; exitRequested = true; }
    public override void EnterNestedPrompt() { throw new NotSupportedException("Nested PowerShell prompts are not supported."); }
    public override void ExitNestedPrompt() { throw new NotSupportedException("Nested PowerShell prompts are not supported."); }
    public override void NotifyBeginApplication() { }
    public override void NotifyEndApplication() { }
}

public static class LabNativeCredentialDialog {
    private const int CREDUI_FLAGS_ALWAYS_SHOW_UI = 0x00000080;
    private const int CREDUI_FLAGS_DO_NOT_PERSIST = 0x00000002;
    private const int CREDUI_FLAGS_GENERIC_CREDENTIALS = 0x00040000;
    private const int CREDUI_FLAGS_KEEP_USERNAME = 0x00100000;
    public static int PromptFlags {
        get { return CREDUI_FLAGS_ALWAYS_SHOW_UI | CREDUI_FLAGS_DO_NOT_PERSIST |
            CREDUI_FLAGS_GENERIC_CREDENTIALS | CREDUI_FLAGS_KEEP_USERNAME; }
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct CREDUI_INFO {
        public int cbSize;
        public IntPtr hwndParent;
        public string pszMessageText;
        public string pszCaptionText;
        public IntPtr hbmBanner;
    }
    [DllImport("credui.dll", EntryPoint = "CredUIPromptForCredentialsW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int CredUIPromptForCredentials(ref CREDUI_INFO info, string targetName, IntPtr reserved, int authError,
        StringBuilder userName, int userNameMax, StringBuilder password, int passwordMax, ref bool save,
        int flags);
    private static void ClearBuffer(StringBuilder value) {
        if (value == null) return;
        for (int i = 0; i < value.Length; i++) value[i] = '\0';
        value.Clear();
    }
    public static PSCredential Prompt() {
        const int CANCELLED = 1223;
        CREDUI_INFO info = new CREDUI_INFO();
        info.cbSize = Marshal.SizeOf(typeof(CREDUI_INFO));
        info.pszCaptionText = "Azure Hyper-V Lab";
        info.pszMessageText = "Enter the local Administrator password for the lab guests and domain. This is not your Azure host sign-in password.";
        StringBuilder user = new StringBuilder(256);
        user.Append("Administrator");
        StringBuilder password = new StringBuilder(512);
        bool save = false;
        try {
            int result = CredUIPromptForCredentials(ref info, "Azure-Hyper-V-Lab-Guest", IntPtr.Zero, 0,
                user, user.Capacity, password, password.Capacity, ref save, PromptFlags);
            if (result == CANCELLED) return null;
            if (result != 0) {
                throw new InvalidOperationException("The Windows credential dialog failed with error " + result + ".");
            }
            SecureString secure = new SecureString();
            try {
                for (int i = 0; i < password.Length; i++) secure.AppendChar(password[i]);
                secure.MakeReadOnly();
                if (secure.Length == 0) throw new InvalidOperationException("A non-empty guest password is required.");
                return new PSCredential("Administrator", secure);
            }
            catch {
                secure.Dispose();
                throw;
            }
        }
        finally {
            ClearBuffer(user);
            ClearBuffer(password);
        }
    }
}
'@
    Add-Type -TypeDefinition $source -Language CSharp -ErrorAction Stop
}

function Start-LabPowerShellInvocation {
    param(
        [Parameter(Mandatory)][System.Management.Automation.PowerShell]$PowerShell,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Management.Automation.PSDataCollection[System.Management.Automation.PSObject]]$Output
    )

    # Explicit generic calls require PowerShell 7.3; reflection preserves Windows PowerShell support.
    $definition = [System.Management.Automation.PowerShell].GetMethods() |
        Where-Object {
            $_.Name -eq 'BeginInvoke' -and $_.IsGenericMethodDefinition -and
            $_.GetGenericArguments().Length -eq 2 -and $_.GetParameters().Length -eq 2
        } | Select-Object -First 1
    if (-not $definition) { throw 'This PowerShell runtime does not expose the streaming BeginInvoke overload.' }
    $closedDefinition = $definition.MakeGenericMethod([type[]]@(
        [System.Management.Automation.PSObject],
        [System.Management.Automation.PSObject]
    ))
    $arguments = [object[]]::new(2)
    $arguments[0] = $null
    $arguments[1] = $Output
    $async = $closedDefinition.Invoke($PowerShell, $arguments)
    if ($async -isnot [System.IAsyncResult]) { throw 'PowerShell did not return an asynchronous invocation handle.' }
    return $async
}

function Read-LabNativeCredential {
    Initialize-LabScenarioHostTypes
    [LabNativeCredentialDialog]::Prompt()
}

function Invoke-LabScenarioRunner {
    param([Parameter(Mandatory)][string]$ScenarioName, [Parameter(Mandatory)][string]$RunIdentifier)

    $runDirectory = Join-Path (Join-Path $PSScriptRoot 'Runs') $RunIdentifier
    $script:LabStatusPath = Join-Path $runDirectory 'status.json'
    $script:LabStatusLogs.Clear()
    $script:LabStatus = [ordered]@{
        status = 'starting'; percent = -1; activity = $ScenarioName
        message = 'Preparing the scenario runner.'; logs = @(); prompt = $null; processId = $PID
    }
    $mutex = $null
    $mutexOwned = $false
    $powerShell = $null
    $runspace = $null
    $bridge = $null
    $hostObject = $null
    $async = $null
    $activePrompt = $null
    try {
        if (-not (Test-Path -LiteralPath $runDirectory -PathType Container)) {
            throw "Run directory does not exist: $runDirectory."
        }
        Protect-LabRunPath $runDirectory
        foreach ($protectedFile in @('request.json', 'response.json')) {
            $protectedPath = Join-Path $runDirectory $protectedFile
            if (Test-Path -LiteralPath $protectedPath -PathType Leaf) { Protect-LabRunPath $protectedPath }
        }
        $script:LabStatus.message = 'Validating request and prerequisites.'
        Write-LabStatus $script:LabStatus

        $mutexName = if ($env:OS -eq 'Windows_NT') { 'Global\AzureHyperVLab-ScenarioRunner' } else { 'AzureHyperVLab-ScenarioRunner' }
        $mutex = [System.Threading.Mutex]::new($false, $mutexName)
        try { $mutexOwned = $mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] { $mutexOwned = $true }
        if (-not $mutexOwned) { throw 'Another lab scenario is already running on this host.' }

        $requestPath = Join-Path $runDirectory 'request.json'
        if (-not (Test-Path -LiteralPath $requestPath -PathType Leaf)) { throw 'Required request.json is missing.' }
        $requestJson = [System.IO.File]::ReadAllText($requestPath)
        $parameters = ConvertFrom-LabScenarioRequest -Json $requestJson -ScenarioName $ScenarioName

        $scriptFiles = @{
            ad = 'Deploy-ADScenario.ps1'
            web = 'Deploy-WebSqlScenario.ps1'
            arc = 'Deploy-ArcScenario.ps1'
        }
        $scenarioPath = Join-Path $PSScriptRoot $scriptFiles[$ScenarioName]
        if (-not (Test-Path -LiteralPath $scenarioPath -PathType Leaf)) {
            throw "Required scenario script is missing: $scenarioPath."
        }
        if ($ScenarioName -eq 'arc') {
            $configPath = Join-Path $PSScriptRoot 'LabLauncher.config.json'
            if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
                throw 'Required LabLauncher.config.json is missing.'
            }
            try { $config = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($configPath)) -ErrorAction Stop }
            catch { throw "LabLauncher.config.json is invalid: $($_.Exception.Message)" }
            $configFields = @(Get-LabJsonFields $config)
            if ($configFields -notcontains 'useManagedIdentity' -or $config.useManagedIdentity -isnot [bool]) {
                throw 'LabLauncher.config.json must contain a boolean useManagedIdentity value.'
            }
            $parameters.EnableMonitoring = $true
            if ($config.useManagedIdentity) { $parameters.UseManagedIdentity = $true }
        }

        $responsePath = Join-Path $runDirectory 'response.json'
        if (Test-Path -LiteralPath $responsePath -PathType Leaf) { Remove-Item -LiteralPath $responsePath -Force }
        Write-LabStatus $script:LabStatus

        $script:LabStatus.message = 'Starting the native Windows credential dialog for the lab guest password.'
        Write-LabStatus $script:LabStatus
        $credential = Read-LabNativeCredential
        if ($null -eq $credential) {
            $script:LabStatus.status = 'cancelled'
            $script:LabStatus.message = 'Credential entry was cancelled. No scenario was started.'
            Write-LabStatus $script:LabStatus
            return 2
        }
        $parameters.Password = $credential.Password

        Initialize-LabScenarioHostTypes
        $bridge = [LabScenarioBridge]::new()
        $hostObject = [LabScenarioHost]::new($bridge)
        $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($hostObject)
        $runspace.Open()
        $powerShell = [System.Management.Automation.PowerShell]::Create()
        $powerShell.Runspace = $runspace
        [void]$powerShell.AddCommand($scenarioPath)
        foreach ($name in $parameters.Keys) { [void]$powerShell.AddParameter($name, $parameters[$name]) }
        $output = [System.Management.Automation.PSDataCollection[System.Management.Automation.PSObject]]::new()
        $async = Start-LabPowerShellInvocation -PowerShell $powerShell -Output $output
        $script:LabStatus.status = 'running'
        $script:LabStatus.activity = $ScenarioName
        $script:LabStatus.message = 'Scenario started.'
        Write-LabStatus $script:LabStatus

        $outputIndex = 0
        $errorIndex = 0
        $warningIndex = 0
        $verboseIndex = 0
        $debugIndex = 0
        $activePromptStarted = $null
        $lastHeartbeat = [DateTime]::UtcNow
        $confirmationDeclined = $false
        $scenarioErrors = 0
        while (-not $async.IsCompleted) {
            foreach ($event in $bridge.Drain()) {
                switch ($event.Kind) {
                    'log' { Add-LabLog $event.Text }
                    'progress' {
                        $script:LabStatus.status = 'running'
                        Set-LabProgressState -ScenarioName $ScenarioName -Event $event
                        Write-LabStatus $script:LabStatus
                    }
                    'prompt' {
                        if ($event.Text -match '(?i)\b(password|passphrase|secret|credential|token)\b') {
                            $bridge.RejectInput($event.Id, 'Secret prompts are not supported; use the native credential dialog.')
                            throw 'A secret prompt was requested by the scenario; no input was sent.'
                        }
                        $activePrompt = $event.Id
                        $activePromptStarted = [System.Diagnostics.Stopwatch]::StartNew()
                        $script:LabStatus.status = 'waiting'
                        $script:LabStatus.prompt = @{ id = $event.Id; text = $event.Text }
                        $script:LabStatus.message = $event.Text
                        Write-LabStatus $script:LabStatus
                    }
                }
            }
            while ($outputIndex -lt $output.Count) {
                Add-LabLog ([string]$output[$outputIndex])
                $outputIndex++
            }
            while ($errorIndex -lt $powerShell.Streams.Error.Count) {
                Add-LabLog ("ERROR: " + $powerShell.Streams.Error[$errorIndex].ToString())
                $scenarioErrors++
                $errorIndex++
            }
            while ($warningIndex -lt $powerShell.Streams.Warning.Count) {
                Add-LabLog ("WARNING: " + $powerShell.Streams.Warning[$warningIndex].Message)
                $warningIndex++
            }
            while ($verboseIndex -lt $powerShell.Streams.Verbose.Count) {
                Add-LabLog ("VERBOSE: " + $powerShell.Streams.Verbose[$verboseIndex].Message)
                $verboseIndex++
            }
            while ($debugIndex -lt $powerShell.Streams.Debug.Count) {
                Add-LabLog ("DEBUG: " + $powerShell.Streams.Debug[$debugIndex].Message)
                $debugIndex++
            }
            if ($activePrompt -and (Test-Path -LiteralPath $responsePath -PathType Leaf)) {
                $responseDeadline = [DateTime]::UtcNow.AddSeconds(10)
                $response = $null
                $responseError = $null
                while ($null -eq $response -and [DateTime]::UtcNow -lt $responseDeadline) {
                    try {
                        $responseJson = [System.IO.File]::ReadAllText($responsePath)
                        $candidate = ConvertFrom-Json -InputObject $responseJson -ErrorAction Stop
                        $responseFields = @(Get-LabJsonFields $candidate)
                        if ($responseFields.Count -ne 2 -or
                            @($responseFields | Where-Object { $_ -notin @('id', 'value') }).Count -gt 0 -or
                            $candidate.id -isnot [string] -or $candidate.value -isnot [string] -or
                            $candidate.id -ne $activePrompt -or $candidate.value.Length -gt 1024) {
                            throw 'response.json must contain the matching prompt id and a string value of at most 1024 characters.'
                        }
                        $response = $candidate
                    }
                    catch {
                        $responseError = $_
                        Start-Sleep -Milliseconds 250
                    }
                }
                if ($null -eq $response) { throw "Could not read a complete matching response.json within 10 seconds: $($responseError.Exception.Message)" }
                if ($ScenarioName -eq 'arc' -and $response.value -ine 'yes') { $confirmationDeclined = $true }
                Remove-Item -LiteralPath $responsePath -Force
                $bridge.SubmitInput($activePrompt, $response.value)
                $activePrompt = $null
                $activePromptStarted = $null
                $script:LabStatus.status = 'running'
                $script:LabStatus.prompt = $null
                $script:LabStatus.message = 'Input received; scenario continuing.'
                Write-LabStatus $script:LabStatus
            }
            if ($activePromptStarted -and $activePromptStarted.Elapsed.TotalMinutes -ge 30) {
                throw 'The Read-Host prompt timed out after 30 minutes.'
            }
            if (-not $async.IsCompleted) {
                [void]$bridge.WaitForEvent(200)
                if (([DateTime]::UtcNow - $lastHeartbeat).TotalSeconds -ge 1) {
                    Write-LabStatus $script:LabStatus
                    $lastHeartbeat = [DateTime]::UtcNow
                }
            }
        }
        [void]$powerShell.EndInvoke($async)
        foreach ($event in $bridge.Drain()) {
            if ($event.Kind -eq 'log') { Add-LabLog $event.Text }
            elseif ($event.Kind -eq 'progress') {
                Set-LabProgressState -ScenarioName $ScenarioName -Event $event
            }
        }
        while ($outputIndex -lt $output.Count) {
            Add-LabLog ([string]$output[$outputIndex])
            $outputIndex++
        }
        while ($errorIndex -lt $powerShell.Streams.Error.Count) {
            Add-LabLog ("ERROR: " + $powerShell.Streams.Error[$errorIndex].ToString())
            $scenarioErrors++
            $errorIndex++
        }
        foreach ($stream in @(
            @{ Name = 'Warning'; Items = $powerShell.Streams.Warning },
            @{ Name = 'Verbose'; Items = $powerShell.Streams.Verbose },
            @{ Name = 'Debug'; Items = $powerShell.Streams.Debug }
        )) {
            foreach ($item in $stream.Items) { Add-LabLog ("$($stream.Name.ToUpperInvariant()): " + $item.Message) }
        }
        if ($scenarioErrors -gt 0) { throw "Scenario reported $scenarioErrors error(s); it is not marked successful." }
        if ($hostObject.ExitRequested -and $hostObject.ExitCode -ne 0) {
            throw "Scenario requested exit code $($hostObject.ExitCode)."
        }
        if ($powerShell.HadErrors) { throw 'Scenario completed with PowerShell errors.' }
        if ($confirmationDeclined -and (Test-LabArcConfirmationDeclined -Response $response.value -Logs $script:LabStatusLogs.ToArray())) {
            $script:LabStatus.status = 'cancelled'
            $script:LabStatus.prompt = $null
            $script:LabStatus.message = 'Arc confirmation was declined. Nothing was changed.'
            Write-LabStatus $script:LabStatus
            return 2
        }
        $script:LabStatus.status = 'completed'
        $script:LabStatus.percent = 100
        $script:LabStatus.prompt = $null
        $script:LabStatus.message = 'Scenario completed successfully.'
        Write-LabStatus $script:LabStatus
        return 0
    }
    catch {
        $message = $_.Exception.Message
        if ($bridge -and $activePrompt) {
            $bridge.RejectInput($activePrompt, 'The prompt response could not be accepted.')
        }
        if ($powerShell -and $async -and -not $async.IsCompleted) {
            try { $powerShell.Stop() }
            catch { [Console]::Error.WriteLine("Unable to stop the failed scenario pipeline: $($_.Exception.Message)") }
        }
        $script:LabStatusLogs.Add("ERROR: $message")
        while ($script:LabStatusLogs.Count -gt 200) { $script:LabStatusLogs.RemoveAt(0) }
        $script:LabStatus.status = 'failed'
        $script:LabStatus.prompt = $null
        $script:LabStatus.message = $message
        try { Write-LabStatus $script:LabStatus }
        catch {
            $primaryWriteError = $_.Exception.Message
            $script:LabStatus.message = "status.json could not be updated: $primaryWriteError. Runner failure: $message"
            try { Write-LabFailureStatus $script:LabStatus }
            catch {
                [Console]::Error.WriteLine("Unable to publish failure.json: $($_.Exception.Message)")
                [Console]::Error.WriteLine("Unable to publish terminal status.json: $primaryWriteError")
                [Console]::Error.WriteLine("Scenario runner failure: $message")
            }
        }
        return 1
    }
    finally {
        if ($powerShell) { $powerShell.Dispose() }
        if ($runspace) { $runspace.Dispose() }
        if ($mutexOwned -and $mutex) { $mutex.ReleaseMutex() }
        if ($mutex) { $mutex.Dispose() }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    exit (Invoke-LabScenarioRunner -ScenarioName $Scenario -RunIdentifier $RunId)
}
