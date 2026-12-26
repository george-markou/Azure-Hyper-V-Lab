# Azure Hyper-V Lab

Build a Windows Server 2025 Hyper-V learning lab in Azure.

**Deploy the host > Bootstrap > Active Directory > optional IIS/SQL or Azure Arc.**

## What is deployed

- A Windows Server 2025 VM with nested virtualization, Trusted Launch, and Premium SSDs, including a 512 GiB data disk.
- Hyper-V, DHCP, NAT networking, and Windows/Azure management tools.
- A desktop launcher. Bootstrap downloads the guest ISO and prepares its base disk when you start it.
- By default, a managed identity with resource-group permissions for Azure Arc.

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
3. Double-click **Azure Hyper-V Lab** on its desktop.

## Guided lab launcher

No commands are needed for the steps below.

The launcher grows automatically on wide screens and adjusts when you resize its window.
After replacing the [launcher file](./scenarios/LabLauncher.hta), close and reopen it.

### Step-by-step: build your first lab

**First Bootstrap. Then Active Directory (AD). Add the other scenarios only if you want them.**

*Screenshots are previews, not a live Windows lab.*

#### 1. Run Bootstrap first

1. Click **Bootstrap** on the left.
2. Click **Start Bootstrap**, confirm, and click **Yes** when Windows asks for permission.
3. Wait for green **100%** and **Setup completed**. No password is needed.

![Bootstrap setup panel with Start Bootstrap and Show details (simulated preview)](./images/lab-launcher-bootstrap.png)

#### 2. Build Active Directory next

1. Click **Active Directory** on the left.
2. For your first lab, leave the settings as shown below.
3. Click **Start build**, confirm, and allow Windows to continue.
4. Choose a password just for this lab. Enter it in the **Windows password dialog** and keep it for later.

![Active Directory configuration after Bootstrap with default LAB settings (simulated preview)](./images/lab-launcher-ad.png)

#### 3. Watch progress

- **Running** means it is still working. Wait.
- Green **100%** with **Setup completed** means it is finished.
- Red means something failed. Click **Show details** and read the error before trying again.
- Answer confirmation questions with **Send response**. Never enter passwords there.

![AD build monitor with Running sidebar status and connected setup timeline (simulated preview)](./images/lab-launcher-progress.png)

#### 4. Open your new lab

Open **Hyper-V Manager**, connect to `LAB-DC01`, and sign in as `CORP\Administrator` with your lab password. Open **Active Directory Users and Computers** to see the sample directory.

#### 5. Add a web app (optional)

1. Finish AD first and keep `LAB-DC01` running. Read the [requirements and SQL terms](#create-the-iis-and-sql-lab).
2. Click **IIS + SQL Express**. Use the same settings and password as AD.
3. Click **Start build**, confirm, and allow Windows to continue.
4. When finished, click **Show details**. Open the reported `http://...:8080/` address in a browser on the Azure VM.

![IIS and SQL Express configuration reusing the AD environment settings (simulated preview)](./images/lab-launcher-web.png)

#### 6. Connect to Azure Arc (optional)

1. Read the [Arc requirements](#before-connecting) first. Keep the servers you want to connect running.
2. Click **Azure Arc** and choose those servers. You can connect AD servers without adding the web app.
3. Click **Start build**, confirm, allow Windows to continue, and enter their local Administrator password in the Windows dialog.
4. Click **Show details** and check the Azure subscription and server names. If correct, answer `yes` and click **Send response**.
5. When finished, find your servers under **Azure Arc > Machines** in the Azure portal. Azure services may cost money.

![Azure Arc configuration with explicit VM names selected (simulated preview)](./images/lab-launcher-arc.png)

#### 7. Close the window

Click **Exit** at the top right. If a build is running, choose:

- **Keep running and exit:** close the window, but let the build continue. Reopen the shortcut to check it later.
- **Stop and exit:** ask the build to stop, then close when confirmed. Existing VMs and disks stay.
- **Cancel:** stay in the window.

![Exit dialog offering Stop and exit, Keep running and exit, and Cancel during a build (simulated preview)](./images/lab-launcher-exit.png)

Stopping does not undo completed work. Some installers may keep running inside the lab. Use **Exit**, not window **X**, to request a stop.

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
- Logs are in `F:\VMS\Scenarios\Runs\<run-id>`. They may contain VM/subscription details; inspect before sharing. Passwords are not stored in these run records or runner arguments.
- Stop requests affect only the owning scenario runner, not VM power or Azure resources. Cleanup is not guaranteed; dismiss open credential/sign-in dialogs if stopping is delayed.
- A sent stop cannot be undone. **Exit when stopped** re-arms closing; stop failures keep the window open. Older runners may not support stopping.
- Failed/interrupted builds do not automatically resume or roll back. Inspect guests, disks, and stale/malformed run records before retrying; do not delete active records blindly.

### Install on an existing host

Copy the scripts, HTA, and assets from [scenarios](./scenarios) into `F:\VMS\Scenarios`. Upgrade them together after active builds finish; keep existing configuration, ISO, and base disk. Open `LabLauncher.hta` with **Microsoft HTML Application Host**.

Fresh deployments create the identity configuration automatically. For a first manual installation:

```powershell
# Use $false if this host was deployed without the scenario's managed identity.
@{ useManagedIdentity = $true } | ConvertTo-Json |
    Set-Content -LiteralPath 'F:\VMS\Scenarios\LabLauncher.config.json' -Encoding ASCII
```

Use only trusted HTA/scripts. Windows HTML Application Host and ActiveX must be allowed by organizational policy; do not bypass restrictions. Arc also requires [64-bit PowerShell 7](https://learn.microsoft.com/en-us/powershell/scripting/install/installing-powershell-on-windows). A disabled button reports its missing prerequisite.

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

The [Arc script](./scenarios/Deploy-ArcScenario.ps1) connects running numbered `LAB-SRV` guests to the host's Azure resource group/region. It creates no VMs. Use `-VmPrefix` for another lab or `-VMName` for explicit targets, including a DC.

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
- Omit `-UseManagedIdentity` for interactive sign-in.
- Unrelated resources/extensions are not removed; ownership conflicts require inspection. The resource group is kept.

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
