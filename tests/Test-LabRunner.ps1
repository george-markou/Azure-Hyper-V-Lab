$ErrorActionPreference = 'Stop'
$runnerPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'scenarios/Invoke-LabScenario.ps1'
$hadScenarioRunsRoot = Test-Path -LiteralPath (Join-Path (Split-Path -Parent $runnerPath) 'Runs')
$tokens = $null
$parseErrors = $null
[System.Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors) | Out-Null
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
. $runnerPath -Scenario ad -RunId '12345678-1234-1234-1234-123456789abc'

$defaults = ConvertFrom-LabScenarioRequest -Json '{}' -ScenarioName ad
if ((ConvertFrom-LabScenarioRequest -Json '{}' -ScenarioName bootstrap).Count) { throw 'Bootstrap must not accept setup parameters.' }
try { ConvertFrom-LabScenarioRequest -Json '{"command":"whoami"}' -ScenarioName bootstrap; throw 'Bootstrap accepted arbitrary parameters.' }
catch { if ($_.Exception.Message -notlike '*Unknown bootstrap request*') { throw } }
if ($defaults.DomainName -ne 'corp.lab.internal' -or $defaults.NetBiosName -ne 'CORP' -or $defaults.MemberCount -ne 2) {
    throw 'AD request defaults did not match the fixed scenario defaults.'
}
$custom = ConvertFrom-LabScenarioRequest -Json '{"domainName":"demo.example","netBiosName":"DEMO","memberCount":4}' -ScenarioName ad
if ($custom.DomainName -ne 'demo.example' -or $custom.NetBiosName -ne 'DEMO' -or $custom.MemberCount -ne 4) {
    throw 'Validated AD request values were not preserved.'
}
$web = ConvertFrom-LabScenarioRequest -Json '{"domainName":"demo.example"}' -ScenarioName web
if ($web.DomainName -ne 'demo.example' -or $web.NetBiosName -ne 'CORP') { throw 'Web request defaults or override failed.' }
if ((ConvertFrom-LabScenarioRequest -Json '{}' -ScenarioName arc).VmPrefix -ne 'LAB') { throw 'Arc must default to LAB.' }
foreach ($scenario in 'ad', 'web', 'client') {
    $environment = ConvertFrom-LabScenarioRequest -Json '{"vmPrefix":"demo","dcIp":"172.16.0.6"}' -ScenarioName $scenario
    if ($environment.VmPrefix -ne 'DEMO' -or $environment.DcIp -ne '172.16.0.6') { throw 'Environment parameters were not preserved.' }
    for ($octet = 0; $octet -le 256; $octet++) {
        $ip = "172.16.0.$octet"
        $allowed = ($octet -ge 2 -and $octet -le 9) -or ($octet -ge 101 -and $octet -le 254)
        $accepted = $false
        try {
            $result = ConvertFrom-LabScenarioRequest -Json (@{ dcIp = $ip } | ConvertTo-Json -Compress) -ScenarioName $scenario
            $accepted = $result.DcIp -eq $ip
        }
        catch { if ($allowed) { throw } }
        if ($accepted -ne $allowed) { throw "Incorrect DC IP acceptance for $scenario`: $ip" }
    }
    foreach ($invalid in @('{"vmPrefix":""}', '{"vmPrefix":"TENLETTERS"}', '{"vmPrefix":"LAB-"}', '{"dcIp":"172.16.0.10"}', '{"dcIp":6}')) {
        try { ConvertFrom-LabScenarioRequest -Json $invalid -ScenarioName $scenario | Out-Null; throw 'Invalid environment accepted.' }
        catch { if ($_.Exception.Message -eq 'Invalid environment accepted.') { throw } }
    }
}
$client = ConvertFrom-LabScenarioRequest -Json '{"clientCount":2,"domainName":"demo.example","vmPrefix":"demo"}' -ScenarioName client
if ($client.ClientCount -ne 2 -or $client.DomainName -ne 'demo.example' -or $client.VmPrefix -ne 'DEMO' -or
    (ConvertFrom-LabScenarioRequest -Json '{}' -ScenarioName client).ClientCount -ne 1) {
    throw 'Windows client parameters were not defaulted or forwarded correctly.'
}
foreach ($invalid in @('{"clientCount":0}', '{"clientCount":3}', '{"clientCount":1.5}', '{"clientCount":"2"}', '{"clientCount":null}', '{"memberCount":1}')) {
    try { ConvertFrom-LabScenarioRequest -Json $invalid -ScenarioName client | Out-Null; throw 'Invalid client request accepted.' }
    catch { if ($_.Exception.Message -eq 'Invalid client request accepted.') { throw } }
}
$arcNames = ConvertFrom-LabScenarioRequest -Json '{"vmNames":["DEMO-SRV01","OTHER-WEB01"]}' -ScenarioName arc
if (($arcNames.VMName -join ',') -ne 'DEMO-SRV01,OTHER-WEB01' -or $arcNames.ContainsKey('VmPrefix')) {
    throw 'Arc explicit names were not forwarded independently of prefix.'
}
foreach ($invalid in @('{"vmNames":[]}', '{"vmNames":"LAB-SRV01"}', '{"vmNames":["LAB-*"]}', '{"vmNames":["LAB-SRV01","lab-srv01"]}', '{"vmNames":["LAB-SRV01"],"vmPrefix":"LAB"}', '{"dcIp":"172.16.0.6"}')) {
    try { ConvertFrom-LabScenarioRequest -Json $invalid -ScenarioName arc | Out-Null; throw 'Invalid Arc targeting accepted.' }
    catch { if ($_.Exception.Message -eq 'Invalid Arc targeting accepted.') { throw } }
}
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
if ($script:LabStatus.stepIndex -ne 2 -or $script:LabStatus.stepCount -ne 6 -or $script:LabStatus.stepMessage -ne 'Creating members') {
    throw 'Nested progress replaced the root setup step.'
}
Add-LabLog 'Last error: The credential is invalid.'
if ($script:LabStatus.stepMessage -ne 'Creating members') { throw 'A retry log replaced the root setup step.' }
Set-LabProgressState ad ([pscustomobject]@{ Activity = 'Active Directory lab'; Text = 'Adding sample users (5 of 6 stages complete)'; Percent = 83 })
if ($script:LabStatus.stepIndex -ne 5 -or $script:LabStatus.stepMessage -ne 'Adding sample users') {
    throw 'Explicit setup steps or clean root messages were not recorded.'
}
Set-LabProgressState ad ([pscustomobject]@{ Activity = 'Active Directory lab'; Text = ''; Percent = -1 })
if ($script:LabStatus.stepIndex -ne 5 -or $script:LabStatus.percent -ne 83) {
    throw 'A completed progress record erased the verified setup boundary.'
}
Set-LabProgressState ad ([pscustomobject]@{ Activity = 'Active Directory lab'; Text = 'Unknown boundary'; Percent = 37 })
if ($script:LabStatus.stepIndex -ne -1 -or $script:LabStatus.stepCount -ne 0) {
    throw 'Unrecognized stage percentages were rounded into completed steps.'
}
$rejected = $false
try { Set-LabProgressState ad ([pscustomobject]@{ Activity = 'Active Directory lab'; Text = 'Incorrect boundary (5 of 6 stages complete)'; Percent = 33 }) }
catch { $rejected = $true }
if (-not $rejected) { throw 'Inconsistent root setup progress was accepted.' }
Set-LabProgressState web ([pscustomobject]@{ Activity = 'IIS and SQL lab'; Text = 'Configuring IIS'; Percent = 71 })
if ($script:LabStatus.percent -ne 71) { throw 'IIS/SQL stage progress was not recorded.' }
Set-LabProgressState client ([pscustomobject]@{ Activity = 'Windows 11 client lab'; Text = 'Joining clients (3 of 4 stages complete)'; Percent = 75 })
if ($script:LabStatus.percent -ne 75 -or $script:LabStatus.stepIndex -ne 3 -or $script:LabStatus.stepCount -ne 4) {
    throw 'Windows client progress was not recorded correctly.'
}
Set-LabProgressState bootstrap ([pscustomobject]@{ Activity = 'Lab bootstrap'; Text = 'Preparing base disk'; Percent = 33 })
Set-LabProgressState bootstrap ([pscustomobject]@{ Activity = 'Downloading evaluation ISO'; Text = '80% downloaded'; Percent = 80 })
if ($script:LabStatus.percent -ne 33) { throw 'Bootstrap child progress overwrote the completed-step percentage.' }
if ($script:LabStatus.stepIndex -ne 1 -or $script:LabStatus.stepCount -ne 3 -or $script:LabStatus.stepMessage -ne 'Preparing base disk') {
    throw 'Bootstrap child download progress replaced the root setup step.'
}
$script:LabStatus.percent = -1
Set-LabProgressState arc ([pscustomobject]@{ Activity = 'Azure operation'; Text = 'Connecting'; Percent = 100 })
if ($script:LabStatus.percent -ne -1) { throw 'Arc child progress was presented as overall completion.' }
Set-LabProgressState arc ([pscustomobject]@{ Activity = 'Azure Arc lab'; Text = 'Connecting guests (2 of 4 stages complete)'; Percent = 50 })
if ($script:LabStatus.percent -ne -1 -or $script:LabStatus.stepIndex -ne 2 -or $script:LabStatus.stepCount -ne 4) {
    throw 'Arc setup boundaries must be recorded without an overall percentage.'
}
$script:LabStatus = $null
Write-Host 'PASS: only scenario stage progress updates the overall percentage'

