$ErrorActionPreference = 'Stop'
$runnerPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'scenarios/Invoke-LabScenario.ps1'
$hadScenarioRunsRoot = Test-Path -LiteralPath (Join-Path (Split-Path -Parent $runnerPath) 'Runs')
$tokens = $null
$parseErrors = $null
[System.Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors) | Out-Null
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
. $runnerPath -Scenario ad -RunId '12345678-1234-1234-1234-123456789abc'

$defaults = ConvertFrom-LabScenarioRequest -Json '{}' -ScenarioName ad
if ($defaults.DomainName -ne 'corp.lab.internal' -or $defaults.NetBiosName -ne 'CORP' -or $defaults.MemberCount -ne 2) {
    throw 'AD request defaults did not match the fixed scenario defaults.'
}
$custom = ConvertFrom-LabScenarioRequest -Json '{"domainName":"demo.example","netBiosName":"DEMO","memberCount":4}' -ScenarioName ad
if ($custom.DomainName -ne 'demo.example' -or $custom.NetBiosName -ne 'DEMO' -or $custom.MemberCount -ne 4) {
    throw 'Validated AD request values were not preserved.'
}
$web = ConvertFrom-LabScenarioRequest -Json '{"domainName":"demo.example"}' -ScenarioName web
if ($web.DomainName -ne 'demo.example' -or $web.NetBiosName -ne 'CORP') { throw 'Web request defaults or override failed.' }
if ((ConvertFrom-LabScenarioRequest -Json '{}' -ScenarioName arc).Count -ne 0) { throw 'Arc request must not accept arguments.' }
if (-not (Test-LabArcConfirmationDeclined -Response 'no' -Logs @('Stopped. Nothing was changed.')) -or
    -not (Test-LabArcConfirmationDeclined -Response ' yes' -Logs @('Stopped. Nothing was changed.')) -or
    (Test-LabArcConfirmationDeclined -Response 'YES' -Logs @('Stopped. Nothing was changed.')) -or
    (Test-LabArcConfirmationDeclined -Response 'no' -Logs @('Stopped. Nothing was changed!'))) {
    throw 'Arc decline detection does not mirror PowerShell case-insensitive, untrimmed confirmation semantics.'
}

foreach ($invalid in @(
    '{"command":"whoami"}',
    '{"memberCount":5}',
    '{"memberCount":2.5}',
    '{"domainName":"bad..example"}',
    '{"netBiosName":"BAD-NAME-TOO-LONG"}'
)) {
    $rejected = $false
    try { ConvertFrom-LabScenarioRequest -Json $invalid -ScenarioName ad | Out-Null }
    catch { $rejected = $true }
    if (-not $rejected) { throw "Unsafe or invalid request was accepted: $invalid" }
}
Write-Host 'PASS: request fields are fixed, defaulted, and validated'

$script:LabStatus = [ordered]@{ activity = ''; message = ''; percent = -1 }
Set-LabProgressState ad ([pscustomobject]@{ Activity = 'Active Directory lab'; Text = 'Creating members'; Percent = 33 })
Set-LabProgressState ad ([pscustomobject]@{ Activity = 'Copying files'; Text = 'Guest file copy'; Percent = 99 })
if ($script:LabStatus.percent -ne 33 -or $script:LabStatus.message -ne 'Guest file copy') {
    throw 'Nested cmdlet progress replaced the overall AD stage percentage.'
}
Set-LabProgressState web ([pscustomobject]@{ Activity = 'IIS and SQL lab'; Text = 'Configuring IIS'; Percent = 71 })
if ($script:LabStatus.percent -ne 71) { throw 'IIS/SQL stage progress was not recorded.' }
$script:LabStatus.percent = -1
Set-LabProgressState arc ([pscustomobject]@{ Activity = 'Azure operation'; Text = 'Connecting'; Percent = 100 })
if ($script:LabStatus.percent -ne -1) { throw 'Arc child progress was presented as overall completion.' }
$script:LabStatus = $null
Write-Host 'PASS: only scenario stage progress updates the overall percentage'

