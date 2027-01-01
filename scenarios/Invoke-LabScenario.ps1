[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('bootstrap', 'ad', 'web', 'arc', 'client')][string]$Scenario,
    [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z')][string]$RunId
)

$ErrorActionPreference = 'Stop'
$script:LabStatus = $null
$script:LabStatusPath = $null
$script:LabStatusLogs = [System.Collections.Generic.List[string]]::new()

function Invoke-LabFileOperation {
    param([Parameter(Mandatory)][scriptblock]$Action, [Parameter(Mandatory)][string]$Path)

    for ($attempt = 0; $attempt -lt 100; $attempt++) {
        try { & $Action; return }
        catch {
            $exception = $_.Exception
            while ($exception.InnerException) { $exception = $exception.InnerException }
            $code = $exception.HResult -band 0xffff
            if ($exception -isnot [System.IO.IOException] -or $code -notin 32, 33) { throw }
            if ($attempt -eq 99) {
                throw [System.IO.IOException]::new("Could not update $Path after retrying file-lock contention for 10 seconds. $($exception.Message)", $exception)
            }
            Start-Sleep -Milliseconds 100
        }
    }
}

function Write-LabJsonFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Json)

    $temporaryPath = "$Path.tmp"
    Invoke-LabFileOperation -Path $Path -Action {
        [System.IO.File]::WriteAllText($temporaryPath, $Json, [System.Text.Encoding]::Unicode)
        if ([System.IO.File]::Exists($Path)) {
            if ($env:OS -eq 'Windows_NT') {
                # PowerShell coerces $null to an empty string; Replace needs a real null backup path.
                [System.IO.File]::Replace($temporaryPath, $Path, [NullString]::Value)
            }
            else { [System.IO.File]::Move($temporaryPath, $Path, $true) }
        }
        else { [System.IO.File]::Move($temporaryPath, $Path) }
    }
}

function Write-LabStatus {
    param([Parameter(Mandatory)]$Status)

    $Status.updatedAt = [DateTime]::UtcNow.ToString('o')
    $Status.logs = @($script:LabStatusLogs.ToArray())
    $json = ConvertTo-Json -InputObject $Status -Depth 6
    Write-LabJsonFile -Path $script:LabStatusPath -Json $json
}

function Write-LabFailureStatus {
    param([Parameter(Mandatory)]$Status)

    $failurePath = Join-Path (Split-Path -Parent $script:LabStatusPath) 'failure.json'
    $Status.updatedAt = [DateTime]::UtcNow.ToString('o')
    $Status.logs = @($script:LabStatusLogs.ToArray())
    $json = ConvertTo-Json -InputObject $Status -Depth 6
    Write-LabJsonFile -Path $failurePath -Json $json
}

function Add-LabLog {
    param([AllowEmptyString()][string]$Text)

    if ($null -eq $Text) { return }
    $script:LabStatusLogs.Add($Text)
    while ($script:LabStatusLogs.Count -gt 200) { $script:LabStatusLogs.RemoveAt(0) }
    if ($script:LabStatus) {
        $script:LabStatus.message = $Text
    }
}

function Set-LabProgressState {
    param([string]$ScenarioName, $Event)

    $script:LabStatus.activity = $Event.Activity
    $script:LabStatus.message = $Event.Text
    $stageActivity = @{ bootstrap = 'Lab bootstrap'; ad = 'Active Directory lab'; web = 'IIS and SQL lab'; arc = 'Azure Arc lab'; client = 'Windows 11 client lab' }[$ScenarioName]
    if ($stageActivity -and $Event.Activity -eq $stageActivity -and $Event.Percent -ge 0) {
        $stepCount = @{ bootstrap = 3; ad = 6; web = 7; arc = 4; client = 4 }[$ScenarioName]
        $stepIndex = -1
        $stepMessage = $Event.Text
        if ($Event.Text -match ' \((\d+) of (\d+) stages complete\)$') {
            $stepIndex = [int]$Matches[1]
            $stepCount = [int]$Matches[2]
            $stepMessage = $Event.Text -replace ' \(\d+ of \d+ stages complete\)$', ''
            if ($stepCount -lt 1 -or $stepIndex -gt $stepCount -or
                [int][math]::Floor(100.0 * $stepIndex / $stepCount) -ne $Event.Percent) {
                throw 'The scenario reported inconsistent setup steps.'
            }
        }
        else {
            for ($index = 0; $index -le $stepCount; $index++) {
                if ([int][math]::Floor(100.0 * $index / $stepCount) -eq $Event.Percent) {
                    $stepIndex = $index
                    break
                }
            }
        }
        $script:LabStatus['stepIndex'] = $stepIndex
        $script:LabStatus['stepCount'] = $(if ($stepIndex -ge 0) { $stepCount } else { 0 })
        $script:LabStatus['stepMessage'] = $stepMessage
        if ($ScenarioName -ne 'arc') { $script:LabStatus.percent = $Event.Percent }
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

function Test-LabCancellationRequest {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$RunIdentifier)

    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw 'cancel.json must be a file.' }
    $json = [System.IO.File]::ReadAllText($Path)
    if ($json -cnotmatch '\A\s*\{\s*"runId"\s*:\s*"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})"\s*\}\s*\z') {
        throw 'cancel.json must contain only a runId GUID string.'
    }
    if ($Matches[1] -ine $RunIdentifier) { throw 'cancel.json runId does not match the active run.' }
    return $true
}