Add-Type -TypeDefinition @'
using System;
using System.IO;
public static class LabFileLockTest
{
    public static int Attempts;
    public static int Failures;
    public static int ErrorCode;
    public static void Replace(string source, string destination)
    {
        Attempts++;
        if (Attempts <= Failures)
            throw new IOException("Synthetic file contention", ErrorCode);
        File.Replace(source, destination, null);
    }
}
'@
& {
    $directory = Join-Path ([System.IO.Path]::GetTempPath()) ("lab-file-lock-" + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $directory)
    $destination = Join-Path $directory 'status.json'
    $temporary = "$destination.tmp"
    $script:lockRetryDelays = 0
    function Start-Sleep {
        param($Milliseconds)
        if ($Milliseconds -ne 100) { throw 'Unexpected file-lock retry interval.' }
        $script:lockRetryDelays++
    }
    try {
        foreach ($code in -2147024864, -2147024863) {
            [System.IO.File]::WriteAllText($destination, '{"message":"old"}', [System.Text.Encoding]::Unicode)
            [System.IO.File]::WriteAllText($temporary, '{"message":"new"}', [System.Text.Encoding]::Unicode)
            [LabFileLockTest]::Attempts = 0
            [LabFileLockTest]::Failures = 14
            [LabFileLockTest]::ErrorCode = $code
            $script:lockRetryDelays = 0
            Invoke-LabFileOperation -Path $destination -Action { [LabFileLockTest]::Replace($temporary, $destination) }
            if ([LabFileLockTest]::Attempts -ne 15 -or $script:lockRetryDelays -ne 14 -or
                ([System.IO.File]::ReadAllText($destination) | ConvertFrom-Json).message -ne 'new') {
                throw 'Transient sharing/lock errors did not retry beyond the old one-second window and publish the status.'
            }
        }
        [System.IO.File]::WriteAllText($temporary, '{"message":"newer"}', [System.Text.Encoding]::Unicode)
        [LabFileLockTest]::Attempts = 0
        [LabFileLockTest]::Failures = 1000
        [LabFileLockTest]::ErrorCode = -2147024864
        $script:lockRetryDelays = 0
        try { Invoke-LabFileOperation -Path $destination -Action { [LabFileLockTest]::Replace($temporary, $destination) }; throw 'Permanent lock accepted.' }
        catch { if ($_.Exception.Message -notlike '*after retrying file-lock contention for 10 seconds*') { throw } }
        if ([LabFileLockTest]::Attempts -ne 100 -or $script:lockRetryDelays -ne 99 -or
            ([System.IO.File]::ReadAllText($destination) | ConvertFrom-Json).message -ne 'new') {
            throw 'Permanent lock retries were not bounded or corrupted the previous status.'
        }
        [LabFileLockTest]::Attempts = 0
        [LabFileLockTest]::ErrorCode = -2147024891
        $script:lockRetryDelays = 0
        try { Invoke-LabFileOperation -Path $destination -Action { [LabFileLockTest]::Replace($temporary, $destination) }; throw 'Access failure accepted.' }
        catch { if ($_.Exception.Message -notlike '*Synthetic file contention*') { throw } }
        if ([LabFileLockTest]::Attempts -ne 1 -or $script:lockRetryDelays) { throw 'A non-lock error was incorrectly retried.' }
    }
    finally { Remove-Item -LiteralPath $directory -Recurse -Force }
}
Write-Host 'PASS: wrapped .NET file-lock errors retry, persistent locks fail explicitly, and unrelated errors fail immediately'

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
    if (Test-Path -LiteralPath $script:LabStatusPath) { throw 'Log entries triggered unbatched status-file writes.' }
    Write-LabStatus $status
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
    [void]$powerShell.AddScript(@'
$ErrorActionPreference = 'Stop'
$width = $Host.UI.RawUI.BufferSize.Width
if ($width -le 0) { throw 'The launcher did not provide a formatting width.' }
$formatted = [pscustomobject]@{ Guest = 'MAG-SRV01'; Status = 'Connected' } | Format-Table | Out-String
if ($formatted -notmatch 'MAG-SRV01' -or $formatted -notmatch 'Connected') { throw 'Host-sized formatting lost the agent output.' }
Write-Output 'host-formatting-ok'
'@)
    $formatOutput = @($powerShell.Invoke())
    if ($powerShell.HadErrors -or $formatOutput.Count -ne 1 -or [string]$formatOutput[0] -ne 'host-formatting-ok') {
        throw "Custom PSHost formatting failed: $($powerShell.Streams.Error -join '; ')."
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
Write-Host 'PASS: custom PSHost streams progress, formats guest output, and reads prompts; secret prompts fail'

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
    public sealed class StopObservation {
        public bool SawStopping;
        public bool StoppingSupportsCancellation;
        public bool ActiveSupportsCancellation;
        public bool UsedPromptFallback;
    }

    public static Task<StopObservation> StartStop(string runDirectory, string runId, string markerPath, bool waitForPrompt, string payload) {
        return Task.Run(() => {
            string statusPath = Path.Combine(runDirectory, "status.json");
            string ownerPath = Path.Combine(Directory.GetParent(runDirectory).FullName, "active-run.json");
            string cancelPath = Path.Combine(runDirectory, "cancel.json");
            string responsePath = Path.Combine(runDirectory, "response.json");
            Regex waiting = new Regex("\"status\"\\s*:\\s*\"waiting\"");
            Regex promptId = new Regex("\"prompt\"\\s*:\\s*\\{[^}]*\"id\"\\s*:\\s*\"([0-9a-f-]{36})\"");
            Regex stopping = new Regex("\"status\"\\s*:\\s*\"stopping\"");
            Regex supportsCancellation = new Regex("\"supportsCancellation\"\\s*:\\s*true");
            Regex terminal = new Regex("\"status\"\\s*:\\s*\"(cancelled|failed|completed)\"");
            Regex owner = new Regex("\"runId\"\\s*:\\s*\"" + Regex.Escape(runId) + "\"", RegexOptions.IgnoreCase);
            DateTime deadline = DateTime.UtcNow.AddSeconds(15);
            DateTime startedAt = DateTime.UtcNow;
            DateTime publishedAt = DateTime.MaxValue;
            string prompt = null;
            StopObservation observation = new StopObservation();
            bool published = false;
            while (DateTime.UtcNow < deadline) {
                try {
                    string status = File.Exists(statusPath) ? File.ReadAllText(statusPath) : "";
                    if (waitForPrompt && waiting.IsMatch(status) && promptId.IsMatch(status))
                        prompt = promptId.Match(status).Groups[1].Value;
                    if (!published && File.Exists(ownerPath) && owner.IsMatch(File.ReadAllText(ownerPath)) &&
                        (waitForPrompt ? waiting.IsMatch(status) && promptId.IsMatch(status) : File.Exists(markerPath))) {
                        observation.ActiveSupportsCancellation = supportsCancellation.IsMatch(status);
                        File.WriteAllText(cancelPath + ".tmp", payload, Encoding.Unicode);
                        File.Move(cancelPath + ".tmp", cancelPath);
                        publishedAt = DateTime.UtcNow;
                        published = true;
                    }
                    if (published) {
                        if (stopping.IsMatch(status)) {
                            observation.SawStopping = true;
                            if (supportsCancellation.IsMatch(status)) observation.StoppingSupportsCancellation = true;
                        }
                        if (terminal.IsMatch(status)) return observation;
                    }
                    else if (terminal.IsMatch(status)) {
                        throw new InvalidOperationException("Runner finished before the cancellation request could be published.");
                    }
                    if (prompt != null && !observation.UsedPromptFallback &&
                        DateTime.UtcNow.Subtract(published ? publishedAt : startedAt).TotalSeconds > 6) {
                        File.WriteAllText(responsePath, "{\"id\":\"" + prompt + "\",\"value\":\"fallback\"}", Encoding.Unicode);
                        observation.UsedPromptFallback = true;
                    }
                }
                catch (IOException) { }
                Thread.Sleep(10);
            }
            throw new TimeoutException("Timed out publishing or observing a cancellation request.");
        });
    }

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
    param([string]$ScenarioName, [string]$RunIdentifier, [ValidateSet('password', 'cancel', 'forbidden')][string]$CredentialMode, [switch]$RespondToPrompt,
        [string]$StopAfterMarker, [switch]$StopAtPrompt, [string]$StopPayload)

    $runnerScript = @'
param($runnerPath, $scenarioName, $runIdentifier, $credentialMode)
. $runnerPath -Scenario $scenarioName -RunId $runIdentifier
$script:RunnerCredentialMode = $credentialMode
function Read-LabNativeCredential {
    [System.IO.File]::WriteAllText((Join-Path (Join-Path (Join-Path (Split-Path -Parent $runnerPath) 'Runs') $runIdentifier) 'credential-requested.txt'), 'requested')
    if ($script:RunnerCredentialMode -eq 'forbidden') { throw 'Cancellation should precede the credential request.' }
    if ($scenarioName -eq 'bootstrap') { throw 'Bootstrap must not request credentials.' }
    if ($script:RunnerCredentialMode -eq 'cancel') { return $null }
    $secure = ConvertTo-SecureString 'synthetic-test-password' -AsPlainText -Force
    New-Object System.Management.Automation.PSCredential('not-used', $secure)
}
Invoke-LabScenarioRunner -ScenarioName $scenarioName -RunIdentifier $runIdentifier
'@
    $runDirectory = Join-Path $runsRoot $RunIdentifier
    $responder = if ($RespondToPrompt) { [LabRunnerTestResponder]::Start($runDirectory) }
        elseif ($StopAfterMarker -or $StopAtPrompt) {
            [LabRunnerTestResponder]::StartStop($runDirectory, $RunIdentifier, $StopAfterMarker, [bool]$StopAtPrompt, $StopPayload)
        } else { $null }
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
        $stopObservation = if ($StopAfterMarker -or $StopAtPrompt) { $responder.Result } else { $null }
        return [pscustomobject]@{ ExitCode = $resultCode; Status = $status; StopObservation = $stopObservation }
    }
    finally {
        $testPowerShell.Dispose()
        $testRunspace.Dispose()
    }
}

