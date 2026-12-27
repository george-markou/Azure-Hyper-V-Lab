param([string]$Case, [string]$OutputPath)

$ErrorActionPreference = 'Stop'
if ($Case) {
    function Get-VM {
        if ($Case -eq 'failure') { throw 'Hyper-V inventory unavailable' }
        [pscustomobject]@{ Id = '11111111-1111-1111-1111-111111111111'; Name = 'LAB-DC01'; State = 'Running' }
        [pscustomobject]@{ Id = '22222222-2222-2222-2222-222222222222'; Name = 'OTHER'; State = 'Off' }
    }
    function Get-VMHardDiskDrive {
        param($VM)
        if ($VM.Name -eq 'LAB-DC01') { [pscustomobject]@{ Path = 'F:\VMS\Disks\LAB-DC01.vhdx' } }
    }
    $global:LASTEXITCODE = 0
    & (Join-Path $PSScriptRoot '../scenarios/Get-LabResetInventory.ps1') -OutputPath $OutputPath
    exit $LASTEXITCODE
}

$shell = (Get-Process -Id $PID).Path
$path = [System.IO.Path]::GetTempFileName()
try {
    & $shell -NoProfile -File $PSCommandPath -Case success -OutputPath $path
    if ($LASTEXITCODE -ne 0) { throw 'Successful scan process failed.' }
    $result = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($result.status -ne 'completed' -or @($result.vms).Count -ne 2 -or
        $result.vms[0].name -ne 'LAB-DC01' -or
        @($result.vms[0].disks)[0] -ne 'F:\VMS\Disks\LAB-DC01.vhdx' -or
        @($result.vms[1].disks).Count -ne 0) { throw 'Unexpected inventory results.' }

    & $shell -NoProfile -File $PSCommandPath -Case failure -OutputPath $path
    if ($LASTEXITCODE -ne 1) { throw 'Failed scan did not return an error exit code.' }
    $result = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($result.status -ne 'failed' -or $result.message -notmatch 'Hyper-V inventory unavailable') {
        throw 'Scan failure was not reported.'
    }
    Write-Host 'PASS: read-only inventory reports all VMs, attached disks, and scan errors'
}
finally {
    Remove-Item -LiteralPath $path -Force
}
