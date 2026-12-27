$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$source = Get-Content -Raw (Join-Path $repo 'scenarios/Deploy-ArcScenario.ps1')
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors }
function Load-Function ([string]$name) {
    $item = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $name }, $true)
    if (-not $item) { throw "Missing $name" }
    return $item.Extent.Text
}
. ([scriptblock]::Create((Load-Function 'Assert-ScenarioOwned')))
. ([scriptblock]::Create((Load-Function 'Show-LabProgress')))
& {
    param($tail)
    $Remove = $false
    $EnableMonitoring = $false
    $VMName = @('LAB-SRV01')
    $machineApi = '2024-07-10'
    $TenantId = 'test-tenant'
    $groupPath = '/subscriptions/test/resourceGroups/lab'
    $progress = New-Object 'System.Collections.Generic.List[object]'
    function Write-Progress {
        param($Activity, $Status, $PercentComplete, [switch]$Completed)
        if (-not $Completed) {
            $progress.Add([pscustomobject]@{ Status = $Status; Percent = $PercentComplete })
        }
    }
    function Get-MachinePath { param($Name) "/machines/$Name" }
    function Invoke-Arm {
        param($Method, $Path)
        if ($Method -ne 'GET' -or $Path -notlike '/machines/LAB-SRV01?api-version=*') {
            throw "Monitoring must not be called when disabled: $Method $Path"
        }
        [pscustomobject]@{ Body = [pscustomobject]@{ properties = [pscustomobject]@{
            status = 'Connected'; agentVersion = 'test'; osSku = 'Windows Server'
        } } }
    }
    function Wait-Until {
        param($What, $Test)
        if (-not (& $Test)) { throw "Verification failed: $What" }
    }
    & ([scriptblock]::Create($tail)) 6>$null
    if ($progress.Count -ne 2 -or $progress[0].Percent -ne 75 -or
        $progress[0].Status -ne 'Verifying Azure connections (3 of 4 stages complete)' -or
        $progress[1].Percent -ne 100 -or
        $progress[1].Status -ne 'Azure connections verified (4 of 4 stages complete)') {
        throw 'Arc without monitoring did not skip directly to verification and complete four stages.'
    }
    $EnableMonitoring = $true
    $progress.Clear()
    Show-LabProgress -Completed 3 -Message 'Configuring monitoring'
    Show-LabProgress -Completed 5 -Message 'Azure connections verified'
    if ($progress[0].Percent -ne 60 -or
        $progress[0].Status -ne 'Configuring monitoring (3 of 5 stages complete)' -or
        $progress[1].Percent -ne 100) {
        throw 'Optional command-line monitoring lost its five-stage progress.'
    }
} $source.Substring($source.IndexOf('### 4. Monitoring ###'))
Write-Host 'PASS: Arc skips monitoring calls and completes four stages; opt-in monitoring retains five'

$tagName = 'Project'
$tagValue = 'Azure-Hyper-V-Lab'
$ownerTag = 'LabHostId'
$hostId = 'test-host'
$owned = [pscustomobject]@{ tags = [pscustomobject]@{ Project = $tagValue; LabHostId = $hostId } }
$other = [pscustomobject]@{ tags = [pscustomobject]@{ Project = $tagValue; LabHostId = 'other-host' } }
Assert-ScenarioOwned $owned 'owned'
try { Assert-ScenarioOwned $other 'other'; throw 'Other host accepted' }
catch { if ($_.Exception.Message -notlike '*not owned*') { throw } }
try { Assert-ScenarioOwned ([pscustomobject]@{ tags = @{} }) 'untagged'; throw 'Untagged resource accepted' }
catch { if ($_.Exception.Message -notlike '*not owned*') { throw } }

. ([scriptblock]::Create((Load-Function 'Get-ArmList')))
function Invoke-Arm {
    param($Method, $Path, $Body, $Allow)
    if ($script:pagination -eq 'hostile') {
        return [pscustomobject]@{ Body = [pscustomobject]@{ value = @('first'); nextLink = 'https://example.invalid/x' } }
    }
    if ($Path -eq '/first') {
        return [pscustomobject]@{ Body = [pscustomobject]@{ value = @('first'); nextLink = 'https://management.azure.com/second?x=1' } }
    }
    if ($Path -eq '/second?x=1') {
        return [pscustomobject]@{ Body = [pscustomobject]@{ value = @('second'); nextLink = $null } }
    }
    throw "Unexpected path $Path"
}
if ((@(Get-ArmList '/first') -join ',') -ne 'first,second') { throw 'Pagination failed' }
$script:pagination = 'hostile'
try { Get-ArmList '/first' | Out-Null; throw 'Unsafe continuation accepted' }
catch { if ($_.Exception.Message -notlike '*unexpected continuation*') { throw } }

