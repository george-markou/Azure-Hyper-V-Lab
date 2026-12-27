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
$sampleCommand = $adAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.CommandAst] -and
        $node.GetCommandName() -eq 'Invoke-Command' -and $node.Extent.Text -like '*New-ADUser*'
}, $true)
$sampleBlock = $sampleCommand.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }
if (-not $sampleBlock) { throw 'Missing AD sample directory setup.' }
$sampleSetup = [scriptblock]::Create($sampleBlock.ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}').Replace('$using:', '$'))
& {
    param($sampleSetup)
    $DomainName = 'demo.lab.internal'
    $Password = ConvertTo-SecureString 'sample-fixture-only' -AsPlainText -Force
    $members = @('DEMO-SRV01', 'DEMO-SRV02')
    $testRoot = 'DC=demo,DC=lab,DC=internal'
    $createdUsers = [System.Collections.Generic.List[object]]::new()
    $createdGroups = [System.Collections.Generic.List[object]]::new()
    $memberships = [System.Collections.Generic.List[object]]::new()
    $ous = @{}
    $users = @{}
    $groups = @{}
    $computers = @{}
    $policy = @{ Items = [System.Collections.Generic.List[object]]::new(); Links = [System.Collections.Generic.List[object]]::new(); Settings = 0; Moves = 0 }
    $failMembership = $false
    function Get-ADDomain { [pscustomobject]@{ DistinguishedName = $testRoot } }
    function Get-ADOrganizationalUnit {
        param($LDAPFilter, $SearchBase, $SearchScope)
        if ($SearchScope -ne 'OneLevel' -or $LDAPFilter -notmatch '^\(ou=([^)]+)\)$') { throw 'Unexpected OU lookup.' }
        $dn = "OU=$($Matches[1]),$SearchBase"
        if ($ous.ContainsKey($dn)) { $ous[$dn] }
    }
    function New-ADOrganizationalUnit {
        param($Name, $Path)
        $dn = "OU=$Name,$Path"
        if ($ous.ContainsKey($dn)) { throw "Duplicate OU: $dn" }
        $ous[$dn] = [pscustomobject]@{ DistinguishedName = $dn }
    }
    function Get-ADGroup {
        param($Filter, $Properties)
        if ($Filter -notmatch "^SamAccountName -eq '([^']+)'$") { throw 'Unexpected group lookup.' }
        if ($groups.ContainsKey($Matches[1])) { $groups[$Matches[1]] }
    }
    function New-ADGroup {
        param($Name, $SamAccountName, $GroupScope, $GroupCategory, $Description, $Path)
        if ($groups.ContainsKey($SamAccountName)) { throw "Duplicate group: $SamAccountName" }
        $createdGroups.Add([pscustomobject]$PSBoundParameters)
        $groups[$SamAccountName] = [pscustomobject]@{
            DistinguishedName = "CN=$Name,$Path"; GroupScope = $GroupScope; GroupCategory = $GroupCategory
        }
    }
    function Get-ADUser {
        param($Identity, $Filter)
        if ($Filter) {
            if ($Filter -notmatch "^SamAccountName -eq '([^']+)'$") { throw 'Unexpected user lookup.' }
            if ($users.ContainsKey($Matches[1])) { $users[$Matches[1]] }
        }
        elseif ($users.ContainsKey($Identity)) { $users[$Identity] }
        else { throw "Missing user: $Identity" }
    }
    function New-ADUser {
        param($Name, $GivenName, $Surname, $DisplayName, $SamAccountName, $UserPrincipalName,
            $EmailAddress, $Department, $Title, $Company, $Office, $StreetAddress, $City, $State,
            $PostalCode, $Country, $Description, $Path, [securestring]$AccountPassword, [bool]$Enabled)
        if ($users.ContainsKey($SamAccountName)) { throw "Duplicate user: $SamAccountName" }
        $createdUsers.Add([pscustomobject]$PSBoundParameters)
        $users[$SamAccountName] = [pscustomobject]@{ DistinguishedName = "CN=$Name,$Path"; Department = $Department }
    }
    function Get-ADGroupMember {
        param($Identity)
        foreach ($membership in $memberships) {
            if ($membership.Identity -eq $Identity) { $users[$membership.Member] }
        }
    }
    function Add-ADGroupMember {
        param($Identity, [string[]]$Members)
        if ($failMembership) { throw 'Simulated department membership failure' }
        foreach ($member in $Members) { $memberships.Add([pscustomobject]@{ Identity = $Identity; Member = $member }) }
    }
    function Get-ADComputer {
        param($Identity)
        if (-not $computers.ContainsKey($Identity)) {
            $computers[$Identity] = [pscustomobject]@{ Name = $Identity; DistinguishedName = "CN=$Identity,CN=Computers,$testRoot" }
        }
        $computers[$Identity]
    }
    function Move-ADObject {
        param([Parameter(ValueFromPipeline)]$InputObject, $TargetPath)
        process { $policy.Moves++; $InputObject.DistinguishedName = "CN=$($InputObject.Name),$TargetPath" }
    }
    function Get-GPO { param([switch]$All) $policy.Items.ToArray() }
    function New-GPO {
        param($Name)
        if (@($policy.Items | Where-Object DisplayName -EQ $Name).Count) { throw 'Duplicate GPO created.' }
        $gpo = [pscustomobject]@{ DisplayName = $Name; Id = [guid]::NewGuid() }
        $policy.Items.Add($gpo)
        $gpo
    }
    function Set-GPRegistryValue { param($Guid, $Key, $ValueName, $Type, $Value) $policy.Settings++ }
    function Get-GPInheritance { param($Target) [pscustomobject]@{ GpoLinks = @($policy.Links | Where-Object Target -EQ $Target) } }
    function New-GPLink {
        param($Guid, $Target)
        if (@($policy.Links | Where-Object { $_.GpoId -eq $Guid -and $_.Target -eq $Target }).Count) { throw 'Duplicate GPO link created.' }
        $policy.Links.Add([pscustomobject]@{ GpoId = $Guid; Target = $Target })
    }

    & $sampleSetup
    if ($createdUsers.Count -ne 10 -or @($createdUsers.SamAccountName | Select-Object -Unique).Count -ne 10) {
        throw 'The sample directory must contain exactly ten distinct employees.'
    }
    foreach ($user in $createdUsers) {
        foreach ($field in 'GivenName', 'Surname', 'DisplayName', 'Department', 'Title', 'Company', 'Office',
            'StreetAddress', 'City', 'State', 'PostalCode', 'Country', 'Description') {
            if ([string]::IsNullOrWhiteSpace($user.$field)) { throw "Missing $field for $($user.SamAccountName)." }
        }
        if ($user.GivenName -notmatch '^[A-Za-z]+$' -or $user.Surname -notmatch '^[A-Za-z]+$' -or
            $user.Name -ne "$($user.GivenName) $($user.Surname)" -or $user.DisplayName -ne $user.Name -or
            $user.SamAccountName -notmatch '^[a-z]+\.[a-z]+$' -or $user.SamAccountName.Length -gt 20) {
            throw 'Sample employees must have full Latin-letter names and valid firstname.surname usernames.'
        }
        if ($user.EmailAddress -ne "$($user.SamAccountName)@$DomainName" -or $user.UserPrincipalName -ne $user.EmailAddress -or
            $user.Path -ne "OU=Users,OU=Lab,$testRoot" -or -not $user.Enabled -or $user.AccountPassword -ne $Password) {
            throw 'Sample accounts did not retain the configured domain, user OU, password, or enabled state.'
        }
        if ($user.Country -ne 'GR' -or $user.PostalCode -notmatch '^\d{5}$' -or $user.Description -notlike '*Fictional*') {
            throw 'Sample employees require a Greek postal address and explicit fictional-lab description.'
        }
    }
    if (@($createdUsers.Company | Select-Object -Unique).Count -ne 1 -or $createdGroups.Count -ne 11 -or $memberships.Count -ne 25) {
        throw 'Employees must share a company, with one common and ten department groups, and five additional manager memberships.'
    }
    foreach ($department in 'IT', 'Finance', 'Human Resources', 'Sales', 'Operations') {
        $employees = @($createdUsers | Where-Object Department -EQ $department)
        $group = @($createdGroups | Where-Object Name -EQ "Lab - $department")
        $managerGroup = @($createdGroups | Where-Object Name -EQ "Lab - $department Managers")
        $managers = @($employees | Where-Object Title -Like '*Manager')
        if ($employees.Count -ne 2 -or $group.Count -ne 1 -or $managerGroup.Count -ne 1 -or $managers.Count -ne 1) {
            throw "Missing employees, manager, or security groups for $department."
        }
        foreach ($employee in $employees) {
            $assigned = @($memberships | Where-Object Member -EQ $employee.SamAccountName)
            $expectedCount = if ($employee.Title -like '*Manager') { 3 } else { 2 }
            if ($assigned.Count -ne $expectedCount -or $assigned.Identity -notcontains 'Lab Users' -or
                $assigned.Identity -notcontains $group[0].SamAccountName) {
                throw "Incorrect department memberships for $($employee.SamAccountName)."
            }
            if ($expectedCount -eq 3 -and $assigned.Identity -notcontains $managerGroup[0].SamAccountName) {
                throw "Missing department manager membership for $($employee.SamAccountName)."
            }
        }
    }
    if (@($createdGroups | Where-Object {
        $_.GroupScope -ne 'Global' -or $_.GroupCategory -ne 'Security' -or $_.Path -ne "OU=Groups,OU=Lab,$testRoot"
    }).Count) { throw 'Sample groups must be global security groups in the lab Groups OU.' }

    $users['nikos.papadopoulos'].Department = 'Changed by admin'
    $computers['DEMO-SRV02'].DistinguishedName = "CN=DEMO-SRV02,CN=Computers,$testRoot"
    & $sampleSetup
    if ($createdUsers.Count -ne 10 -or $createdGroups.Count -ne 11 -or $memberships.Count -ne 25 -or
        $policy.Items.Count -ne 1 -or $policy.Links.Count -ne 1 -or $policy.Settings -ne 2 -or $policy.Moves -ne 3 -or
        $users['nikos.papadopoulos'].Department -ne 'Changed by admin') {
        throw 'Reusing a domain must preserve users and memberships, reuse the GPO and link, and move rebuilt members.'
    }
    $policy.Links.Clear()
    & $sampleSetup
    if ($policy.Items.Count -ne 1 -or $policy.Links.Count -ne 1) { throw 'A missing GPO link was not restored.' }
    $users['nikos.papadopoulos'].DistinguishedName = "CN=Other,CN=Users,$testRoot"
    try { & $sampleSetup; throw 'Conflicting user was accepted.' }
    catch { if ($_.Exception.Message -notlike '*not the expected lab user*') { throw } }
    $users['nikos.papadopoulos'].DistinguishedName = "CN=Nikos Papadopoulos,OU=Users,OU=Lab,$testRoot"
    $groups['LAB-IT'].GroupCategory = 'Distribution'
    try { & $sampleSetup; throw 'Conflicting group was accepted.' }
    catch { if ($_.Exception.Message -notlike '*not the expected lab security group*') { throw } }
    $groups['LAB-IT'].GroupCategory = 'Security'
    $policy.Items.Add([pscustomobject]@{ DisplayName = $policy.Items[0].DisplayName; Id = [guid]::NewGuid() })
    try { & $sampleSetup; throw 'Duplicate GPO names were accepted.' }
    catch { if ($_.Exception.Message -notlike 'Multiple GPOs named*') { throw } }
    $policy.Items.RemoveAt(1)
    $removedMembership = @($memberships | Where-Object { $_.Identity -eq 'Lab Users' -and $_.Member -eq 'nikos.papadopoulos' })[0]
    [void]$memberships.Remove($removedMembership)
    $failMembership = $true
    try { & $sampleSetup; throw 'Membership failure was hidden.' }
    catch { if ($_.Exception.Message -ne 'Simulated department membership failure') { throw } }
    $failMembership = $false
    & $sampleSetup
    if ($memberships.Count -ne 25 -or
        @($memberships | Where-Object { $_.Identity -eq 'Lab Users' -and $_.Member -eq 'nikos.papadopoulos' }).Count -ne 1) {
        throw 'A missing sample group membership was not restored.'
    }
} $sampleSetup
Write-Host 'PASS: sample directory setup creates and reuses users, groups and GPO; restores links and exposes conflicts'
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
if ($messages.Count -ne 1 -or $messages[0].Message -notlike '*keep retrying*' -or
    $messages[0].Message -notlike '*password may be incorrect*' -or
    $messages[0].Message -notlike '*cannot resolve guest setup prompts yet*' -or
    $messages[0].Message -like '*Hyper-V Manager*') {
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
catch { if ($_.Exception.Message -notlike '*cannot resolve guest setup prompts yet*' -or
    $_.Exception.Message -notlike '*Last result: The credential is invalid*') { throw } }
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
        if ($Body.__VIEWSTATE -ne 'state&value' -or $Body.__EVENTVALIDATION -ne 'event' -or $Body.AddButton -ne 'Send meal request') {
            throw 'The health check did not submit the form fields.'
        }
        if ($Body.NoteInput -notlike 'Zava setup check *') { throw 'The health check did not send a sample meal request.' }
        $encodedRequest = [System.Net.WebUtility]::HtmlEncode($Body.NoteInput)
        $content = if ($script:omitSavedNote) { 'No meal request' }
            elseif ($script:echoOnly) { "<textarea>$encodedRequest</textarea>" }
            else { "<span class=`"request-text`">$encodedRequest</span>" }
        return [pscustomobject]@{ StatusCode = 200; Content = $content }
    }
    Set-Variable -Name $SessionVariable -Value 'session' -Scope 1
    [pscustomobject]@{
        StatusCode = 200
        Content = "$(if ($script:wrongApp) { 'Another application' } else { 'Zava - Meals and Greens' }) <input type=`"hidden`" name=`"__VIEWSTATE`" value=`"state&amp;value`" /><input type=`"hidden`" name=`"__EVENTVALIDATION`" value=`"event`" />"
    }
}
& $healthCheck
$script:omitSavedNote = $true
try { & $healthCheck; throw 'Missing saved note was accepted.' }
catch { if ($_.Exception.Message -notlike '*could not save and read a test meal request*') { throw } }
$script:omitSavedNote = $false
$script:echoOnly = $true
try { & $healthCheck; throw 'Echoed input was mistaken for a saved request.' }
catch { if ($_.Exception.Message -notlike '*could not save and read a test meal request*') { throw } }
$script:echoOnly = $false
$script:wrongApp = $true
try { & $healthCheck; throw 'The wrong application was accepted.' }
catch { if ($_.Exception.Message -notlike '*did not return the expected page*') { throw } }
$script:wrongApp = $false
Write-Host 'PASS: Zava health check reads encoded saved requests and rejects missing data, input echoes, or the wrong app'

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
    elseif ($ScriptBlock.ToString() -like '*Set-DnsClientServerAddress*' -and $ScriptBlock.ToString() -notlike '*Install-ADDSForest*') { $script:events += "dns:$VMName" }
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
if (($script:events -join ',') -ne 'create:LAB-SRV01,create:LAB-SRV02,first-login:LAB-SRV01,cleanup:LAB-SRV01,dns:LAB-SRV01,first-login:LAB-SRV02,cleanup:LAB-SRV02,dns:LAB-SRV02,join:LAB-SRV01,restart:LAB-SRV01,join:LAB-SRV02,restart:LAB-SRV02') {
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

foreach ($scenario in @($adAst, $ast)) {
    $assignments = @($scenario.EndBlock.Statements | Where-Object {
        $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $_.Left.Extent.Text -in '$VmPrefix', '$dcName', '$members', '$webName', '$sqlName'
    } | ForEach-Object { $_.Extent.Text })
    $resultExpression = if ($scenario -eq $adAst) { '@($dcName) + @($members)' } else { '@($dcName, $webName, $sqlName)' }
    $getNames = [scriptblock]::Create($scenario.ParamBlock.Extent.Text + "`n" + ($assignments -join "`n") + "`n$resultExpression")
    $defaultNames = @(& $getNames -Password $password)
    $customNames = @(& $getNames -VmPrefix 'demo' -Password $password)
    if ($defaultNames[0] -ne 'LAB-DC01' -or $customNames[0] -ne 'DEMO-DC01' -or
        @($customNames | Where-Object { $_ -notlike 'DEMO-*' }).Count) { throw 'Environment names were not derived from the prefix.' }
    $longNames = @(& $getNames -VmPrefix 'ABCDEFGHI' -Password $password)
    if (@($longNames | Where-Object Length -GT 15).Count) { throw 'Generated guest name exceeds the Windows computer-name limit.' }
    try { & $getNames -VmPrefix 'ABCDEFGHIJ' -Password $password; throw 'Overlong prefix accepted.' }
    catch { if ($_.Exception.Message -eq 'Overlong prefix accepted.') { throw } }
}
Write-Host 'PASS: default and custom environment names respect Windows name limits'

$networkFunction = $adAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-LabDcAddress'
}, $true)
& {
    param($functionText)
    . ([scriptblock]::Create($functionText))
    function Get-DhcpServerv4Scope {
        param($ScopeId)
        [pscustomobject]@{ StartRange = '172.16.0.10'; EndRange = '172.16.0.100'; SubnetMask = '255.255.255.0' }
    }
    function Get-VM { [pscustomobject]@{ Name = 'LAB-DC01' } }
    function Get-VMNetworkAdapter {
        param($VMName)
        [pscustomobject]@{ IPAddresses = @('172.16.0.5') }
    }
    function Get-NetIPAddress { param($AddressFamily) [pscustomobject]@{ IPAddress = '172.16.0.1' } }
    Assert-LabDcAddress -DcIp '172.16.0.6' -DcName 'DEMO-DC01' -DhcpScope '172.16.0.0' -Gateway '172.16.0.1'
    Assert-LabDcAddress -DcIp '172.16.0.5' -DcName 'LAB-DC01' -DhcpScope '172.16.0.0' -Gateway '172.16.0.1'
    foreach ($ip in '172.16.0.5', '172.16.0.1', '172.16.0.0', '172.16.0.255', '172.16.0.10', '172.16.0.100', '172.16.1.6', '172.16.0.006', 'invalid') {
        try {
            Assert-LabDcAddress -DcIp $ip -DcName 'DEMO-DC01' -DhcpScope '172.16.0.0' -Gateway '172.16.0.1'
            throw "Conflicting or invalid IP accepted: $ip"
        }
        catch { if ($_.Exception.Message -like 'Conflicting or invalid IP accepted:*') { throw } }
    }
} $networkFunction.Extent.Text
Write-Host 'PASS: DC IP validation rejects reported collisions, DHCP leases, gateway, network and broadcast addresses'

