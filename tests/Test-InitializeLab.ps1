$ErrorActionPreference = 'Stop'
$path = Join-Path (Split-Path -Parent $PSScriptRoot) 'scenarios/Initialize-Lab.ps1'
$source = Get-Content -Raw -LiteralPath $path
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors }
$functions = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)
$body = $source.Substring($source.IndexOf("Show-LabProgress -Completed 0"))

foreach ($mode in 'existing', 'new', 'emptyIso', 'downloadError', 'applyError', 'bootError', 'unsafeBase') {
    & {
        param($mode, $functions, $body)
        foreach ($function in $functions) { . ([scriptblock]::Create($function.Extent.Text)) }
        $IsoPath = 'F:\VMS\ISO\WindowsServer2025Eval.iso'
        $BaseVhd = 'F:\VMS\Templates\WS2025-Base.vhdx'
        $labActivity = 'Lab bootstrap'
        $state = @{
            IsoExists = $mode -in 'existing', 'emptyIso', 'unsafeBase'
            BaseExists = $mode -in 'existing', 'unsafeBase'
            ReadOnly = $mode -eq 'existing'
            Downloads = 0; Creates = 0; Completed = 0; RemovedJobs = 0
            IsoUnmounts = 0; VhdUnmounts = 0; Percentages = @()
        }
        function Test-Path {
            param($LiteralPath)
            if ($LiteralPath -eq $IsoPath) { return $state.IsoExists }
            if ($LiteralPath -eq $BaseVhd) { return $state.BaseExists }
            return $false
        }
        function Get-Item {
            param($LiteralPath)
            [pscustomobject]@{ Length = $(if ($mode -eq 'emptyIso') { 0 } else { 1024 }); IsReadOnly = $state.ReadOnly }
        }
        function New-Item { param($Path, $ItemType, [switch]$Force) }
        function Remove-Item { param($LiteralPath, [switch]$Force) throw "Unexpected removal: $LiteralPath" }
        function Start-BitsTransfer {
            param($Source, $Destination, [switch]$Asynchronous, $DisplayName)
            if (-not $Asynchronous -or $Destination -ne "$IsoPath.partial" -or $Source -notlike 'https://go.microsoft.com/*') {
                throw 'Download did not use the official URL and partial destination.'
            }
            $state.Downloads++
            [pscustomobject]@{ JobId = 'test-job'; JobState = 'Transferring'; BytesTotal = 100; BytesTransferred = 50 }
        }
        function Get-BitsTransfer {
            param($Id)
            [pscustomobject]@{ JobId = $Id; JobState = $(if ($mode -eq 'downloadError') { 'Error' } else { 'Transferred' }); ErrorDescription = 'synthetic download error' }
        }
        function Complete-BitsTransfer { param($BitsJob) $state.Completed++ }
        function Remove-BitsTransfer { param($BitsJob) $state.RemovedJobs++ }
        function Start-Sleep { param($Seconds) }
        function Move-Item {
            param($LiteralPath, $Destination)
            if ($Destination -eq $IsoPath) {
                if ($state.Completed -ne 1) { throw 'ISO was published before download completion.' }
                $state.IsoExists = $true
            }
            elseif ($Destination -eq $BaseVhd) {
                if (-not $state.ReadOnly -or $state.VhdUnmounts -ne 1 -or $state.IsoUnmounts -ne 1) {
                    throw 'Base disk was published before preparation/cleanup completed.'
                }
                $state.BaseExists = $true
            }
            else { throw "Unexpected destination: $Destination" }
        }
        function Get-VHD { param($Path) [pscustomobject]@{ Attached = $false; VhdType = 'Dynamic'; ParentPath = $null } }
        function Mount-DiskImage { param($ImagePath, [switch]$PassThru) [pscustomobject]@{ ImagePath = $ImagePath } }
        function Get-Volume {
            param([Parameter(ValueFromPipeline)]$InputObject)
            process { [pscustomobject]@{ DriveLetter = 'D' } }
        }
        function Get-WindowsImage {
            param($ImagePath)
            [pscustomobject]@{ ImageName = 'Windows Server 2025 Datacenter (Desktop Experience)'; ImageIndex = 4 }
        }
        function New-VHD {
            param($Path, $SizeBytes, [switch]$Dynamic)
            if ($Path -notlike '*.building.vhdx' -or -not $Dynamic) { throw 'New base disk did not use an unpublished dynamic file.' }
            $state.Creates++
        }
        function Mount-VHD { param($Path, [switch]$Passthru) [pscustomobject]@{ Number = 2 } }
        function Get-Disk {
            param([Parameter(ValueFromPipeline)]$InputObject)
            process { $InputObject }
        }
        function Initialize-Disk { param([Parameter(ValueFromPipeline)]$InputObject, $PartitionStyle) process {} }
        function New-Partition {
            param([Parameter(ValueFromPipeline)]$InputObject, $Size, [switch]$AssignDriveLetter, [switch]$UseMaximumSize)
            process { [pscustomobject]@{ DriveLetter = $(if ($UseMaximumSize) { 'F' } else { 'E' }) } }
        }
        function Format-Volume {
            param([Parameter(ValueFromPipeline)]$InputObject, $FileSystem, $Confirm)
            process {}
        }
        function Expand-WindowsImage {
            param($ImagePath, $Index, $ApplyPath)
            if ($mode -eq 'applyError') { throw 'synthetic apply error' }
        }
        function bcdboot.exe { $global:LASTEXITCODE = if ($mode -eq 'bootError') { 7 } else { 0 } }
        function Set-Partition {
            param([Parameter(ValueFromPipeline)]$InputObject, $GptType)
            process {}
        }
        function Dismount-VHD { param($Path) $state.VhdUnmounts++ }
        function Dismount-DiskImage { param($ImagePath) $state.IsoUnmounts++ }
        function Set-ItemProperty { param($LiteralPath, $Name, $Value) $state.ReadOnly = $Value }
        function Write-Progress {
            param($Id, $ParentId, $Activity, $Status, $PercentComplete, [switch]$Completed)
            if ($Activity -eq 'Lab bootstrap' -and -not $Completed) { $state.Percentages += $PercentComplete }
        }
        $failure = $null
        try { & ([scriptblock]::Create($body)) }
        catch { $failure = $_.Exception.Message }
        switch ($mode) {
            'existing' {
                if ($failure -or $state.Downloads -or $state.Creates -or ($state.Percentages -join ',') -ne '0,33,66,100') {
                    throw "Existing files were not safely reused: $failure"
                }
            }
            'new' {
                if ($failure -or -not $state.BaseExists -or $state.Downloads -ne 1 -or $state.Creates -ne 1 -or
                    $state.RemovedJobs -or ($state.Percentages -join ',') -ne '0,33,66,100') {
                    throw "Bootstrap did not prepare and verify new files: $failure"
                }
            }
            'emptyIso' { if ($failure -notlike '*existing ISO*empty*' -or $state.Creates) { throw 'An empty existing ISO was accepted.' } }
            'downloadError' {
                if ($failure -notlike '*synthetic download error*' -or $state.Creates -or $state.IsoExists -or $state.RemovedJobs -ne 1) {
                    throw 'Failed BITS download was published or not cleaned up.'
                }
            }
            'applyError' {
                if ($failure -ne 'synthetic apply error' -or $state.BaseExists -or $state.IsoUnmounts -ne 1 -or $state.VhdUnmounts -ne 1) {
                    throw 'Failed image application was published or left mounted.'
                }
            }
            'bootError' {
                if ($failure -notlike '*bcdboot failed with exit code 7*' -or $state.BaseExists -or $state.VhdUnmounts -ne 1) {
                    throw 'A base disk with failed boot setup was published.'
                }
            }
            'unsafeBase' { if ($failure -notlike '*must be non-empty and read-only*' -or $state.Creates) { throw 'An unsafe existing base disk was accepted or replaced.' } }
        }
        Write-Host "PASS: Bootstrap $mode"
    } $mode $functions $body
}