$runId = [guid]::NewGuid().ToString('D').ToLowerInvariant()
$runDirectory = Join-Path (Join-Path (Split-Path -Parent $runnerPath) 'Runs') $runId
[void](New-Item -ItemType Directory -Path $runDirectory -Force)
try {
    $script:LabStatusPath = Join-Path $runDirectory 'status.json'
    $script:LabStatusLogs.Clear()
    for ($i = 0; $i -lt 205; $i++) { $script:LabStatusLogs.Add("line-$i") }
    $status = [ordered]@{
        status = 'running'; percent = -1; activity = 'test'
        message = 'heartbeat'; logs = @(); prompt = $null; processId = $PID
    }
    $script:LabStatus = $status
    for ($i = 0; $i -lt 205; $i++) { Add-LabLog "line-$i" }
    Add-LabLog 'Unicode status: Δοκιμή'
    $written = Get-Content -Raw -LiteralPath $script:LabStatusPath | ConvertFrom-Json
    $statusBytes = [System.IO.File]::ReadAllBytes($script:LabStatusPath)
    if ($written.status -ne 'running' -or $written.percent -ne -1 -or
        $written.processId -ne $PID -or $written.logs.Count -ne 200 -or
        $written.logs[0] -ne 'line-6' -or $written.logs[-1] -ne 'Unicode status: Δοκιμή' -or
        $statusBytes[0] -ne 0xff -or $statusBytes[1] -ne 0xfe -or
        -not $written.updatedAt -or
        (Test-Path -LiteralPath "$($script:LabStatusPath).tmp")) {
        throw 'Status fields, atomic replacement, heartbeat, or bounded logs are incorrect.'
    }

    $requestPath = Join-Path $runDirectory 'request.json'
    [System.IO.File]::WriteAllText($requestPath, '{"domainName":"demo.example"}', [System.Text.Encoding]::Unicode)
    $requestJson = [System.IO.File]::ReadAllText($requestPath)
    if ((ConvertFrom-LabScenarioRequest -Json $requestJson -ScenarioName web).DomainName -ne 'demo.example') {
        throw 'UTF-16LE HTA request JSON was not read correctly.'
    }
    $responsePath = Join-Path $runDirectory 'response.json'
    [System.IO.File]::WriteAllText($responsePath, '{"id":"12345678-1234-1234-1234-123456789abc","value":"yes"}', [System.Text.Encoding]::Unicode)
    $response = [System.IO.File]::ReadAllText($responsePath) | ConvertFrom-Json
    if ($response.id -ne '12345678-1234-1234-1234-123456789abc' -or $response.value -ne 'yes') {
        throw 'UTF-16LE HTA response JSON was not read correctly.'
    }

    $originalOS = $env:OS
    try {
        $env:OS = 'Windows_NT'
        $status.message = 'Windows replacement heartbeat'
        Write-LabStatus $status
        $replacedStatus = [System.IO.File]::ReadAllText($script:LabStatusPath) | ConvertFrom-Json
        if ($replacedStatus.message -ne 'Windows replacement heartbeat' -or
            (Test-Path -LiteralPath "$($script:LabStatusPath).tmp")) {
            throw 'The Windows status replacement did not publish the updated heartbeat.'
        }
        $status.status = 'failed'
        $status.message = 'Initial fallback'
        Write-LabFailureStatus $status
        $status.message = 'Updated fallback'
        Write-LabFailureStatus $status
        $fallbackPath = Join-Path $runDirectory 'failure.json'
        $replacedFallback = [System.IO.File]::ReadAllText($fallbackPath) | ConvertFrom-Json
        if ($replacedFallback.message -ne 'Updated fallback' -or
            (Test-Path -LiteralPath "$fallbackPath.tmp")) {
            throw 'The Windows emergency status replacement did not publish its update.'
        }
    }
    finally {
        if ($null -eq $originalOS) { Remove-Item Env:OS -ErrorAction SilentlyContinue }
        else { $env:OS = $originalOS }
    }
}
finally {
    Remove-Item -LiteralPath $runDirectory -Recurse -Force
}
Write-Host 'PASS: status is atomically replaced on both code paths, heartbeated, and retains bounded logs'

$missingRunId = [guid]::NewGuid().ToString('D').ToLowerInvariant()
$missingRun = Join-Path (Join-Path (Split-Path -Parent $runnerPath) 'Runs') $missingRunId
[void](New-Item -ItemType Directory -Path $missingRun -Force)
try {
    $result = Invoke-LabScenarioRunner -ScenarioName ad -RunIdentifier $missingRunId
    $failure = Get-Content -Raw -LiteralPath (Join-Path $missingRun 'status.json') | ConvertFrom-Json
    if ($result -ne 1 -or $failure.status -ne 'failed' -or $failure.message -notmatch 'request.json is missing') {
        throw 'Missing request.json did not produce an explicit terminal failure.'
    }
}
finally {
    Remove-Item -LiteralPath $missingRun -Recurse -Force
}
Write-Host 'PASS: missing required request produces terminal failed status'
$createdScenarioRunsRoot = Join-Path (Split-Path -Parent $runnerPath) 'Runs'
if (-not $hadScenarioRunsRoot -and (Test-Path -LiteralPath $createdScenarioRunsRoot) -and
    -not @(Get-ChildItem -LiteralPath $createdScenarioRunsRoot -Force).Count) {
    Remove-Item -LiteralPath $createdScenarioRunsRoot -Force
}

