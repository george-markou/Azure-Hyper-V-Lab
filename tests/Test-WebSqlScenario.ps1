$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$source = Get-Content -Raw (Join-Path $repo 'scenarios/Deploy-WebSqlScenario.ps1')
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors }
$item = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-NewGuestsAvailable'
}, $true)
if (-not $item) { throw 'Missing VM collision check.' }
. ([scriptblock]::Create($item.Extent.Text))

function Get-VM {
    param($Name)
    if ($Name -eq $script:existingVm) { [pscustomobject]@{ Name = $Name } }
}
function Test-Path {
    param($LiteralPath)
    (Split-Path -Leaf $LiteralPath) -eq "$script:existingDisk.vhdx"
}

$names = @('LAB-WEB01', 'LAB-SQL01')
$directory = $PSScriptRoot
Assert-NewGuestsAvailable -Names $names -Directory $directory
foreach ($name in $names) {
    $script:existingVm = $name
    try { Assert-NewGuestsAvailable -Names $names -Directory $directory; throw 'Existing VM was accepted.' }
    catch { if ($_.Exception.Message -notlike "*VM $name already exists*") { throw } }
    $script:existingVm = $null
    $script:existingDisk = $name
    try { Assert-NewGuestsAvailable -Names $names -Directory $directory; throw 'Existing disk was accepted.' }
    catch { if ($_.Exception.Message -notlike "*Disk for $name already exists*") { throw } }
    $script:existingDisk = $null
}
Write-Host 'PASS: new guest and disk collision checks'

$unattendAssignment = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left.Extent.Text -eq '$unattend'
}, $true)
if (-not $unattendAssignment) { throw 'Missing unattended guest configuration.' }
$plain = [System.Security.SecurityElement]::Escape('test<&')
$Name = 'LAB-SQL01'
$component = 'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"'
. ([scriptblock]::Create($unattendAssignment.Extent.Text))
[xml]$answer = $unattend
$ns = New-Object System.Xml.XmlNamespaceManager($answer.NameTable)
$ns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
$autoLogon = $answer.SelectSingleNode('//u:AutoLogon', $ns)
if ($autoLogon.Username -ne 'Administrator' -or $autoLogon.LogonCount -ne '1' -or
    $autoLogon.Password.Value -ne 'test<&') {
    throw 'The guest answer file does not configure the expected initial sign-in.'
}
$cleanupCommand = $answer.SelectSingleNode('//u:FirstLogonCommands/u:SynchronousCommand/u:CommandLine', $ns)
if ($cleanupCommand.InnerText -ne 'cmd.exe /c C:\Windows\Setup\Scripts\HyperVLabFirstLogon.cmd') {
    throw 'The guest answer file does not invoke first-logon cleanup.'
}
Write-Host 'PASS: first-logon answer file and cleanup command'

$cleanupInvocation = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.CommandAst] -and
        $node.GetCommandName() -eq 'Invoke-Command' -and
        $node.Extent.Text -like '*HyperVLabFirstLogon.done*'
}, $true)
$cleanupBlock = $cleanupInvocation.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }
if (-not $cleanupBlock) { throw 'Missing first-logon cleanup verification.' }
$verifyCleanup = [scriptblock]::Create($cleanupBlock.ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}'))
function Test-Path {
    param($LiteralPath)
    if ($script:cleanupFailed) { return $LiteralPath -like '*.failed' }
    $LiteralPath -like '*.done' -or $LiteralPath -like '*unattend.xml'
}
function Get-ItemProperty {
    param($Path)
    if ($script:unsafeAutologon) { return [pscustomobject]@{ AutoAdminLogon = '1'; AutoLogonCount = 1; DefaultPassword = 'unsafe' } }
    [pscustomobject]@{ AutoAdminLogon = '0'; AutoLogonCount = 0 }
}
function Remove-Item {
    param($LiteralPath, [switch]$Force)
    $script:removed += $LiteralPath
}
$script:removed = @()
$script:cleanupFailed = $true
try { & $verifyCleanup; throw 'Failed first-logon cleanup was accepted.' }
catch { if ($_.Exception.Message -notlike '*credential cleanup failed*') { throw } }
if ($script:removed.Count) { throw 'Files were removed after first-logon cleanup failed.' }
$script:cleanupFailed = $false
$script:unsafeAutologon = $true
try { & $verifyCleanup; throw 'Unsafe automatic sign-in was accepted.' }
catch { if ($_.Exception.Message -notlike '*settings were not cleared*') { throw } }
if ($script:removed.Count) { throw 'First-logon files were removed before verifying cleanup.' }
$script:unsafeAutologon = $false
& $verifyCleanup
if ($script:removed.Count -ne 3) { throw 'Verified cleanup did not remove the answer file and temporary files.' }
Write-Host 'PASS: first-logon cleanup verification rejects unsafe settings'