$start = $source.IndexOf('### Remove ###')
$end = $source.IndexOf('### 1. Choose and check the guests ###')
$removeBlock = [scriptblock]::Create($source.Substring($start, $end - $start))
$groupPath = '/subscriptions/test/resourceGroups/lab'
$workspaceName = 'amw-hypervlab'
$dcrName = 'MSVMOtel-eastus-hypervlab'
$workspacePath = "$groupPath/providers/Microsoft.Monitor/accounts/$workspaceName"
$dcrPath = "$groupPath/providers/Microsoft.Insights/dataCollectionRules/$dcrName"
$machineApi = '2024-07-10'
$associationApi = '2022-06-01'
$workspaceApi = '2023-04-03'
$dcrApi = '2024-03-11'
$associationName = 'hypervlab-otel'
$VMName = $null
$Remove = $true
$Force = $true
$ResourceGroup = 'lab'
$machine = [pscustomobject]@{ name = 'LAB-SRV01'; tags = $owned.tags }
$ownedExtension = [pscustomobject]@{ name = 'AzureMonitorWindowsAgent'; tags = $owned.tags }
$script:extension = $ownedExtension
$ownedAssociation = [pscustomobject]@{ name = $associationName; properties = [pscustomobject]@{ dataCollectionRuleId = $dcrPath } }
$script:association = $ownedAssociation
$script:guestState = 'Running'
function Get-MachinePath ([string]$Name) { "$groupPath/providers/Microsoft.HybridCompute/machines/$Name" }
function Get-VM { [pscustomobject]@{ Name = 'LAB-SRV01'; State = $script:guestState } }
function Get-GuestCredential { param($Name) 'test-credential' }
function Get-ArmToken { 'test-token' }
function Invoke-Command { param($VMName, $Credential, $ScriptBlock) $script:disconnected = $true }
function Wait-Until { param($What, $Test) if (-not (& $Test)) { throw "Wait failed: $What" } }
function Get-ArmList {
    param($Path)
    if ($Path -eq "$groupPath/providers/Microsoft.HybridCompute/machines?api-version=$machineApi") {
        if ($script:machines) { return $script:machines }
        return $machine
    }
    if ($Path -like '*/extensions?*') { return $script:extension }
    if ($Path -like '*/dataCollectionRuleAssociations?*') { return $script:association }
    throw "Unexpected list $Path"
}
function Invoke-Arm {
    param($Method, $Path, $Body, $Allow)
    if ($Method -eq 'DELETE') {
        $script:deletes += $Path
        if ($Path -like '*/extensions/*') { $script:extensionDeleted = $true }
        return [pscustomobject]@{ Status = 200 }
    }
    if ($Path -like '*/extensions/*' -and $script:extensionDeleted) { return [pscustomobject]@{ Status = 404 } }
    if ($Path -like '*/dataCollectionRuleAssociations/*') { return [pscustomobject]@{ Status = 200; Body = $script:association } }
    if ($Path -like '*/extensions/*') { return [pscustomobject]@{ Status = 200; Body = $script:extension } }
    if ($Path -like "$dcrPath*" -or $Path -like "$workspacePath*") {
        return [pscustomobject]@{ Status = 200; Body = $(if ($script:unownedWorkspace -and $Path -like "$workspacePath*") { $other } else { $owned }) }
    }
    throw "Unexpected $Method $Path"
}

$script:deletes = @()
$script:unownedWorkspace = $true
try { & $removeBlock; throw 'Unowned workspace accepted' }
catch { if ($_.Exception.Message -notlike '*not owned*') { throw } }
if ($deletes.Count) { throw 'Deleted resources before rejecting unowned workspace' }
$script:unownedWorkspace = $false
$script:extension = [pscustomobject]@{ name = 'AzureMonitorWindowsAgent'; tags = $other.tags }
try { & $removeBlock; throw 'Unowned extension accepted' }
catch { if ($_.Exception.Message -notlike '*not owned*') { throw } }
if ($deletes.Count) { throw 'Deleted resources before rejecting unowned extension' }
$script:extension = $ownedExtension
$script:association = [pscustomobject]@{ name = 'other'; properties = [pscustomobject]@{ dataCollectionRuleId = '/other' } }
try { & $removeBlock; throw 'Unrelated association accepted' }
catch { if ($_.Exception.Message -notlike '*unrelated data collection association*') { throw } }
if ($deletes.Count) { throw 'Deleted resources before rejecting unrelated association' }
$script:association = $ownedAssociation
$script:guestState = 'Off'
try { & $removeBlock; throw 'Stopped guest accepted' }
catch { if ($_.Exception.Message -notlike '*must be running*') { throw } }
if ($deletes.Count) { throw 'Deleted resources before rejecting stopped guest' }
$script:guestState = 'Running'
$script:disconnected = $false
$script:extensionDeleted = $false
& $removeBlock
if (-not $disconnected -or $deletes.Count -ne 4) { throw "Unexpected cleanup result: $($deletes -join ', ')" }
if ($deletes -contains "${groupPath}?api-version=2021-04-01") { throw 'Resource group was deleted' }
$VMName = @('LAB-SRV01')
$script:deletes = @()
$script:disconnected = $false
$script:extensionDeleted = $false
& $removeBlock
if (-not $disconnected -or $deletes.Count -ne 2) { throw 'Selected server cleanup changed shared monitoring resources' }
$prefixRemove = [scriptblock]::Create("param([string]`$VmPrefix)`n" + $source.Substring($source.IndexOf('### Remove ###'), $source.IndexOf('### 1. Choose and check the guests ###') - $source.IndexOf('### Remove ###')))
$VMName = $null
$script:machines = @($machine,
    [pscustomobject]@{ name = 'OTHER-SRV01'; tags = $owned.tags },
    [pscustomobject]@{ name = 'LAB-DEV-SRV01'; tags = $owned.tags })