$blockedRunId = [guid]::NewGuid().ToString('D').ToLowerInvariant()
$blockedRun = Join-Path (Join-Path (Split-Path -Parent $runnerPath) 'Runs') $blockedRunId
[void](New-Item -ItemType Directory -Path $blockedRun -Force)
[void](New-Item -ItemType Directory -Path (Join-Path $blockedRun 'status.json'))
try {
    $result = Invoke-LabScenarioRunner -ScenarioName ad -RunIdentifier $blockedRunId
    $fallbackPath = Join-Path $blockedRun 'failure.json'
    $fallback = [System.IO.File]::ReadAllText($fallbackPath) | ConvertFrom-Json
    if ($result -ne 1 -or $fallback.status -ne 'failed' -or
        $fallback.message -notmatch 'status\.json could not be updated' -or
        $fallback.message -notmatch 'Runner failure') {
        throw 'A primary status write failure did not publish the UTF-16LE failure.json fallback.'
    }
}
finally {
    Remove-Item -LiteralPath $blockedRun -Recurse -Force
    if (-not $hadScenarioRunsRoot -and (Test-Path -LiteralPath $createdScenarioRunsRoot) -and
        -not @(Get-ChildItem -LiteralPath $createdScenarioRunsRoot -Force).Count) {
        Remove-Item -LiteralPath $createdScenarioRunsRoot -Force
    }
}
Write-Host 'PASS: terminal status publication failure falls back to failure.json'

Initialize-LabScenarioHostTypes
$promptFlags = [LabNativeCredentialDialog]::PromptFlags
if (($promptFlags -band 0x00040000) -eq 0 -or
    ($promptFlags -band 0x00080000) -ne 0 -or
    ($promptFlags -band 0x00100000) -eq 0) {
    throw 'Credential dialog flags must use generic credentials and KEEP_USERNAME without USERNAME_TARGET_CREDENTIALS.'
}
$bridge = [LabScenarioBridge]::new()
$hostObject = [LabScenarioHost]::new($bridge)
$runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($hostObject)
$runspace.Open()
try {
    $powerShell = [System.Management.Automation.PowerShell]::Create()
    $powerShell.Runspace = $runspace
    [void]$powerShell.AddScript("Write-Host 'runner-host-log'; Write-Progress -Activity 'synthetic' -Status 'working' -PercentComplete 37; `$answer = Read-Host 'Type yes'; Write-Output `"answer=`$answer`"")
    $output = [System.Management.Automation.PSDataCollection[System.Management.Automation.PSObject]]::new()
    $async = Start-LabPowerShellInvocation -PowerShell $powerShell -Output $output
    $receivedPrompt = $false
    $promptMetadataValid = $true
    $receivedProgress = $false
    $receivedLog = $false
    $hostTestTimer = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $async.IsCompleted) {
        if ($hostTestTimer.Elapsed.TotalSeconds -gt 10) { throw 'Custom host prompt test timed out.' }
        foreach ($event in $bridge.Drain()) {
            if ($event.Kind -eq 'prompt') {
                if ($event.Text -notmatch 'Type yes' -or $event.Id -notmatch '^[0-9a-f-]{36}$') { $promptMetadataValid = $false }
                $bridge.SubmitInput($event.Id, 'yes')
                $receivedPrompt = $true
            }
            if ($event.Kind -eq 'progress' -and $event.Percent -eq 37 -and $event.Activity -eq 'synthetic') { $receivedProgress = $true }
            if ($event.Kind -eq 'log' -and $event.Text -match 'runner-host-log') { $receivedLog = $true }
        }
        if (-not $async.IsCompleted) { [void]$bridge.WaitForEvent(50) }
    }
    [void]$powerShell.EndInvoke($async)
    foreach ($event in $bridge.Drain()) {
        if ($event.Kind -eq 'prompt') { $bridge.SubmitInput($event.Id, 'yes'); $receivedPrompt = $true }
        if ($event.Kind -eq 'progress' -and $event.Percent -eq 37) { $receivedProgress = $true }
        if ($event.Kind -eq 'log' -and $event.Text -match 'runner-host-log') { $receivedLog = $true }
    }
    if (-not $receivedPrompt -or -not $promptMetadataValid -or -not $receivedProgress -or -not $receivedLog -or
        ([string]$output[0]) -ne 'answer=yes' -or $powerShell.Streams.Error.Count) {
        throw "Custom PSHost test failed: prompt=$receivedPrompt metadata=$promptMetadataValid progress=$receivedProgress log=$receivedLog output='$([string]$output[0])' errors=$($powerShell.Streams.Error.Count) details='$($powerShell.Streams.Error -join '; ')' stack='$($powerShell.Streams.Error[0].ScriptStackTrace)'."
    }
    $powerShell.Dispose()

    $powerShell = [System.Management.Automation.PowerShell]::Create()
    $powerShell.Runspace = $runspace
    [void]$powerShell.AddScript("Read-Host -AsSecureString 'Password'")
    try { [void]$powerShell.Invoke() } catch { }
    if (-not $powerShell.HadErrors) { throw 'Secure Read-Host input was not explicitly rejected.' }
    $powerShell.Dispose()
}
finally {
    $runspace.Dispose()
}
Write-Host 'PASS: custom PSHost streams progress, output, and Read-Host; secret prompts fail'

