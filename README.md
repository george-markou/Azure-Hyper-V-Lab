# Azure Hyper-V Lab

Build a Windows Server 2025 Hyper-V learning lab in Azure.

**Deploy the host > Bootstrap > Active Directory > optional IIS/SQL, Windows clients, or Azure Arc.**

## What is deployed

- A Windows Server 2025 VM with nested virtualization, Trusted Launch, and Premium SSDs, including a 512 GiB data disk.
- Hyper-V, DHCP, and NAT networking. Host setup installs Chocolatey, the NuGet package provider, Az PowerShell, Azure CLI, and PowerShell 7.
- A desktop launcher. Bootstrap downloads the guest ISO and prepares its base disk when you start it.
- By default, a managed identity with resource-group permissions for Azure Arc.

Host setup does not install the Windows Containers feature, AzCopy, Windows Admin Center, Azure Storage Explorer, or 7-Zip. It does not uninstall them if they are already present.

## Architecture

![Azure Hyper-V Lab resource deployment architecture](./images/azure-hyperv-lab.png)

Base host only; optional identity, role assignments, and Arc resources are not shown.

## Before you deploy

- **Costs:** Check [Azure pricing](https://azure.microsoft.com/pricing/details/virtual-machines/windows/). Deallocate the host when idle; disks and other retained resources still cost money.
- **RDP:** The default allows any IP. Set `rdpSourceAddressPrefix` to your trusted public IP/CIDR or use Bastion.
- **Permissions:** Deployment needs resource and role-assignment permissions. Host code can use the identity's resource-group access. Set `assignManagedIdentity=false` for interactive Arc sign-in instead; existing role assignments remain.
- **Availability:** Default size: `Standard_D8s_v5`. Check regional availability and vCPU quota. Allowed sizes support nested virtualization and Premium SSDs.
- **Disposable lab:** Use a lab-only password. Guest setup temporarily stores it in plaintext; failed setup may leave it behind. Deleting the Azure VM also deletes its OS/data disks. Back up needed data.

## Deploy

### Azure portal

[![Deploy to Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Fgeorge-markou%2FAzure-Hyper-V-Lab%2Fmain%2Fmain.json)

1. Click **Deploy to Azure** and choose your subscription, resource group, and region.
2. Enter administrator credentials and a VM name of up to 15 letters/numbers.
3. Choose an available size, restrict RDP to your IP, and deploy.

The button and VM extensions use this repository's published `main` branch. Publish matching templates and scripts together.

<details>
<summary>Deploy with Azure CLI instead</summary>

### Azure CLI

From the repository directory, deploy the local Bicep template to an existing resource group:

```sh
az deployment group create \
  --resource-group my-resource-group \
  --template-file main.bicep \
  --parameters computerName=HyperVLab01 AdminUsername=labadmin \
    rdpSourceAddressPrefix=203.0.113.10/32
```

Replace the example RDP address with your IP. Azure CLI prompts securely for `AdminPassword`. The local template is used, but extensions still download published scripts. Add `assignManagedIdentity=false` if needed.

</details>

## Connect and use the lab

1. In **Extensions + applications**, wait for both VM extensions to finish.
2. Connect to the VM's public IP using **Remote Desktop** and your deployment credentials.
3. Double-click **Hyper-V Lab Studio** on its desktop.

Host setup disables Server Manager's automatic launch at logon for all users; it can still be opened manually. This applies to newly configured hosts, not existing deployments, and a domain policy can override it.

New host installations register a per-user default wallpaper for the next desktop sign-in. It replaces a blank or Windows-supplied wallpaper only; existing custom or policy-managed backgrounds are left alone and users can change it later. Remote Desktop settings may suppress wallpaper. Wallpaper setup errors are logged to `%LOCALAPPDATA%\AzureHyperVLab\wallpaper.log`.

## Guided lab launcher

The following screenshots are **simulated HTML previews**, not captures of the Windows app or a live deployment. They illustrate the current WPF layout; appearance and progress vary by system.

![Simulated preview of the Hyper-V Lab Studio home screen](./images/studio-home-preview.png)

### C# WPF launcher

Host setup downloads the self-contained C# launcher and matching PowerShell scripts from the pinned `launcher-v0.1.7` GitHub Release, verifies the archive against the release checksum, and installs them locally. It creates desktop and Start menu shortcuts. The checksum detects download corruption; it is not an independent authenticity guarantee. The former [HTA launcher](./archive/LabLauncher.hta) is archived and no longer installed.

**Release prerequisite:** `launcher-v0.1.7` must be published before deploying this host setup; otherwise installation fails. The [release workflow](./.github/workflows/launcher-release.yml) builds and publishes the archive when its matching tag is pushed. Publish the release from the same commit as the host scripts, and update the pinned version and project version together for subsequent releases.

The [WPF launcher](./launcher) has not yet been validated end-to-end on a Windows Hyper-V host. To build it on Windows with the .NET 10 SDK:

```powershell
dotnet publish .\launcher\LabStudio.csproj -c Release -r win-x64 --self-contained
```

The executable in `launcher\bin\Release\net10.0-windows\win-x64\publish` uses the scripts and configuration in `F:\VMS\Scenarios`. Copy the complete publish directory when testing a manual build. Do not use the launcher for production or run it alongside another launcher while a build is starting.

**Review VMs** scans the host without making changes. No VM is selected automatically and ownership is not inferred. Select up to 20 VMs, review their names and attached disk paths, then explicitly confirm permanent removal. Running VMs are forcibly powered off; their configurations and eligible attached disks are deleted. The operation reports progress and any partial results.

Removal blocks if the selection changes or a selected VM has checkpoints, an unavailable or shared disk, an unsafe path, or a known dependent disk. Only VHDX files directly under `F:\VMS\Disks` are eligible. It checks VM and checkpoint attachments and virtual disk chains visible on this host and under that directory, but cannot rule out offline dependencies elsewhere or changes made concurrently by other tools. Do not change Hyper-V configuration during removal. Bootstrap files and Azure resources are preserved; disconnect Azure Arc beforehand if appropriate. Update the app, [inventory](./scenarios/Get-LabResetInventory.ps1), and [removal script](./scenarios/Remove-LabSelectedVMs.ps1) together.

The WPF layout scales with window width and height using Windows' device-independent units and scrolls vertically when needed. It adjusts again when the window is resized.

During a build, phase tiles show completed, active and pending stages when the runner reports them. Older runs without stage information show awaiting progress where the phase cannot be determined.

The build is unsigned. Microsoft Defender or SmartScreen may warn or block it. For public distribution, sign release binaries with a trusted code-signing certificate and timestamp, then follow Microsoft's submission and reputation guidance; signing does not guarantee acceptance. Do not disable Defender or add exclusions to work around warnings.

No commands are needed for the steps below.

The launcher grows automatically on wide screens and adjusts when you resize its window.
After updating the launcher, close and reopen it.
On opening, Bootstrap checks for the Server ISO and base disk. When both are present it shows **Files found** and does not start Bootstrap again; file presence alone does not establish that they are valid. A completed run reports **Ready**, while a failed run reports **Needs attention**.
The build monitor shows elapsed time and completed steps when available, and the final duration when the runner records a completion time. Select **Show advanced settings** to change the domain or DC address.
**Review VMs** lets you select and confirm individual VMs for removal; it does not automatically identify lab ownership.

### Step-by-step: build your first lab

**First Bootstrap. Then Active Directory (AD). Add the other scenarios only if you want them.**

#### 1. Run Bootstrap first

1. Click the **Bootstrap** card.
2. If the files are missing, click **Start Bootstrap**, confirm, and approve Windows elevation.
3. Wait for **100%** and **Setup completed**. No password is needed.

If both files are already present, the screen shows **Files already present** and does not start Bootstrap.

![Simulated Bootstrap preview showing existing files](./images/studio-bootstrap-preview.png)

#### 2. Build Active Directory next

1. Click the **Active Directory** card.
2. For your first lab, leave the settings as shown below.
3. Click **Start build**, confirm, and allow Windows to continue.
4. Choose a password just for this lab. Enter it in the **Windows password dialog** and keep it for later.

![Simulated Active Directory setup preview](./images/studio-ad-preview.png)

#### 3. Watch progress

- **Running** means it is still working. Wait.
- **100%** with **Setup completed** means it is finished.
- If setup fails, expand **Setup activity** and read the error before trying again.
- Answer confirmation questions with **Send response**. Never enter passwords there.

![Simulated progress preview showing setup phases](./images/studio-progress-preview.png)

#### 4. Open your new lab

Open **Hyper-V Manager**, connect to `LAB-DC01`, and sign in as `CORP\Administrator` with your lab password. Open **Active Directory Users and Computers** to see the sample directory.

#### 5. Add a web app (optional)

1. Finish AD first and keep `LAB-DC01` running. Read the [requirements and SQL terms](#create-the-iis-and-sql-lab).
2. Click **Web + SQL**. Use the same settings and password as AD.
3. Click **Start build**, confirm, and allow Windows to continue.
4. When finished, expand **Setup activity**. Open the reported `http://...:8080/` address in a browser on the Azure VM. On the web server, use the **Zava - Meals and Greens** desktop shortcut, available to all users.

#### 6. Connect to Azure Arc (optional)

1. Read the [Arc requirements](#before-connecting) first. Keep the servers you want to connect running.
2. Click **Azure Arc** and choose a prefix or explicit VM names. You can connect AD servers without adding the web app.
3. Click **Connect servers**, confirm, allow Windows to continue, and enter their local Administrator password in the Windows dialog.
4. Check the Azure subscription and server names in the confirmation prompt. If correct, answer `yes` and click **Send response**.
5. When finished, find your servers under **Azure Arc > Machines** in the Azure portal. Azure services may cost money.

#### 7. Add Windows 11 clients (optional)

1. Finish AD and keep the matching domain controller running. Use the same domain settings and lab password.
2. Read and follow the registration and evaluation terms at the [Microsoft Evaluation Center](https://www.microsoft.com/en-us/evalcenter/evaluate-windows-11-enterprise).
3. Select **Windows 11**, choose one or two clients, and start the build. The first build creates a reusable 80 GB dynamic, read-only base disk, `F:\VMS\Templates\W11-Base.vhdx`. If the ISO is needed and missing, the English (United States), x64 Windows 11 Enterprise evaluation ISO is downloaded from Microsoft to `F:\VMS\ISO\Windows11EnterpriseEval.iso`; an existing ISO is reused. Later builds reuse the base disk and do not need the ISO. Allow internet access and enough free space for the first build. Each client uses 4 GB RAM and a differencing disk that grows from the base disk, so keep the base disk while any client uses it.
4. Client setup is configured to run unattended: the answer file hides the license, account, OEM registration, and wireless pages, so review the evaluation license terms before you start. It creates a local administrator named `LabAdmin` and enables the built-in `Administrator` account for setup, both with the lab password. If setup still waits for input, connect to the client in Hyper-V Manager and complete the prompt.
5. Once complete, connect to `LAB-PC01` (and `LAB-PC02`, if selected) and sign in with a lab domain account. Custom prefixes change these names.

The evaluation lasts 90 days and requires activation. The ISO download times out after two hours; inspect and remove any `.iso.partial` file before retrying. To rebuild the base disk, for example from a newer ISO, remove all Windows 11 clients first, then delete `W11-Base.vhdx`. This scenario uses Generation 2 VMs with Secure Boot and a virtual TPM. ISO image layout, setup prompts, and virtual TPM support must be verified on your host; a failed or stopped build may leave VMs, disks, and temporary plaintext credentials behind. Inspect the guest console and disks before retrying. To remove clients, use **Review VMs** and select only the clients you intend to remove; remove any corresponding AD computer or Arc resources separately.

#### 8. Close the window

Click **Exit** or close the window. If a build is running and supports stopping, the confirmation asks whether to stop it:

- **Yes:** request a stop and wait for it before closing. Existing VMs and disks stay.
- **No:** keep the build running and exit. Reopen the shortcut to check it later.
- **Cancel:** stay in the window.

Stopping does not undo completed work. Some installers may keep running inside the lab. If a stop was already requested or the runner does not support stopping, the exit confirmation differs.

#### 9. Review or remove VMs

Select **Review VMs**, then **Scan host VMs**. Select the VMs you intend to remove, review the attached disks, and choose **Review selected VMs for removal**. The final confirmation lists the selected items and explains the safety checks and limitations.

![Simulated VM review preview with no VMs selected](./images/studio-review-preview.png)

<details>
<summary>More details (optional)</summary>

### Progress details

Percentages count completed steps, not time remaining. Downloads have separate progress; Arc may show **Working...** until finished. The environment map shows chosen settings, not live VM state.

### Bootstrap the lab

[Initialize-Lab.ps1](./scenarios/Initialize-Lab.ps1) prepares `F:\VMS\ISO\WindowsServer2025Eval.iso` and an 80 GB dynamic, read-only `F:\VMS\Templates\WS2025-Base.vhdx`. It creates no VMs, reuses valid files, and never overwrites a final base disk. Keep any parent disk used by existing guests.

AD/IIS require the base disk. A download times out after two hours; inspect partial ISO and `.building.vhdx` files after interruption. Direct use in elevated Windows PowerShell:

```powershell
& 'F:\VMS\Scenarios\Initialize-Lab.ps1'
```

Custom paths require `-IsoPath` / `-BaseVhd` on Bootstrap and the matching `-BaseVhd` on AD/IIS. The launcher uses default paths. VM files live in `F:\VMS`; scenario scripts and run records live in `F:\VMS\Scenarios`.

### Multiple environments on one host

Use a unique prefix, DNS domain, NetBIOS name, and unused DC IP for each environment. Prefixes allow 1-9 letters/digits with internal hyphens. DC IPs must be `172.16.0.2-9` or `172.16.0.101-254`; `.10-.100` belongs to DHCP. Check offline guests too.

All labs share `Nat-Switch`, the `172.16.0.0/24` subnet, and the base disk: **they are not network-isolated**. Guests use their own DC for DNS without changing shared DHCP options. Build one at a time and reuse the same settings/password for IIS/SQL.

Example second environment, in elevated Windows PowerShell:

```powershell
& 'F:\VMS\Scenarios\Deploy-ADScenario.ps1' -VmPrefix DEMO `
    -DomainName demo.lab.internal -NetBiosName DEMO -DcIp 172.16.0.6
& 'F:\VMS\Scenarios\Deploy-WebSqlScenario.ps1' -VmPrefix DEMO `
    -DomainName demo.lab.internal -NetBiosName DEMO -DcIp 172.16.0.6
```

Existing guests keep their DNS settings. Inspect old scope-wide DHCP DNS options before changing them.

### Logs, reconnection, and stopping

- Run and elevate under the same host administrator account. Reopening restores the active build, not a new runner. Confirmation prompts expire after 30 minutes.
- Guest sign-in may fail temporarily while Windows starts. The launcher reports retries without assuming the password is wrong; a timeout still reports the underlying error. Guest setup prompts cannot yet be resolved from the launcher.
- Logs are in `F:\VMS\Scenarios\Runs\<run-id>`. They may contain VM/subscription details; inspect before sharing. Passwords are not stored in these run records or runner arguments.
- Stop requests affect only the owning scenario runner, not VM power or Azure resources. Cleanup is not guaranteed; dismiss open credential/sign-in dialogs if stopping is delayed.
- A sent stop cannot be undone. **Exit when stopped** re-arms closing; stop failures keep the window open. Older runners may not support stopping.
- Failed/interrupted builds do not automatically resume or roll back. Inspect guests, disks, and stale/malformed run records before retrying; do not delete active records blindly.

### Install on an existing host

After active builds finish, download the pinned release archive and its checksum from [GitHub Releases](https://github.com/george-markou/Azure-Hyper-V-Lab/releases). Verify the archive's SHA-256 against the checksum, then copy its `app` directory to a local folder and its `scenarios` scripts to `F:\VMS\Scenarios`. Keep existing configuration, ISO, and base disk. Run `LabStudio.exe` from the copied app directory. Upgrade the app and scripts together.

Fresh deployments create the identity configuration automatically. For a first manual installation:

```powershell
# Use $false if this host was deployed without the scenario's managed identity.
@{ useManagedIdentity = $true } | ConvertTo-Json |
    Set-Content -LiteralPath 'F:\VMS\Scenarios\LabLauncher.config.json' -Encoding ASCII
```

Use only trusted release files and scripts. Arc also requires [64-bit PowerShell 7](https://learn.microsoft.com/en-us/powershell/scripting/install/installing-powershell-on-windows). A disabled scenario button reports its missing prerequisite.

</details>

## Optional Active Directory lab

The [AD script](./scenarios/Deploy-ADScenario.ps1) creates `corp.lab.internal`, `LAB-DC01` at `172.16.0.5`, and members `LAB-SRV01` and `LAB-SRV02`. Sign in as `CORP\Administrator`.

Ten fictional employees have populated names, jobs, department, company, address, and domain-based email. Company: **Helios Business Services SA**, **24 Helios Avenue, Athens, Attica 10563, Greece**.

| Department | Staff / manager security groups | Sample employees |
| --- | --- | --- |
| IT | `LAB-IT` / `LAB-IT-MGR` | Nikos Papadopoulos (IT Manager), Eleni Dimitriou (IT Support Specialist) |
| Finance | `LAB-FINANCE` / `LAB-FINANCE-MGR` | Maria Georgiou (Finance Manager), Georgios Nikolaou (Financial Analyst) |
| Human Resources | `LAB-HR` / `LAB-HR-MGR` | Anna Konstantinou (HR Manager), Dimitris Ioannou (Recruitment Specialist) |
| Sales | `LAB-SALES` / `LAB-SALES-MGR` | Sofia Andreou (Sales Manager), Kostas Pappas (Account Executive) |
| Operations | `LAB-OPERATIONS` / `LAB-OPERATIONS-MGR` | Katerina Alexiou (Operations Manager), Panagiotis Vasileiou (Service Coordinator) |

Everyone joins **Lab Users** and their staff group; managers also join the manager group. All eleven groups are global security groups, not admin roles. Accounts use `firstname.surname` and the lab password. New builds create these objects; existing accounts are not migrated.

### Create the AD lab

Complete Bootstrap, then use the launcher steps above. Default guests can use 12 GB of RAM, plus host memory. Existing member VMs/disks are never overwritten; an existing DC is checked before reuse. Inspect failed guests for leftover setup credentials.

When rebuilding members with the same DC, the scenario reuses existing sample users, groups, and the sample GPO. It keeps existing user details and passwords, restores missing group memberships and GPO links, and reapplies the sample GPO's Server Manager setting.

### Choose the number of member servers

Choose 1-4 members before building (default: 2). Direct use in elevated Windows PowerShell:

```powershell
& 'F:\VMS\Scenarios\Deploy-ADScenario.ps1' -MemberCount 3
```

### Remove the AD lab

[Disconnect Arc](#disconnect-the-arc-lab) and [remove IIS/SQL](#remove-the-iis-and-sql-lab) first. **This permanently deletes the named VMs/disks**, keeping the base disk and shared DHCP. Review names and substitute your prefix before running in elevated Windows PowerShell.

```powershell
foreach ($vm in 'LAB-DC01', 'LAB-SRV01', 'LAB-SRV02', 'LAB-SRV03', 'LAB-SRV04') {
    $guest = Get-VM -Name $vm -ErrorAction SilentlyContinue
    if ($guest) {
        if ($guest.State -ne 'Off') { Stop-VM -Name $vm -TurnOff -Force }
        Remove-VM -Name $vm -Force
    }
    $disk = "F:\VMS\Disks\$vm.vhdx"
    if (Test-Path -LiteralPath $disk) { Remove-Item -LiteralPath $disk -Force }
}
```

## Optional IIS and SQL Express lab

The [IIS/SQL script](./scenarios/Deploy-WebSqlScenario.ps1) adds:

| VM | Role |
| --- | --- |
| `LAB-WEB01` | IIS and **Zava - Meals and Greens** on TCP port 8080 |
| `LAB-SQL01` | SQL Server Express and the application's database on TCP port 1433 |

Zava is a fictional healthy-meals company. Browse the sample menu and send a meal request (1-200 characters). The kitchen board shows the latest 100 requests saved in SQL. Menu and prices are fixed examples; there are no real orders or payments.

The app uses the web VM's computer account for SQL. **Lab only:** anonymous HTTP, no required SQL encryption, and access from the shared lab subnet. It is not published to the internet; do not enter sensitive data.

### Create the IIS and SQL lab

Keep the AD DC running and reuse its settings/password. `LAB-WEB01`, `LAB-SQL01`, and their disks must not exist. Budget another 8 GB of RAM (up to 20 GB for AD + app guests, plus host memory).

Running accepts the [SQL license terms](https://aka.ms/useterms) and [privacy notice](https://learn.microsoft.com/sql/sql-server/sql-server-privacy). After success, open the reported `http://...:8080/` URL on the host. Direct use in elevated Windows PowerShell:

```powershell
& 'F:\VMS\Scenarios\Deploy-WebSqlScenario.ps1'
```

For custom environments, pass the matching `-VmPrefix`, `-DomainName`, `-NetBiosName`, and `-DcIp`.

<details>
<summary>Update an existing app (advanced)</summary>

### Update the app on an existing lab

Copy the updated scenario script to the host. **Do not rerun deployment.** This elevated Windows PowerShell command replaces only the page, preserving SQL and saved requests (including old notes). Substitute your VM/domain names:

```powershell
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    'F:\VMS\Scenarios\Deploy-WebSqlScenario.ps1', [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw 'The scenario script contains syntax errors.' }
$assignment = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left.Extent.Text -eq '$app'
}, $true)
if (-not $assignment -or
    $assignment.Right.Expression -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) {
    throw 'The app page was not found in the scenario script.'
}
$app = $assignment.Right.Expression.Value
$credential = Get-Credential -UserName 'CORP\Administrator' -Message 'Lab domain administrator'
Invoke-Command -VMName 'LAB-WEB01' -Credential $credential -ScriptBlock {
    Set-Content -LiteralPath 'C:\inetpub\HyperVLabApp\Default.aspx' -Value $using:app -Encoding UTF8 -ErrorAction Stop
}
```

Refresh the app in your browser.

</details>

### Remove the IIS and SQL lab

[Disconnect Arc](#disconnect-the-arc-lab) first. **This permanently deletes both VMs/disks, including SQL data**, but keeps AD and the base disk. Review names/paths before running in elevated Windows PowerShell.

```powershell
foreach ($vm in 'LAB-WEB01', 'LAB-SQL01') {
    $guest = Get-VM -Name $vm -ErrorAction SilentlyContinue
    if ($guest) {
        if ($guest.State -ne 'Off') { Stop-VM -Name $vm -TurnOff -Force }
        Remove-VM -Name $vm -Force
    }
    $disk = "F:\VMS\Disks\$vm.vhdx"
    if (Test-Path -LiteralPath $disk) { Remove-Item -LiteralPath $disk -Force }
}
```

Review remaining AD computer/DNS records. Remove IIS/SQL before its DC.

## Optional Azure Arc lab

The [Arc script](./scenarios/Deploy-ArcScenario.ps1) connects **all VMs named `LAB-*`**, including DC, SQL, WEB, SRV, and custom names, to the host's Azure resource group/region. All matching VMs must be running; stopped matches are reported, not skipped. It creates no VMs. Use `-VmPrefix` for another prefix or `-VMName` for explicit targets.

### Before connecting

Start target guests with internet access and a shared local Administrator password. Register these providers once in the host's subscription, using an authorized account in **Azure Cloud Shell (Bash)**:

```sh
az account set --subscription "<subscription-id>"

for p in Microsoft.HybridCompute Microsoft.GuestConfiguration Microsoft.HybridConnectivity; do
  az provider register --namespace "$p" --wait
done
```

### Connect the servers

Use the launcher steps above. Verify subscription, resource group, and server names before answering `yes`. Identity is used when configured; otherwise sign in to Azure. New roles can take 10 minutes to propagate.

The launcher only connects and verifies servers; it does not add monitoring. Short-lived agent tokens may be visible to local administrators.

### Connect a specific server without monitoring

In elevated **PowerShell 7**:

```powershell
& 'F:\VMS\Scenarios\Deploy-ArcScenario.ps1' -VMName 'LAB-SRV01' -UseManagedIdentity
```

Enter its local Administrator password and confirm. Omit `-UseManagedIdentity` for interactive sign-in. For optional monitoring, also register `Microsoft.Monitor` and `Microsoft.Insights`, then add `-EnableMonitoring`. Metrics can take several minutes; [additional services may cost money](https://azure.microsoft.com/pricing/details/monitor/).

### Disconnect the Arc lab

Disconnect before deleting/rebuilding guests. Start them, then run in elevated **PowerShell 7**, enter the local Administrator password, and confirm the server list:

```powershell
& 'F:\VMS\Scenarios\Deploy-ArcScenario.ps1' -Remove -UseManagedIdentity
```

- **Bare `-Remove` targets all Arc servers owned by this host and shared monitoring resources.**
- Add `-VMName 'LAB-SRV01'` or `-VmPrefix DEMO` for scoped removal; shared monitoring stays. Explicit VM names take precedence.
- Prefix removal only selects standard `DC`, `SRV`, `WEB`, and `SQL` numbered names. Use `-VMName` to disconnect custom names.
- Omit `-UseManagedIdentity` for interactive sign-in.
- Unrelated resources/extensions are not removed; ownership conflicts require inspection. The resource group is kept.

## Delete the whole lab

**This permanently deletes everything in the resource group**, including unrelated resources. Back up anything you need first.

1. In the Azure portal, open **Resource groups** and select the lab's resource group.
2. Check that the group contains only resources you are happy to delete.
3. Select **Delete resource group**, type its name, and confirm.

This deletes the Azure host and its disks, including the nested Hyper-V VMs and their data. Arc servers and monitoring resources in the same group are also deleted. Check for any Arc or other lab resources placed in a different resource group; those remain and need separate cleanup. If you connected other machines that will remain, disconnect their Arc agents before deleting the group.

## Troubleshooting

- **VM unavailable:** Check region, capacity, and vCPU quota; try another allowed size.
- **Host extension failed:** Read Azure extension logs. The Custom Script Extension has a 90-minute limit; see [troubleshooting](https://learn.microsoft.com/en-us/azure/virtual-machines/extensions/custom-script-windows). Inspect unexpected disks/`F:` before rerunning with a new `timestamp`.
- **Launcher/file-lock errors:** Update the launcher and [runner](./scenarios/Invoke-LabScenario.ps1) together after the active run ends. Inspect blocked files and partial guests; do not delete active records or disable security software.
- **Arc stops with `get_BufferSize is not implemented`:** Replace the host's [runner](./scenarios/Invoke-LabScenario.ps1) with the updated file, then retry Arc. Do not delete your guests.
- **Invalid credentials:** Check the password and guest console; Windows may still be starting or awaiting setup.
- **No guest network:** Check `Nat-Switch`, NAT, DHCP, and guest settings.

Live Windows/Hyper-V, native dialogs, cancellation, and Arc still need real-host validation; automated tests do not replace it.

## Learn more

- [Windows Server Hyper-V learning path](https://learn.microsoft.com/en-us/training/paths/windows-server-hyper-v-virtualization/)
- [Nested virtualization for Hyper-V](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/nested-virtualization)
- [Microsoft Evaluation Center](https://www.microsoft.com/evalcenter/)
- [MSLab GitHub project](https://github.com/microsoft/MSLab)
- [Azure Arc Jumpstart ArcBox](https://github.com/microsoft/azure_arc)