foreach ($scenario in @($adAst, $ast)) {
    $dnsInvocation = $scenario.Find({
        param($node)
        $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Invoke-Command' -and
        $node.Extent.Text -like '*Set-DnsClientServerAddress*' -and $node.Extent.Text -notlike '*Install-ADDSForest*'
    }, $true)
    $dnsBlock = $dnsInvocation.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }
    & {
        param($blockText)
        $DcIp = '172.16.0.6'
        $script:guestDns = $null
        function Get-NetAdapter { [pscustomobject]@{ Status = 'Up'; ifIndex = 4 } }
        function Set-DnsClientServerAddress {
            param($InterfaceIndex, $ServerAddresses)
            if ($InterfaceIndex -ne 4) { throw 'Wrong guest adapter selected.' }
            $script:guestDns = $ServerAddresses
        }
        function Clear-DnsClientCache {}
        & ([scriptblock]::Create($blockText.Replace('$using:DcIp', '$DcIp').TrimStart('{').TrimEnd('}')))
        if ($script:guestDns -ne '172.16.0.6') { throw 'Guest DNS does not use the selected environment DC.' }
    } $dnsBlock.ScriptBlock.Extent.Text
}
$dnsStart = $adSource.IndexOf('### 3. DNS and DHCP:')
$dnsEnd = $adSource.IndexOf('### 4. Member servers ###')
& {
    param($blockText)
    $VmPrefix = 'DEMO'
    $DcIp = '172.16.0.6'
    function Show-LabProgress { param($Completed, $Total, $Message) }
    function Invoke-Command { param($VMName, $Credential, $ScriptBlock) }
    function Set-DhcpServerv4OptionValue { throw 'Shared DHCP options were changed.' }
    & ([scriptblock]::Create($blockText))
} $adSource.Substring($dnsStart, $dnsEnd - $dnsStart)
Write-Host 'PASS: guests use environment DNS without changing shared DHCP options'