$exitBridge = [LabScenarioBridge]::new()
$exitHost = [LabScenarioHost]::new($exitBridge)
$exitRunspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($exitHost)
$exitRunspace.Open()
try {
    $exitPowerShell = [System.Management.Automation.PowerShell]::Create()
    $exitPowerShell.Runspace = $exitRunspace
    [void]$exitPowerShell.AddScript('exit 7')
    $exitOutput = [System.Management.Automation.PSDataCollection[System.Management.Automation.PSObject]]::new()
    $exitAsync = Start-LabPowerShellInvocation -PowerShell $exitPowerShell -Output $exitOutput
    while (-not $exitAsync.IsCompleted) { [void]$exitBridge.WaitForEvent(50) }
    [void]$exitPowerShell.EndInvoke($exitAsync)
    if (-not $exitHost.ExitRequested -or $exitHost.ExitCode -ne 7) {
        throw 'The custom host did not preserve a nonzero script exit code.'
    }
    $exitPowerShell.Dispose()
}
finally {
    $exitRunspace.Dispose()
}
Write-Host 'PASS: reflective streaming invocation supports PowerShell 5.1 and preserves exit codes'

$integrationRoot = Join-Path $PSScriptRoot ('.runner-integration-' + [guid]::NewGuid().ToString('N').ToLowerInvariant())
[void](New-Item -ItemType Directory -Path $integrationRoot)
$integrationRunner = Join-Path $integrationRoot 'Invoke-LabScenario.ps1'
Copy-Item -LiteralPath $runnerPath -Destination $integrationRunner
$runsRoot = Join-Path $integrationRoot 'Runs'
[void](New-Item -ItemType Directory -Path $runsRoot)