function Assert-IntegrationRunReleased {
    param($Run)
    if (Test-Path -LiteralPath (Join-Path $runsRoot 'active-run.json')) {
        throw 'A stopped runner retained its active ownership record.'
    }
    foreach ($json in Get-ChildItem -LiteralPath $Run.Directory -Filter '*.json' -File) {
        if ([System.IO.File]::ReadAllText($json.FullName) -match 'synthetic-test-password') {
            throw "A native credential secret was written to $($json.Name)."
        }
    }
}

try {
    $fakeBootstrap = @'
[CmdletBinding()]
param()
Write-Progress -Activity 'Lab bootstrap' -Status 'Preparing base disk' -PercentComplete 33
Write-Host 'synthetic bootstrap completed'
'@
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Initialize-Lab.ps1'), $fakeBootstrap)
    $bootstrapRun = New-IntegrationRun 'bootstrap' '{}'
    $bootstrapResult = Invoke-IntegratedRunner 'bootstrap' $bootstrapRun.Id 'cancel'
    if ($bootstrapResult.ExitCode -ne 0 -or $bootstrapResult.Status.status -ne 'completed' -or
        $bootstrapResult.Status.logs -notcontains 'synthetic bootstrap completed') {
        throw 'Bootstrap failed to complete without configuration or a password.'
    }
    Remove-Item -LiteralPath $bootstrapRun.Directory -Recurse -Force
    $markerPath = (Join-Path $integrationRoot 'scenario-started.txt').Replace("'", "''")
    $fakeAd = @'
[CmdletBinding()]
param([string]$DomainName, [string]$NetBiosName, [int]$MemberCount, [securestring]$Password, [string]$VmPrefix, [string]$DcIp)
if ($VmPrefix -ne 'DEMO' -or $DcIp -ne '172.16.0.6') { throw 'Environment parameters were not passed to the scenario.' }
if ($Password -isnot [securestring]) { throw 'Password was not passed as a SecureString.' }
$owner = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Runs/active-run.json') | ConvertFrom-Json
if ($owner.scenario -ne 'ad' -or $owner.runId -notmatch '^[0-9a-f-]{36}$') { throw 'The runner did not publish its active owner.' }
Write-Host 'synthetic runner log'
Write-Progress -Activity 'Synthetic AD' -Status 'Provisioning' -PercentComplete 37
Write-Warning 'synthetic warning'
Write-Output 'synthetic output'
exit 0
'@
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ADScenario.ps1'), $fakeAd, (New-Object System.Text.UTF8Encoding($false)))
    $completedRun = New-IntegrationRun 'ad' '{"vmPrefix":"demo","dcIp":"172.16.0.6"}'
    $completed = Invoke-IntegratedRunner 'ad' $completedRun.Id 'password'
    if ($completed.ExitCode -ne 0 -or $completed.Status.status -ne 'completed' -or $completed.Status.supportsCancellation -ne $true -or
        $completed.Status.percent -ne 100 -or
        @($completed.Status.logs | Where-Object { $_ -match 'synthetic runner log|synthetic warning|synthetic output' }).Count -lt 3) {
        throw 'A synthetic successful scenario did not reach completed with streamed output and progress.'
    }
    $activeRecordPath = Join-Path $runsRoot 'active-run.json'
    if (Test-Path -LiteralPath $activeRecordPath) { throw 'A finished runner retained its active ownership record.' }
    Remove-Item -LiteralPath $completedRun.Directory -Recurse -Force

    $lockName = if ($env:OS -eq 'Windows_NT') { 'Global\AzureHyperVLab-ScenarioRunner' } else { 'AzureHyperVLab-ScenarioRunner' }
    $ownerLock = [System.Threading.Mutex]::new($false, $lockName)
    $ownerAcquired = $ownerLock.WaitOne(0)
    if (-not $ownerAcquired) { throw 'Could not acquire the isolated runner test lock.' }
    $ownerRecord = '{"runId":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","scenario":"ad","started":1760000000000}'
    [System.IO.File]::WriteAllText($activeRecordPath, $ownerRecord, [System.Text.Encoding]::Unicode)
    try {
        $rejectedRun = New-IntegrationRun 'web' '{}'
        $rejected = Invoke-IntegratedRunner 'web' $rejectedRun.Id 'password'
        if ($rejected.ExitCode -ne 1 -or $rejected.Status.status -ne 'failed' -or
            $rejected.Status.blockedByActiveRun -ne $true -or
            [System.IO.File]::ReadAllText($activeRecordPath) -ne $ownerRecord) {
            throw 'The rejected runner changed the active owner or did not report the build lock.'
        }
        Remove-Item -LiteralPath $rejectedRun.Directory -Recurse -Force
    }
    finally {
        $ownerLock.ReleaseMutex()
        $ownerLock.Dispose()
        Remove-Item -LiteralPath $activeRecordPath -Force
    }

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

    $handledScript = @'
Get-Item -LiteralPath (Join-Path $PSScriptRoot 'missing') -ErrorAction SilentlyContinue
try { Get-Item -LiteralPath (Join-Path $PSScriptRoot 'missing') -ErrorAction Stop } catch { Write-Host 'guest not ready, retrying' }
'@
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ADScenario.ps1'), $handledScript, (New-Object System.Text.UTF8Encoding($false)))
    $handledRun = New-IntegrationRun 'ad' '{}'
    $handled = Invoke-IntegratedRunner 'ad' $handledRun.Id 'password'
    if ($handled.ExitCode -ne 0 -or $handled.Status.status -ne 'completed') {
        throw "Errors the scenario handled marked the run as failed: $($handled.Status.message)"
    }
    Remove-Item -LiteralPath $handledRun.Directory -Recurse -Force

    $arcFake = @'
[CmdletBinding()]
param([securestring]$Password, [switch]$EnableMonitoring, [switch]$UseManagedIdentity, [string]$VmPrefix, [string[]]$VMName)
if ($EnableMonitoring -or $UseManagedIdentity) { throw 'Arc launcher must leave monitoring disabled and respect identity configuration.' }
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

    $queuedMarker = Join-Path $integrationRoot 'queued-started.txt'
    $queuedScript = "[System.IO.File]::WriteAllText('$($queuedMarker.Replace("'", "''"))', 'started')"
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ADScenario.ps1'), $queuedScript)
    $queuedRun = New-IntegrationRun 'ad' '{}'
    $queuedCancel = Join-Path $queuedRun.Directory 'cancel.json'
    [System.IO.File]::WriteAllText("$queuedCancel.tmp", ('{"runId":"' + $queuedRun.Id + '"}'), [System.Text.Encoding]::Unicode)
    [System.IO.File]::Move("$queuedCancel.tmp", $queuedCancel)
    $queued = Invoke-IntegratedRunner 'ad' $queuedRun.Id 'forbidden'
    if ($queued.ExitCode -ne 2 -or $queued.Status.status -ne 'cancelled' -or $queued.Status.supportsCancellation -ne $true -or
        (Test-Path -LiteralPath $queuedMarker) -or
        (Test-Path -LiteralPath (Join-Path $queuedRun.Directory 'credential-requested.txt'))) {
        throw 'A queued cancellation did not skip credentials and scenario execution.'
    }
    Assert-IntegrationRunReleased $queuedRun
    Remove-Item -LiteralPath $queuedRun.Directory -Recurse -Force

    $startMarker = Join-Path $integrationRoot 'bootstrap-started.txt'
    $cleanupMarker = Join-Path $integrationRoot 'bootstrap-cleaned.txt'
    $completionMarker = Join-Path $integrationRoot 'bootstrap-completed.txt'
    $guestSentinel = Join-Path $integrationRoot 'existing-guest.txt'
    $diskSentinel = Join-Path $integrationRoot 'existing-disk.txt'
    [System.IO.File]::WriteAllText($guestSentinel, 'existing guest')
    [System.IO.File]::WriteAllText($diskSentinel, 'existing disk')
    $fakeStoppingBootstrap = @'