$adSource = Get-Content -Raw (Join-Path $repo 'scenarios/Deploy-ADScenario.ps1')
$adTokens = $null
$adErrors = $null
$adAst = [System.Management.Automation.Language.Parser]::ParseInput($adSource, [ref]$adTokens, [ref]$adErrors)
if ($adErrors.Count) { throw $adErrors }
$adUnattend = $adAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$unattend'
}, $true)
if (-not $adUnattend) { throw 'Missing AD guest answer file.' }
. ([scriptblock]::Create($adUnattend.Extent.Text))
[xml]$answer = $unattend
$ns = New-Object System.Xml.XmlNamespaceManager($answer.NameTable)
$ns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
$autoLogon = $answer.SelectSingleNode('//u:AutoLogon', $ns)
$cleanupCommand = $answer.SelectSingleNode('//u:FirstLogonCommands/u:SynchronousCommand/u:CommandLine', $ns)
if ($autoLogon.Username -ne 'Administrator' -or $autoLogon.LogonCount -ne '1' -or
    $autoLogon.Password.Value -ne 'test<&' -or
    $cleanupCommand.InnerText -ne 'cmd.exe /c C:\Windows\Setup\Scripts\HyperVLabFirstLogon.cmd') {
    throw 'AD guests do not configure the expected initial sign-in and cleanup.'
}
$adCleanupAssignment = $adAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$cleanup'
}, $true)
if (-not $adCleanupAssignment) { throw 'Missing AD first-logon cleanup verification.' }
$adCleanup = [scriptblock]::Create($adCleanupAssignment.Right.Extent.Text.TrimStart('{').TrimEnd('}'))
$script:removed = @()
$script:cleanupFailed = $true
try { & $adCleanup; throw 'Failed AD first-logon cleanup was accepted.' }
catch { if ($_.Exception.Message -notlike '*credential cleanup failed*') { throw } }
if ($script:removed.Count) { throw 'AD setup removed files after first-logon cleanup failed.' }
$script:cleanupFailed = $false
$script:unsafeAutologon = $true
try { & $adCleanup; throw 'Unsafe AD automatic sign-in was accepted.' }
catch { if ($_.Exception.Message -notlike '*settings were not cleared*') { throw } }
if ($script:removed.Count) { throw 'AD setup removed files before verifying cleanup.' }
$script:unsafeAutologon = $false
& $adCleanup
if ($script:removed.Count -ne 3) { throw 'AD setup did not remove the answer file and temporary files.' }
$webCleanupScript = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$firstLogon'
}, $true)
$adCleanupScript = $adAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$firstLogon'
}, $true)
if (-not $webCleanupScript -or -not $adCleanupScript -or $webCleanupScript.Right.Extent.Text -ne $adCleanupScript.Right.Extent.Text) {
    throw 'The guest first-logon cleanup scripts differ.'
}
Write-Host 'PASS: AD first-logon answer file and cleanup safeguards'