if (-not ('LabRunnerTestResponder' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

public static class LabRunnerTestResponder {
    public static Task Start(string runDirectory) {
        return Task.Run(() => {
            string statusPath = Path.Combine(runDirectory, "status.json");
            string responsePath = Path.Combine(runDirectory, "response.json");
            DateTime deadline = DateTime.UtcNow.AddSeconds(15);
            Regex waiting = new Regex("\"status\"\\s*:\\s*\"waiting\"");
            Regex promptId = new Regex("\"prompt\"\\s*:\\s*\\{[^}]*\"id\"\\s*:\\s*\"([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\"");
            while (DateTime.UtcNow < deadline) {
                if (File.Exists(statusPath)) {
                    try {
                        string status = File.ReadAllText(statusPath);
                        if (waiting.IsMatch(status)) {
                            Match match = promptId.Match(status);
                            if (match.Success) {
                                string id = match.Groups[1].Value;
                                File.WriteAllText(responsePath, "{\"id\":\"" + id + "\"", Encoding.Unicode);
                                Thread.Sleep(350);
                                File.WriteAllText(responsePath, "{\"id\":\"" + id + "\",\"value\":\"no\"}", Encoding.Unicode);
                                return;
                            }
                        }
                    }
                    catch (IOException) { }
                }
                Thread.Sleep(25);
            }
            throw new TimeoutException("Timed out waiting for the runner's file-based Read-Host prompt.");
        });
    }
}
'@ -Language CSharp -ErrorAction Stop
}

function New-IntegrationRun {
    param([string]$ScenarioName, [string]$RequestJson)

    $id = [guid]::NewGuid().ToString('D').ToLowerInvariant()
    $directory = Join-Path $runsRoot $id
    [void](New-Item -ItemType Directory -Path $directory)
    [System.IO.File]::WriteAllText((Join-Path $directory 'request.json'), $RequestJson, [System.Text.Encoding]::Unicode)
    [pscustomobject]@{ Id = $id; Directory = $directory }
}

function Invoke-IntegratedRunner {
    param([string]$ScenarioName, [string]$RunIdentifier, [ValidateSet('password', 'cancel')][string]$CredentialMode, [switch]$RespondToPrompt)

    $runnerScript = @'
param($runnerPath, $scenarioName, $runIdentifier, $credentialMode)
. $runnerPath -Scenario $scenarioName -RunId $runIdentifier
$script:RunnerCredentialMode = $credentialMode
function Read-LabNativeCredential {
    if ($script:RunnerCredentialMode -eq 'cancel') { return $null }
    $secure = ConvertTo-SecureString 'synthetic-test-password' -AsPlainText -Force
    New-Object System.Management.Automation.PSCredential('not-used', $secure)
}
Invoke-LabScenarioRunner -ScenarioName $scenarioName -RunIdentifier $runIdentifier
'@
    $runDirectory = Join-Path $runsRoot $RunIdentifier
    $responder = if ($RespondToPrompt) { [LabRunnerTestResponder]::Start($runDirectory) } else { $null }
    $testRunspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $testRunspace.Open()
    $testPowerShell = [System.Management.Automation.PowerShell]::Create()
    $testPowerShell.Runspace = $testRunspace
    [void]$testPowerShell.AddScript($runnerScript)
    [void]$testPowerShell.AddArgument($integrationRunner)
    [void]$testPowerShell.AddArgument($ScenarioName)
    [void]$testPowerShell.AddArgument($RunIdentifier)
    [void]$testPowerShell.AddArgument($CredentialMode)
    $async = $testPowerShell.BeginInvoke()
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        while (-not $async.IsCompleted) {
            if ($timer.Elapsed.TotalSeconds -gt 20) {
                $testPowerShell.Stop()
                throw 'Integrated runner test timed out.'
            }
            if ($responder -and $responder.IsFaulted) {
                $testPowerShell.Stop()
                throw $responder.Exception.GetBaseException()
            }
            Start-Sleep -Milliseconds 25
        }
        $result = @($testPowerShell.EndInvoke($async))
        if ($testPowerShell.Streams.Error.Count) {
            throw "Integrated runner process errors: $($testPowerShell.Streams.Error -join '; ')"
        }
        if ($responder -and -not $responder.Wait(1000)) { throw 'Arc prompt responder did not finish.' }
        if ($responder -and $responder.IsFaulted) { throw $responder.Exception.GetBaseException() }
        $resultCode = if ($result.Count) { [int]$result[-1] } else { -1 }
        $status = [System.IO.File]::ReadAllText((Join-Path $runDirectory 'status.json')) | ConvertFrom-Json
        return [pscustomobject]@{ ExitCode = $resultCode; Status = $status }
    }
    finally {
        $testPowerShell.Dispose()
        $testRunspace.Dispose()
    }
}