function Complete-LabPreStartCancellation {
    $script:LabStatus.status = 'stopping'
    $script:LabStatus.prompt = $null
    $script:LabStatus.message = 'Stopping before the scenario starts.'
    Write-LabStatus $script:LabStatus
    $script:LabStatus.status = 'cancelled'
    $script:LabStatus.message = 'Cancelled before the scenario started. No scenario was launched.'
    Write-LabStatus $script:LabStatus
}

function Test-LabExpectedStopException {
    param([Parameter(Mandatory)][Exception]$Exception)

    while ($Exception -is [System.Management.Automation.MethodInvocationException] -or
        $Exception -is [System.Reflection.TargetInvocationException]) {
        if (-not $Exception.InnerException) { return $false }
        $Exception = $Exception.InnerException
    }
    return ($Exception -is [System.Management.Automation.PipelineStoppedException] -or
        $Exception -is [System.OperationCanceledException])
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
    $vmPrefix = 'LAB'
    if ($fields -contains 'vmPrefix') {
        if ($request.vmPrefix -isnot [string] -or
            $request.vmPrefix -notmatch '\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,7}[a-zA-Z0-9])?\z') {
            throw 'vmPrefix must contain 1-9 letters, digits, or internal hyphens.'
        }
        $vmPrefix = $request.vmPrefix.ToUpperInvariant()
    }
    $dcIp = '172.16.0.5'
    if ($fields -contains 'dcIp') {
        if ($request.dcIp -isnot [string] -or
            $request.dcIp -notmatch '\A172\.16\.0\.(?:[2-9]|10[1-9]|1[1-9][0-9]|2[0-4][0-9]|25[0-4])\z') {
            throw 'dcIp must be in 172.16.0.2-9 or 172.16.0.101-254. Addresses .10-.100 are reserved for DHCP.'
        }
        $dcIp = $request.dcIp
    }
    switch ($ScenarioName) {
        'bootstrap' {
            Assert-LabFields $fields @() 'bootstrap request'
            return @{}
        }
        'ad' {
            Assert-LabFields $fields @('domainName', 'netBiosName', 'memberCount', 'vmPrefix', 'dcIp') 'AD request'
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
            return @{ DomainName = $domainName; NetBiosName = $netBiosName; MemberCount = $memberCount; VmPrefix = $vmPrefix; DcIp = $dcIp }
        }
        { $_ -in 'web', 'client' } {
            $allowed = @('domainName', 'netBiosName', 'vmPrefix', 'dcIp')
            if ($ScenarioName -eq 'client') { $allowed += 'clientCount' }
            Assert-LabFields $fields $allowed "$ScenarioName request"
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
            $parameters = @{ DomainName = $domainName; NetBiosName = $netBiosName; VmPrefix = $vmPrefix; DcIp = $dcIp }
            if ($ScenarioName -eq 'client') {
                $clientCount = 1
                if ($fields -contains 'clientCount') {
                    if (($request.clientCount -isnot [int] -and $request.clientCount -isnot [long]) -or
                        $request.clientCount -lt 1 -or $request.clientCount -gt 2) {
                        throw 'clientCount must be an integer from 1 through 2.'
                    }
                    $clientCount = [int]$request.clientCount
                }
                $parameters.ClientCount = $clientCount
            }
            return $parameters
        }
        'arc' {
            Assert-LabFields $fields @('vmPrefix', 'vmNames') 'Arc request'
            if ($fields -contains 'vmNames') {
                if ($fields -contains 'vmPrefix') { throw 'Choose either vmPrefix or vmNames for Arc, not both.' }
                if ($request.vmNames -isnot [System.Array] -or $request.vmNames.Count -lt 1 -or $request.vmNames.Count -gt 50) {
                    throw 'vmNames must be an array of 1-50 explicit Windows guest names.'
                }
                foreach ($name in $request.vmNames) {
                    if ($name -isnot [string] -or $name -notmatch '\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,13}[a-zA-Z0-9])?\z') {
                        throw 'Each vmNames entry must contain 1-15 letters, digits, or internal hyphens, without wildcards.'
                    }
                }
                if (@($request.vmNames | Sort-Object -Unique).Count -ne $request.vmNames.Count) {
                    throw 'vmNames must not contain duplicate names.'
                }
                return @{ VMName = [string[]]$request.vmNames }
            }
            return @{ VmPrefix = $vmPrefix }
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
    private bool inputCancelled;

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
        string id = Guid.NewGuid().ToString("D").ToLowerInvariant();
        ManualResetEvent signal;
        lock (gate) {
            if (inputCancelled) throw new OperationCanceledException("Scenario input was cancelled.");
            if (String.IsNullOrEmpty(prompt)) prompt = pendingPromptText;
            pendingPromptText = "";
            if (String.IsNullOrEmpty(prompt)) prompt = "Input required";
            activePromptId = id;
            inputValue = null;
            inputError = null;
            signal = new ManualResetEvent(false);
            inputSignal = signal;
            events.Enqueue(new LabHostEvent { Kind = "prompt", Text = prompt ?? "", Id = id });
        }
        eventSignal.Set();
        signal.WaitOne();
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
    public void CancelInput() {
        lock (gate) {
            inputCancelled = true;
            if (inputSignal != null) {
                inputError = new OperationCanceledException("Scenario input was cancelled.");
                inputSignal.Set();
            }
        }
    }
    public void SubmitInput(string id, string value) {
        lock (gate) {
            if (inputCancelled) throw new OperationCanceledException("Scenario input was cancelled.");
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
    // PowerShell Direct formatting queries the host width even without a console.
    public override Size BufferSize { get { return new Size(120, 40); } set { throw new NotSupportedException("The launcher has no resizable console buffer."); } }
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
        stepIndex = -1; stepCount = 0; stepMessage = ''
        message = 'Preparing the scenario runner.'; logs = @(); prompt = $null; processId = $PID
        supportsCancellation = $true
    }
    $mutex = $null
    $mutexOwned = $false
    $activeRecordPath = Join-Path (Split-Path -Parent $runDirectory) 'active-run.json'
    $activeRecordPublished = $false
    $powerShell = $null
    $runspace = $null
    $bridge = $null
    $hostObject = $null
    $async = $null
    $activePrompt = $null
    $cancelPath = Join-Path $runDirectory 'cancel.json'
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
        if (-not $mutexOwned) {
            $script:LabStatus.blockedByActiveRun = $true
            throw 'Another lab scenario is already running on this host.'
        }
        $activeRecord = @{
            runId = $RunIdentifier
            scenario = $ScenarioName
            started = [math]::Floor(([DateTime]::UtcNow - [DateTime]::new(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)).TotalMilliseconds)
        }
        Write-LabJsonFile -Path $activeRecordPath -Json (ConvertTo-Json $activeRecord)
        $activeRecordPublished = $true

        if (Test-LabCancellationRequest -Path $cancelPath -RunIdentifier $RunIdentifier) {
            Complete-LabPreStartCancellation
            return 2
        }
        $requestPath = Join-Path $runDirectory 'request.json'
        if (-not (Test-Path -LiteralPath $requestPath -PathType Leaf)) { throw 'Required request.json is missing.' }
        $requestJson = [System.IO.File]::ReadAllText($requestPath)
        $parameters = ConvertFrom-LabScenarioRequest -Json $requestJson -ScenarioName $ScenarioName

        $scriptFiles = @{
            bootstrap = 'Initialize-Lab.ps1'
            ad = 'Deploy-ADScenario.ps1'
            web = 'Deploy-WebSqlScenario.ps1'
            arc = 'Deploy-ArcScenario.ps1'
            client = 'Deploy-ClientScenario.ps1'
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
            if ($config.useManagedIdentity) { $parameters.UseManagedIdentity = $true }
        }

        $responsePath = Join-Path $runDirectory 'response.json'
        if (Test-Path -LiteralPath $responsePath -PathType Leaf) { Remove-Item -LiteralPath $responsePath -Force }
        Write-LabStatus $script:LabStatus

        if ($ScenarioName -ne 'bootstrap') {
            if (Test-LabCancellationRequest -Path $cancelPath -RunIdentifier $RunIdentifier) {
                Complete-LabPreStartCancellation
                return 2
            }
            $script:LabStatus.message = 'Starting the native Windows credential dialog for the lab guest password.'
            Write-LabStatus $script:LabStatus
            $credential = Read-LabNativeCredential
            if (Test-LabCancellationRequest -Path $cancelPath -RunIdentifier $RunIdentifier) {
                Complete-LabPreStartCancellation
                return 2
            }
            if ($null -eq $credential) {
                $script:LabStatus.status = 'cancelled'
                $script:LabStatus.message = 'Credential entry was cancelled. No scenario was started.'
                Write-LabStatus $script:LabStatus
                return 2
            }
            $parameters.Password = $credential.Password
        }

        Initialize-LabScenarioHostTypes
        $bridge = [LabScenarioBridge]::new()
        $hostObject = [LabScenarioHost]::new($bridge)
        $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($hostObject)
        $runspace.Open()
        $powerShell = [System.Management.Automation.PowerShell]::Create()
        $powerShell.Runspace = $runspace
        [void]$powerShell.AddCommand($scenarioPath)
        foreach ($name in $parameters.Keys) { [void]$powerShell.AddParameter($name, $parameters[$name]) }
        if (Test-LabCancellationRequest -Path $cancelPath -RunIdentifier $RunIdentifier) {
            Complete-LabPreStartCancellation
            return 2
        }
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
        $stopAsync = $null
        $stopRequested = $false
        while (-not $async.IsCompleted -or ($stopAsync -and -not $stopAsync.IsCompleted)) {
            if (-not $stopRequested -and -not $async.IsCompleted -and
                (Test-LabCancellationRequest -Path $cancelPath -RunIdentifier $RunIdentifier)) {
                if (-not $async.IsCompleted) {
                    $script:LabStatus.status = 'stopping'
                    $script:LabStatus.prompt = $null
                    $script:LabStatus.message = 'Stopping the scenario. Guest installers may continue running.'
                    Write-LabStatus $script:LabStatus
                    try {
                        $stopAsync = $powerShell.BeginStop($null, $null)
                    }
                    catch {
                        if (-not ($_.Exception.InnerException -is [System.Management.Automation.InvalidPowerShellStateException] -and
                            $async.IsCompleted -and $powerShell.InvocationStateInfo.State -in @(
                            [System.Management.Automation.PSInvocationState]::Completed,
                            [System.Management.Automation.PSInvocationState]::Failed))) { throw }
                    }
                    if ($stopAsync) {
                        $stopRequested = $true
                        $bridge.CancelInput()
                        $activePrompt = $null
                        $activePromptStarted = $null
                    }
                }
            }
            foreach ($event in $bridge.Drain()) {
                switch ($event.Kind) {
                    'log' { Add-LabLog $event.Text }
                    'progress' {
                        if (-not $stopRequested) { $script:LabStatus.status = 'running' }
                        Set-LabProgressState -ScenarioName $ScenarioName -Event $event
                    }
                    'prompt' {
                        if ($stopRequested) { break }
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
                $errorRecord = $powerShell.Streams.Error[$errorIndex]
                Add-LabLog ("ERROR: " + $errorRecord.ToString())
                if (-not ($stopRequested -and (Test-LabExpectedStopException $errorRecord.Exception))) { $scenarioErrors++ }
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
            if (-not $stopRequested -and $activePrompt -and (Test-Path -LiteralPath $responsePath -PathType Leaf)) {
                $responseDeadline = [DateTime]::UtcNow.AddSeconds(10)
                $response = $null
                $responseError = $null
                $responseInterrupted = $false
                while ($null -eq $response -and [DateTime]::UtcNow -lt $responseDeadline) {
                    if (Test-LabCancellationRequest -Path $cancelPath -RunIdentifier $RunIdentifier) {
                        $responseInterrupted = $true
                        break
                    }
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
                if ($responseInterrupted) { continue }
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
            if (-not $async.IsCompleted -or ($stopAsync -and -not $stopAsync.IsCompleted)) {
                [void]$bridge.WaitForEvent(200)
                if (([DateTime]::UtcNow - $lastHeartbeat).TotalSeconds -ge 1) {
                    if ($stopRequested) {
                        $script:LabStatus.status = 'stopping'
                        $script:LabStatus.prompt = $null
                        $script:LabStatus.message = 'Stopping the scenario. Guest installers may continue running.'
                    }
                    Write-LabStatus $script:LabStatus
                    $lastHeartbeat = [DateTime]::UtcNow
                }
            }
        }
        $stopError = $null
        if ($stopRequested) {
            try { $powerShell.EndStop($stopAsync) }
            catch { $stopError = $_ }
        }
        $invokeError = $null
        try { [void]$powerShell.EndInvoke($async) }
        catch { $invokeError = $_ }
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
            $errorRecord = $powerShell.Streams.Error[$errorIndex]
            Add-LabLog ("ERROR: " + $errorRecord.ToString())
            if (-not ($stopRequested -and (Test-LabExpectedStopException $errorRecord.Exception))) { $scenarioErrors++ }
            $errorIndex++
        }
        foreach ($stream in @(
            @{ Name = 'Warning'; Items = $powerShell.Streams.Warning; Index = $warningIndex },
            @{ Name = 'Verbose'; Items = $powerShell.Streams.Verbose; Index = $verboseIndex },
            @{ Name = 'Debug'; Items = $powerShell.Streams.Debug; Index = $debugIndex }
        )) {
            for ($index = $stream.Index; $index -lt $stream.Items.Count; $index++) {
                Add-LabLog ("$($stream.Name.ToUpperInvariant()): " + $stream.Items[$index].Message)
            }
        }
        $pipelineStopped = $stopRequested -and $powerShell.InvocationStateInfo.State -eq [System.Management.Automation.PSInvocationState]::Stopped
        if ($stopError -and -not ($pipelineStopped -and (Test-LabExpectedStopException $stopError.Exception))) { throw $stopError }
        if ($invokeError -and -not ($pipelineStopped -and (Test-LabExpectedStopException $invokeError.Exception))) { throw $invokeError }
        $stateReason = $powerShell.InvocationStateInfo.Reason
        if ($stateReason -and -not ($pipelineStopped -and (Test-LabExpectedStopException $stateReason))) { throw $stateReason }
        if ($scenarioErrors -gt 0) { throw "Scenario reported $scenarioErrors error(s); it is not marked successful." }
        if ($hostObject.ExitRequested -and $hostObject.ExitCode -ne 0) {
            throw "Scenario requested exit code $($hostObject.ExitCode)."
        }
        if ($pipelineStopped) {
            $script:LabStatus.status = 'cancelled'
            $script:LabStatus.prompt = $null
            $script:LabStatus.message = 'Scenario stopped. Existing guests and disks were retained; guest installers may continue running.'
            Write-LabStatus $script:LabStatus
            return 2
        }
        # HadErrors stays set after handled errors, so on its own it does not mean the scenario failed.
        $scriptExitCode = $runspace.SessionStateProxy.GetVariable('LASTEXITCODE')
        if ($powerShell.HadErrors -and $scriptExitCode) { throw "Scenario exited with code $scriptExitCode." }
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
        if ($bridge) { $bridge.CancelInput() }
        if ($powerShell -and $async -and -not $async.IsCompleted) {
            try { $powerShell.Stop() }
            catch { $message += " Unable to stop the failed scenario pipeline: $($_.Exception.Message)" }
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
        try {
            try {
                if ($powerShell) { $powerShell.Dispose() }
            }
            finally {
                if ($runspace) { $runspace.Dispose() }
            }
        }
        catch {
            $script:LabStatus.status = 'failed'
            $script:LabStatus.prompt = $null
            $script:LabStatus.message = "Could not dispose the scenario pipeline or runspace: $($_.Exception.Message)"
            try { Write-LabStatus $script:LabStatus }
            catch { Write-LabFailureStatus $script:LabStatus }
            throw
        }
        finally {
            try {
                if ($activeRecordPublished) {
                    Invoke-LabFileOperation -Path $activeRecordPath -Action { [System.IO.File]::Delete($activeRecordPath) }
                }
            }
            catch {
                $script:LabStatus.status = 'failed'
                $script:LabStatus.message = "Could not clear the active build record: $($_.Exception.Message)"
                try { Write-LabStatus $script:LabStatus }
                catch { Write-LabFailureStatus $script:LabStatus }
                throw
            }
            finally {
                try {
                    try {
                        if ($mutexOwned -and $mutex) { $mutex.ReleaseMutex() }
                    }
                    finally {
                        if ($mutex) { $mutex.Dispose() }
                    }
                }
                catch {
                    $script:LabStatus.status = 'failed'
                    $script:LabStatus.prompt = $null
                    $script:LabStatus.message = "Could not release the runner mutex: $($_.Exception.Message)"
                    try { Write-LabStatus $script:LabStatus }
                    catch { Write-LabFailureStatus $script:LabStatus }
                    throw
                }
            }
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    exit (Invoke-LabScenarioRunner -ScenarioName $Scenario -RunIdentifier $RunId)
}