foreach ($scenario in @(@{ Ast = $ast; Total = 7; Midpoint = 42 }, @{ Ast = $adAst; Total = 6; Midpoint = 50 })) {
    $progressFunction = $scenario.Ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Show-LabProgress'
    }, $true)
    $friendlyFunction = $scenario.Ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-GuestWaitMessage'
    }, $true)
    if (-not $progressFunction -or -not $friendlyFunction) { throw 'Missing scenario progress or wait messages.' }
    & {
        param($progressText, $friendlyText, $total, $midpoint)
        . ([scriptblock]::Create($progressText))
        . ([scriptblock]::Create($friendlyText))
        $labActivity = 'Test lab'
        $script:progressValues = @()
        function Write-Progress {
            param($Activity, $Status, $PercentComplete)
            $script:progressValues += $PercentComplete
        }
        function Write-Host { param($Object) }
        Show-LabProgress -Completed 0 -Total $total -Message 'Preparing'
        Show-LabProgress -Completed 3 -Total $total -Message 'Working'
        Show-LabProgress -Completed $total -Total $total -Message 'Ready'
        if (($script:progressValues -join ',') -ne "0,$midpoint,100") { throw 'Incorrect stage progress percentages.' }
        if ((Get-GuestWaitMessage 'The credential is invalid.') -notlike '*password may be incorrect*' -or
            (Get-GuestWaitMessage 'A remote session might have ended.') -notlike '*PowerShell Direct*') {
            throw 'Guest readiness messages did not explain common errors.'
        }
    } $progressFunction.Extent.Text $friendlyFunction.Extent.Text $scenario.Total $scenario.Midpoint
}
Write-Host 'PASS: stage progress percentages and friendly wait messages'

$waitFunction = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Wait-Guest'
}, $true)
if (-not $waitFunction) { throw 'Missing guest readiness check.' }
$messageFunction = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-GuestWaitMessage'
}, $true)
if (-not $messageFunction) { throw 'Missing guest readiness messages.' }
. ([scriptblock]::Create($messageFunction.Extent.Text))
. ([scriptblock]::Create($waitFunction.Extent.Text))
$script:clock = [datetime]'2026-01-01T00:00:00'
$script:attempts = 0
$script:failures = 7
function Get-Date { $script:clock }
function Start-Sleep { param($Seconds) $script:clock = $script:clock.AddSeconds($Seconds) }
function Invoke-Command {
    param($VMName, $Credential, $ScriptBlock)
    $script:attempts++
    if ($script:attempts -le $script:failures) { throw 'The credential is invalid.' }
    return $true
}
$password = ConvertTo-SecureString 'test-only' -AsPlainText -Force
$credential = New-Object System.Management.Automation.PSCredential ('Administrator', $password)
$messages = @(Wait-Guest -Name 'LAB-SQL01' -Credential $credential -Test { $true } -InitialSetup 3>&1)
if ($messages.Count -ne 1 -or $messages[0].Message -notlike '*Hyper-V Manager*' -or
    $messages[0].Message -notlike '*password is incorrect*') {
    throw 'Initial guest readiness did not provide the expected one-time guidance.'
}
$script:clock = [datetime]'2026-01-01T00:00:00'
$script:attempts = 0
$script:failures = 0
if (@(Wait-Guest -Name 'LAB-SQL01' -Credential $credential -Test { $true } -InitialSetup 3>&1).Count) {
    throw 'Guest readiness showed guidance despite an immediate successful connection.'
}
$script:clock = [datetime]'2026-01-01T00:00:00'
$script:attempts = 0
$script:failures = 100
try { Wait-Guest -Name 'LAB-SQL01' -Credential $credential -Test { $true } -Minutes 1 -InitialSetup; throw 'Timed-out guest was accepted.' }
catch { if ($_.Exception.Message -notlike '*Check the guest console*') { throw } }
Write-Host 'PASS: first-boot guidance, successful connection, and timeout'

$healthCommand = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.CommandAst] -and
        $node.GetCommandName() -eq 'Invoke-Command' -and
        $node.Extent.Text -like '*-SessionVariable session*'
}, $true)
$healthBlock = $healthCommand.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }
if (-not $healthBlock) { throw 'Missing app health check.' }
$healthCheck = [scriptblock]::Create($healthBlock.ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}'))
function Invoke-WebRequest {
    param($Uri, [switch]$UseBasicParsing, $SessionVariable, $Method, $Body, $WebSession)
    if ($Method -eq 'Post') {
        if ($Body.__VIEWSTATE -ne 'state&value' -or $Body.__EVENTVALIDATION -ne 'event' -or $Body.AddButton -ne 'Add note') {
            throw 'The health check did not submit the form fields.'
        }
        $content = if ($script:omitSavedNote) { 'No note' } else { $Body.NoteInput }
        return [pscustomobject]@{ StatusCode = 200; Content = $content }
    }
    Set-Variable -Name $SessionVariable -Value 'session' -Scope 1
    [pscustomobject]@{
        StatusCode = 200
        Content = 'Hyper-V Lab Notes <input type="hidden" name="__VIEWSTATE" value="state&amp;value" /><input type="hidden" name="__EVENTVALIDATION" value="event" />'
    }
}
& $healthCheck
$script:omitSavedNote = $true
try { & $healthCheck; throw 'Missing saved note was accepted.' }
catch { if ($_.Exception.Message -notlike '*could not save and read a test note*') { throw } }
Write-Host 'PASS: app health check submits the form and rejects missing saved data'