try {
    $markerPath = (Join-Path $integrationRoot 'scenario-started.txt').Replace("'", "''")
    $fakeAd = @'
[CmdletBinding()]
param([string]$DomainName, [string]$NetBiosName, [int]$MemberCount, [securestring]$Password)
if ($Password -isnot [securestring]) { throw 'Password was not passed as a SecureString.' }
Write-Host 'synthetic runner log'
Write-Progress -Activity 'Synthetic AD' -Status 'Provisioning' -PercentComplete 37
Write-Warning 'synthetic warning'
Write-Output 'synthetic output'
exit 0
'@
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ADScenario.ps1'), $fakeAd, (New-Object System.Text.UTF8Encoding($false)))
    $completedRun = New-IntegrationRun 'ad' '{}'
    $completed = Invoke-IntegratedRunner 'ad' $completedRun.Id 'password'
    if ($completed.ExitCode -ne 0 -or $completed.Status.status -ne 'completed' -or
        $completed.Status.percent -ne 100 -or
        @($completed.Status.logs | Where-Object { $_ -match 'synthetic runner log|synthetic warning|synthetic output' }).Count -lt 3) {
        throw 'A synthetic successful scenario did not reach completed with streamed output and progress.'
    }
    Remove-Item -LiteralPath $completedRun.Directory -Recurse -Force

    $cancelScript = "[System.IO.File]::WriteAllText('$markerPath', 'started')"
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ADScenario.ps1'), $cancelScript, (New-Object System.Text.UTF8Encoding($false)))
    $cancelRun = New-IntegrationRun 'ad' '{}'
    $cancelled = Invoke-IntegratedRunner 'ad' $cancelRun.Id 'cancel'
    if ($cancelled.ExitCode -ne 2 -or $cancelled.Status.status -ne 'cancelled' -or (Test-Path -LiteralPath $markerPath)) {
        throw 'Credential dialog cancellation did not stop scenario execution with cancelled status.'
    }
    Remove-Item -LiteralPath $cancelRun.Directory -Recurse -Force

    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ADScenario.ps1'), "throw 'synthetic terminating failure'", (New-Object System.Text.UTF8Encoding($false)))
    $terminatingRun = New-IntegrationRun 'ad' '{}'
    $terminating = Invoke-IntegratedRunner 'ad' $terminatingRun.Id 'password'
    if ($terminating.ExitCode -ne 1 -or $terminating.Status.status -ne 'failed' -or $terminating.Status.message -notmatch 'synthetic terminating failure') {
        throw 'Terminating scenario errors were not reported as failed.'
    }
    Remove-Item -LiteralPath $terminatingRun.Directory -Recurse -Force

    $nonterminatingScript = "Write-Error -Message 'synthetic nonterminating failure' -ErrorAction Continue; Write-Host 'pipeline continued'"
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ADScenario.ps1'), $nonterminatingScript, (New-Object System.Text.UTF8Encoding($false)))
    $nonterminatingRun = New-IntegrationRun 'ad' '{}'
    $nonterminating = Invoke-IntegratedRunner 'ad' $nonterminatingRun.Id 'password'
    if ($nonterminating.ExitCode -ne 1 -or $nonterminating.Status.status -ne 'failed' -or
        -not ($nonterminating.Status.logs -match 'synthetic nonterminating failure')) {
        throw 'Nonterminating scenario errors were incorrectly marked successful.'
    }
    Remove-Item -LiteralPath $nonterminatingRun.Directory -Recurse -Force

    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ADScenario.ps1'), 'exit 7', (New-Object System.Text.UTF8Encoding($false)))
    $nonzeroExitRun = New-IntegrationRun 'ad' '{}'
    $nonzeroExit = Invoke-IntegratedRunner 'ad' $nonzeroExitRun.Id 'password'
    if ($nonzeroExit.ExitCode -ne 1 -or $nonzeroExit.Status.status -ne 'failed') {
        throw "A nonzero script exit was incorrectly marked successful: code=$($nonzeroExit.ExitCode), status=$($nonzeroExit.Status.status), message=$($nonzeroExit.Status.message)"
    }
    Remove-Item -LiteralPath $nonzeroExitRun.Directory -Recurse -Force

    $arcFake = @'
[CmdletBinding()]
param([securestring]$Password, [switch]$EnableMonitoring, [switch]$UseManagedIdentity)
if (-not $EnableMonitoring -or $UseManagedIdentity) { throw 'Arc launcher options were not validated.' }
if (-not $Force -and (Read-Host 'Type yes to continue') -ne 'yes') {
    Write-Host 'Stopped. Nothing was changed.'
    return
}
throw 'The no response should decline Arc confirmation.'
'@
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ArcScenario.ps1'), $arcFake, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'LabLauncher.config.json'), '{"useManagedIdentity":false}', [System.Text.Encoding]::ASCII)
    $arcRun = New-IntegrationRun 'arc' '{}'
    $arcCancelled = Invoke-IntegratedRunner 'arc' $arcRun.Id 'password' -RespondToPrompt
    if ($arcCancelled.ExitCode -ne 2 -or $arcCancelled.Status.status -ne 'cancelled' -or
        $arcCancelled.Status.logs -notcontains 'Stopped. Nothing was changed.') {
        throw 'Arc Read-Host decline did not produce terminal cancelled status.'
    }
    Remove-Item -LiteralPath $arcRun.Directory -Recurse -Force
}
finally {
    Remove-Item -LiteralPath $integrationRoot -Recurse -Force
}
Write-Host 'PASS: runner outcomes cover completed, credential cancellation, terminating/nonterminating errors, and Arc confirmation decline'