[CmdletBinding()]
param()
try {
    [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot 'bootstrap-started.txt'), 'started')
    $deadline = [DateTime]::UtcNow.AddSeconds(8)
    while ([DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 50 }
    [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot 'bootstrap-completed.txt'), 'completed')
}
finally {
    [System.Threading.Thread]::Sleep(400)
    [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot 'bootstrap-cleaned.txt'), 'cleaned')
}
'@
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Initialize-Lab.ps1'), $fakeStoppingBootstrap)
    $runningRun = New-IntegrationRun 'bootstrap' '{}'
    $running = Invoke-IntegratedRunner 'bootstrap' $runningRun.Id 'forbidden' -StopAfterMarker $startMarker -StopPayload ('{"runId":"' + $runningRun.Id + '"}')
    if ($running.ExitCode -ne 2 -or $running.Status.status -ne 'cancelled' -or $running.Status.supportsCancellation -ne $true -or
        -not $running.StopObservation.ActiveSupportsCancellation -or -not $running.StopObservation.SawStopping -or
        -not $running.StopObservation.StoppingSupportsCancellation -or
        -not (Test-Path -LiteralPath $cleanupMarker) -or (Test-Path -LiteralPath $completionMarker) -or
        -not (Test-Path -LiteralPath $guestSentinel) -or -not (Test-Path -LiteralPath $diskSentinel)) {
        throw 'Stopping Bootstrap did not expose stopping, run finally, and prevent completion.'
    }
    Assert-IntegrationRunReleased $runningRun
    Remove-Item -LiteralPath $runningRun.Directory -Recurse -Force

    $promptMarker = Join-Path $integrationRoot 'prompt-completed.txt'
    $promptScript = @'