$dcStart = $adSource.IndexOf('### 2. Domain controller ###')
$dcEnd = $adSource.IndexOf("Write-Host 'Waiting for Active Directory to come online...'")
$dcBlock = [scriptblock]::Create($adSource.Substring($dcStart, $dcEnd - $dcStart))
$memberStart = $adSource.IndexOf('### 4. Member servers ###')
$memberEnd = $adSource.IndexOf('### 5. Sample OUs, users and a GPO ###')
$memberBlock = [scriptblock]::Create($adSource.Substring($memberStart, $memberEnd - $memberStart))
$cleanup = $adCleanup
$dcName = 'LAB-DC01'
$members = @('LAB-SRV01', 'LAB-SRV02')
$DomainName = 'corp.lab.internal'
$localCred = $credential
$domainCred = $credential
function Show-LabProgress { param($Completed, $Total, $Message) }
function New-LabGuest { param($Name) $script:events += "create:$Name" }
function Wait-Guest {
    param($Name, $Credential, $Test, $Arguments, [switch]$InitialSetup)
    if ($InitialSetup) { $script:events += "first-login:$Name" }
}
function Restart-LabGuest { param($Name) $script:events += "restart:$Name" }
function Invoke-Command {
    param($VMName, $Credential, $ScriptBlock)
    if ($ScriptBlock.ToString() -eq $cleanup.ToString()) {
        $script:events += "cleanup:$VMName"
        if ($script:failCleanup -eq $VMName) { throw 'Simulated cleanup failure' }
    }
    elseif ($ScriptBlock.ToString() -like '*Add-Computer*') { $script:events += "join:$VMName" }
    else { $script:events += "promote:$VMName" }
}
$script:events = @()
$dcExists = $true
& $dcBlock
if ($script:events.Count) { throw 'The existing domain controller was changed.' }
$script:events = @()
$dcExists = $false
& $dcBlock
if (($script:events -join ',') -ne 'create:LAB-DC01,first-login:LAB-DC01,cleanup:LAB-DC01,promote:LAB-DC01,restart:LAB-DC01') {
    throw 'Domain-controller first-logon cleanup ran out of order.'
}
$script:events = @()
$script:failCleanup = 'LAB-DC01'
try { & $dcBlock; throw 'Failed domain-controller cleanup was accepted.' }
catch { if ($_.Exception.Message -ne 'Simulated cleanup failure') { throw } }
if ($script:events -contains 'promote:LAB-DC01') { throw 'The domain controller was promoted after cleanup failed.' }
$script:events = @()
$script:failCleanup = $null
& $memberBlock
if (($script:events -join ',') -ne 'create:LAB-SRV01,create:LAB-SRV02,first-login:LAB-SRV01,cleanup:LAB-SRV01,first-login:LAB-SRV02,cleanup:LAB-SRV02,join:LAB-SRV01,restart:LAB-SRV01,join:LAB-SRV02,restart:LAB-SRV02') {
    throw 'Member first-logon cleanup ran out of order.'
}
$script:events = @()
$script:failCleanup = 'LAB-SRV02'
try { & $memberBlock; throw 'Failed member cleanup was accepted.' }
catch { if ($_.Exception.Message -ne 'Simulated cleanup failure') { throw } }
if ($script:events -contains 'join:LAB-SRV01' -or $script:events -contains 'join:LAB-SRV02') {
    throw 'A member was joined after first-logon cleanup failed.'
}
Write-Host 'PASS: AD guest cleanup happens before domain promotion or joining'