$script:deletes = @()
$script:extensionDeleted = $false
& $prefixRemove -VmPrefix 'LAB'
if ($deletes.Count -ne 2 -or @($deletes | Where-Object { $_ -notlike '*/machines/LAB-SRV01/*' }).Count) {
    throw 'Prefix cleanup changed another environment or shared monitoring resources.'
}
$script:deletes = @()
& $prefixRemove -VmPrefix 'MISSING'
if ($deletes.Count) { throw 'An empty prefix selection deleted resources.' }
$script:machines = $null
$VMName = @('LAB-SRV01')

$chooseStart = $source.IndexOf('### 1. Choose and check the guests ###')
$chooseEnd = $source.IndexOf('Write-Host "Servers:')
$chooseBlock = [scriptblock]::Create($source.Substring($chooseStart, $chooseEnd - $chooseStart))
& {
    param($chooseBlock)
    $queries = New-Object 'System.Collections.Generic.List[object]'
    function Get-VM {
        $queries.Add($true)
        foreach ($name in 'LAB-SRV01', 'LAB-DEV-SRV01', 'DEMO2-SRV01', 'OTHER-DEMO-SRV01',
            'DEMO-SRV01', 'DEMO-SRV99', 'DEMO-DC01', 'DEMO-WEB01', 'DEMO-SQL01', 'DEMO-APP01', 'DEMO-DEV-SRV01') {
            [pscustomobject]@{ Name = $name; State = 'Running' }
        }
        if ($stoppedState) { [pscustomobject]@{ Name = 'DEMO-SRV02'; State = $stoppedState } }
    }
    $VmPrefix = 'DEMO'
    $VMName = $null
    . $chooseBlock
    if (($VMName -join ',') -ne 'DEMO-APP01,DEMO-DC01,DEMO-DEV-SRV01,DEMO-SQL01,DEMO-SRV01,DEMO-SRV99,DEMO-WEB01') {
        throw 'Arc prefix selection did not include every matching role/custom name or included unrelated guests.'
    }
    foreach ($stoppedState in 'Off', 'Paused') {
        $VMName = $null
        try { . $chooseBlock; throw 'A non-running prefix match was silently skipped.' }
        catch { if ($_.Exception.Message -notlike '*must be running*DEMO-SRV02*') { throw } }
        if ($VMName -notcontains 'DEMO-SRV02') { throw 'A non-running match was not included in the selected names.' }
    }
    $stoppedState = $null
    $VmPrefix = 'DEMO-DEV'
    $VMName = $null
    . $chooseBlock
    if (($VMName -join ',') -ne 'DEMO-DEV-SRV01') { throw 'A hyphenated prefix selected the wrong names.' }
    $VMName = @('LAB-SRV01', 'DEMO-WEB01')
    $beforeExplicit = $queries.Count
    . $chooseBlock
    if (($VMName -join ',') -ne 'LAB-SRV01,DEMO-WEB01' -or $queries.Count -ne $beforeExplicit) {
        throw 'Arc did not preserve explicit VM selection without prefix discovery.'
    }
    $VmPrefix = 'MISSING'
    $VMName = $null
    try { . $chooseBlock; throw 'Missing prefix silently accepted.' }
    catch { if ($_.Exception.Message -notlike 'No VMs named MISSING-*') { throw } }
} $chooseBlock
Write-Host 'PASS: Arc discovers every prefix match, reports non-running guests, preserves explicit selection, and keeps removal safeguards'
$start = $source.IndexOf('### 3. Connect the guests ###')
$end = $source.IndexOf('### 4. Monitoring ###')
$connectBlock = [scriptblock]::Create($source.Substring($start, $end - $start))
$credentials = @{ 'LAB-SRV01' = 'test-credential' }
function Get-AgentState { $null }
function Invoke-Arm {
    param($Method, $Path, $Body, $Allow)
    if ($Method -ne 'GET') { throw "Unexpected mutation: $Method $Path" }
    return [pscustomobject]@{ Status = 200; Body = $owned }
}
try { & $connectBlock; throw 'Existing Arc record accepted' }
catch { if ($_.Exception.Message -notlike '*remove it manually*') { throw } }
Write-Host 'PASS: ownership, continuation safety, and Arc removal safeguards'