[CmdletBinding()]
param([string]$DomainName, [string]$NetBiosName, [int]$MemberCount, [securestring]$Password, [string]$VmPrefix, [string]$DcIp)
Read-Host 'Waiting without a response'
[System.IO.File]::WriteAllText((Join-Path $PSScriptRoot 'prompt-completed.txt'), 'completed')
'@
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Deploy-ADScenario.ps1'), $promptScript)
    $promptRun = New-IntegrationRun 'ad' '{}'
    $promptStopped = Invoke-IntegratedRunner 'ad' $promptRun.Id 'password' -StopAtPrompt -StopPayload ('{"runId":"' + $promptRun.Id + '"}')
    if ($promptStopped.ExitCode -ne 2 -or $promptStopped.Status.status -ne 'cancelled' -or $promptStopped.Status.supportsCancellation -ne $true -or
        $promptStopped.StopObservation.UsedPromptFallback -or (Test-Path -LiteralPath $promptMarker)) {
        throw 'Cancellation did not unblock the pending Read-Host without a response.'
    }
    Assert-IntegrationRunReleased $promptRun
    Remove-Item -LiteralPath $promptRun.Directory -Recurse -Force

    foreach ($invalidPayload in @('{"runId":', '{"runId":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"}')) {
        Remove-Item -LiteralPath $startMarker, $cleanupMarker, $completionMarker -Force -ErrorAction SilentlyContinue
        $invalidRun = New-IntegrationRun 'bootstrap' '{}'
        $invalid = Invoke-IntegratedRunner 'bootstrap' $invalidRun.Id 'forbidden' -StopAfterMarker $startMarker -StopPayload $invalidPayload
        if ($invalid.ExitCode -ne 1 -or $invalid.Status.status -ne 'failed' -or
            (($invalid.Status.message + ' ' + ($invalid.Status.logs -join ' ')) -notmatch 'cancel') -or
            (Test-Path -LiteralPath $completionMarker)) {
            throw "An invalid cancellation request did not fail explicitly: $invalidPayload"
        }
        Assert-IntegrationRunReleased $invalidRun
        Remove-Item -LiteralPath $invalidRun.Directory -Recurse -Force
    }

    Remove-Item -LiteralPath $startMarker, $cleanupMarker, $completionMarker -Force -ErrorAction SilentlyContinue
    # Error-stream records remain observable when Stop suppresses finally exceptions.
    $failingCleanup = $fakeStoppingBootstrap.Replace(
        "[System.IO.File]::WriteAllText((Join-Path `$PSScriptRoot 'bootstrap-cleaned.txt'), 'cleaned')",
        "Write-Error -Message 'synthetic cleanup failure' -ErrorAction Continue")
    [System.IO.File]::WriteAllText((Join-Path $integrationRoot 'Initialize-Lab.ps1'), $failingCleanup)
    $cleanupFailureRun = New-IntegrationRun 'bootstrap' '{}'
    $cleanupFailure = Invoke-IntegratedRunner 'bootstrap' $cleanupFailureRun.Id 'forbidden' -StopAfterMarker $startMarker -StopPayload ('{"runId":"' + $cleanupFailureRun.Id + '"}')
    if ($cleanupFailure.ExitCode -ne 1 -or $cleanupFailure.Status.status -ne 'failed' -or
        (($cleanupFailure.Status.message + ' ' + ($cleanupFailure.Status.logs -join ' ')) -notmatch 'synthetic cleanup failure')) {
        throw "An observable cleanup error during cancellation was not surfaced as failed: code=$($cleanupFailure.ExitCode), status=$($cleanupFailure.Status.status), message=$($cleanupFailure.Status.message), logs=$($cleanupFailure.Status.logs -join '; ')"
    }
    Assert-IntegrationRunReleased $cleanupFailureRun
    Remove-Item -LiteralPath $cleanupFailureRun.Directory -Recurse -Force
}
finally {
    Remove-Item -LiteralPath $integrationRoot -Recurse -Force
}
Write-Host 'PASS: runner outcomes and synthetic-runspace cancellation'