foreach ($scenarioSource in @($adSource, $source)) {
    $checkStart = if ($scenarioSource -eq $adSource) { $scenarioSource.IndexOf('### Checks ###') } else { $scenarioSource.IndexOf('Show-LabProgress -Completed 0') }
    $checkEnd = if ($scenarioSource -eq $adSource) { $scenarioSource.IndexOf('### 1. Base disk ###') } else { $scenarioSource.IndexOf("Write-Host 'This scenario installs") }
    & {
        param($blockText)
        $dcName = 'DEMO-DC01'
        $members = @('DEMO-SRV01')
        $webName = 'DEMO-WEB01'
        $sqlName = 'DEMO-SQL01'
        $DomainName = 'demo.lab.internal'
        $NetBiosName = 'DEMO'
        $SwitchName = 'Nat-Switch'
        $DcIp = '172.16.0.6'
        $DiskPath = $PSScriptRoot
        $BaseVhd = 'base.vhdx'
        $wrongDomain = $false
        $wrongNetwork = $false
        $diskCollision = $false
        $missingBase = $false
        function Show-LabProgress { param($Completed, $Total, $Message) }
        function Assert-LabDcAddress { param($DcIp, $DcName, $DhcpScope, $Gateway) }
        function Get-VMSwitch { param($Name) [pscustomobject]@{ Name = $Name } }
        function Get-VM {
            param($Name)
            if (-not $Name -or $Name -eq 'DEMO-DC01') { [pscustomobject]@{ Name = 'DEMO-DC01'; State = 'Running' } }
        }
        function Test-Path { param($LiteralPath) ($LiteralPath -eq $BaseVhd -and -not $missingBase) -or $diskCollision }
        function Get-VMNetworkAdapter {
            param($VMName)
            if ($VMName -ne 'DEMO-DC01') { throw 'Wrong environment DC was queried.' }
            [pscustomobject]@{ IPAddresses = @('172.16.0.6'); SwitchName = $(if ($wrongNetwork) { 'Other' } else { 'Nat-Switch' }) }
        }
        function Invoke-Command {
            param($VMName, $Credential, $ScriptBlock)
            if ($VMName -ne 'DEMO-DC01') { throw 'Wrong environment DC was contacted.' }
            [pscustomobject]@{ DNSRoot = $(if ($wrongDomain) { 'other.lab.internal' } else { 'demo.lab.internal' }); NetBIOSName = 'DEMO' }
        }
        $checks = [scriptblock]::Create($blockText)
        & $checks
        $missingBase = $true
        try { & $checks; throw 'Missing base disk was accepted.' }
        catch { if ($_.Exception.Message -notlike 'Base disk not found*') { throw } }
        $missingBase = $false
        $wrongDomain = $true
        try { & $checks; throw 'Wrong domain was reused.' }
        catch { if ($_.Exception.Message -notlike '*not the expected*domain*') { throw } }
        $wrongDomain = $false
        $wrongNetwork = $true
        try { & $checks; throw 'Wrong DC network was reused.' }
        catch { if ($_.Exception.Message -notlike '*does not report the selected DC IP*') { throw } }
        $wrongNetwork = $false
        $diskCollision = $true
        try { & $checks; throw 'Existing guest disk was overwritten.' }
        catch { if ($_.Exception.Message -notlike 'Disk for *already exists*') { throw } }
    } $scenarioSource.Substring($checkStart, $checkEnd - $checkStart)
}
Write-Host 'PASS: AD and IIS/SQL preflight checks the prefixed DC, domain, switch, IP and guest disks'
