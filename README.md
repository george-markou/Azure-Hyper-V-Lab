# Azure Hyper-V Lab

Deploy a Windows Server 2025 Datacenter VM in Azure with Hyper-V, DHCP, and tools for running nested virtual machines. The lab is intended for learning, testing, and proof-of-concept workloads.

Start by deploying and connecting to the host, then [bootstrap the lab](#bootstrap-the-lab) to prepare the guest ISO and base disk. **Complete Bootstrap first, then start the scenarios with the [Active Directory lab](#optional-active-directory-lab).** After AD succeeds, optionally add an [IIS and SQL Express lab](#optional-iis-and-sql-express-lab) or [connect servers to Azure Arc](#optional-azure-arc-lab). Bootstrap and the scenarios run only when you start them.

## What is deployed

- A Windows Server 2025 Generation 2 VM with Trusted Launch and nested virtualization.
- A virtual network, subnet, network interface, static public IP, and network security group.
- A Premium SSD OS disk and a 512 GiB Premium SSD data disk.
- Hyper-V, DHCP, Containers, and related management tools, installed by a DSC extension.
- An internal Hyper-V switch, NAT network, DHCP scope, and ReFS volume for nested VMs.
- Chocolatey packages for Azure PowerShell, Azure CLI, Azure Storage Explorer, AzCopy, PowerShell, Windows Admin Center, and 7-Zip.
- A local lab launcher and Bootstrap script. The guest evaluation ISO and base disk are prepared on demand, not during Azure VM deployment.
- By default, a system-assigned managed identity with resource-group roles for the optional Azure Arc scenario.

The host setup runs through a Custom Script Extension after the DSC extension. See [DSCInstallWindowsFeatures.ps1](./dsc/DSCInstallWindowsFeatures.ps1) and [HostConfig.ps1](./HostConfig.ps1).

## Architecture

![Azure Hyper-V Lab resource deployment architecture](./images/azure-hyperv-lab.png)

The diagram shows the base host deployment; the optional managed identity, role assignments, and Azure Arc resources are not shown.

## Before you deploy

- **Costs:** This template creates a standard, non-Spot VM. Compute, disks, public IP, and other resources can incur charges. Check [Azure VM pricing](https://azure.microsoft.com/pricing/details/virtual-machines/windows/) and disk pricing before deploying. Deallocate the VM when it is not in use; retained resources can still incur charges.
- **Access:** By default, RDP on TCP 3389 is allowed from any IP address. Set `rdpSourceAddressPrefix` to your trusted public IP or CIDR range, or use a private access method such as Azure Bastion. Code running on the host can use its managed identity.
- **Permissions:** With `assignManagedIdentity=true` (the default), deployment requires permission to create role assignments in the resource group, in addition to permission to deploy the resources. The host identity can manage Azure Arc servers and monitoring resources throughout that group. Set `assignManagedIdentity=false` if you cannot assign roles; use interactive Azure sign-in for the Arc scenario instead.
- **Data:** The VM's OS and data disks are configured to be deleted when the VM is deleted. Back up anything you need to keep.
- **Availability:** The default size is `Standard_D8s_v5`. The allowed sizes support nested virtualization, Premium SSDs, and Trusted Launch, but availability, subscription restrictions, capacity, and vCPU quota vary by region. Check the desired size in your subscription:

  ```sh
  az vm list-skus --location eastus --size Standard_D8s_v5 --all --output table
  ```

- **Image and networking:** Accelerated networking is enabled. The v6 and v7 sizes require an NVMe-compatible image; the template uses Windows Server 2025. See [supported NVMe images](https://learn.microsoft.com/en-us/azure/virtual-machines/enable-nvme-interface).

## Deploy

### Azure portal

[![Deploy to Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Fgeorge-markou%2FAzure-Hyper-V-Lab%2Fmain%2Fmain.json)

The button loads `main.json` from the repository's published `main` branch, not from your local checkout. The VM extensions also download their configuration files from that branch. Publish the template and scripts together before using the button to deploy local changes.

1. Select the button and sign in to Azure.
2. Select a subscription, resource group, and available region.
3. Enter a VM name, administrator username, and password. The VM name must be at most 15 characters; use letters and numbers.
4. Choose an available VM size and set `rdpSourceAddressPrefix` to your trusted public IP or CIDR range.
5. Review the settings and start the deployment.

### Azure CLI

From the repository directory, deploy the local Bicep template to an existing resource group:

```sh
az deployment group create \
  --resource-group my-resource-group \
  --template-file main.bicep \
  --parameters computerName=HyperVLab01 AdminUsername=labadmin \
    rdpSourceAddressPrefix=203.0.113.10/32
```

In an interactive session, Azure CLI prompts for the secure `AdminPassword` parameter. The location defaults to the resource group's location. If overriding it, choose a region where the selected VM size and image are available.
Replace the example RDP address with your own trusted public IP. To deploy without the managed identity and role assignments, also pass `assignManagedIdentity=false`. Disabling the identity on an existing deployment does not automatically remove old role assignments.

The CLI uses the local template, but the extensions still download their scripts from the published `main` branch. Ensure those published files match the version you intend to deploy.

## Connect and use the lab

1. In the Azure portal, open the deployed VM and check **Extensions + applications**. Wait for both VM extensions to finish; setup time depends on downloads and package installation.
2. Find the VM's public IP address on its **Overview** page.
3. Connect to that address with Remote Desktop, using the administrator credentials you entered during deployment.
4. On the host desktop, open **Azure Hyper-V Lab** and follow the [launcher walkthrough](#step-by-step-build-your-first-lab). Start with Bootstrap to download the evaluation ISO and prepare the base disk.

The host setup uses these paths:

| Purpose | Path |
| --- | --- |
| VM configurations | `F:\VMS` |
| Virtual disks | `F:\VMS\Disks` |
| Evaluation ISO (after Bootstrap) | `F:\VMS\ISO` |
| Templates (base disk after Bootstrap) | `F:\VMS\Templates` |
| Optional scenarios | `F:\VMS\Scenarios` |

The internal switch and NAT use `172.16.0.0/24`; DHCP assigns addresses from `172.16.0.10` through `172.16.0.100`.

## Guided lab launcher

Use this window to build your lab. No commands are needed.

### Step-by-step: build your first lab

**First Bootstrap. Then Active Directory (AD). Add the other scenarios only if you want them.**

*Screenshots are previews, not a live Windows lab.*

#### 1. Open the generator

1. Wait for the Azure VM's setup to finish.
2. Connect to that VM using **Remote Desktop**.
3. Double-click **Azure Hyper-V Lab** on its desktop.

#### 2. Run Bootstrap first

1. Click **Bootstrap** on the left.
2. Click **Start Bootstrap**, confirm, and click **Yes** when Windows asks for permission.
3. Wait for green **100%** and **Setup completed**. No password is needed.

![Bootstrap setup panel with Start Bootstrap and Show details (simulated preview)](./images/lab-launcher-bootstrap.png)

#### 3. Build Active Directory next

1. Click **Active Directory** on the left.
2. For your first lab, leave the settings as shown below.
3. Click **Start build**, confirm, and allow Windows to continue.
4. Choose a password just for this lab. Enter it in the **Windows password dialog** and keep it for later.

![Active Directory configuration after Bootstrap with default LAB settings (simulated preview)](./images/lab-launcher-ad.png)

#### 4. Wait for the build to finish

- **Running** means it is still working. Wait.
- Green **100%** with **Setup completed** means it is finished.
- Red means something failed. Click **Show details** and read the error before trying again.
- If asked to confirm, read the question and click **Send response** after answering. Never type a password in that box.

![AD build monitor with Running sidebar status and connected setup timeline (simulated preview)](./images/lab-launcher-progress.png)

#### 5. Open your new lab

1. Open **Hyper-V Manager** on the Azure VM.
2. Select `LAB-DC01` and click **Connect**.
3. Sign in as `CORP\Administrator` with the password you chose.
4. Open **Active Directory Users and Computers** to see the sample users and groups.

#### 6. Add a web app (optional)

1. Finish AD first and keep `LAB-DC01` running. Read the [requirements and SQL terms](#create-the-iis-and-sql-lab).
2. Click **IIS + SQL Express**. Use the same settings and password as AD.
3. Click **Start build**, confirm, and allow Windows to continue.
4. When finished, click **Show details**. Open the reported `http://...:8080/` address in a browser on the Azure VM.

![IIS and SQL Express configuration reusing the AD environment settings (simulated preview)](./images/lab-launcher-web.png)

#### 7. Connect to Azure Arc (optional)

1. Read the [Arc requirements](#before-connecting) first. Keep the servers you want to connect running.
2. Click **Azure Arc** and choose those servers. You can connect AD servers without adding the web app.
3. Click **Start build**, confirm, allow Windows to continue, and enter their local Administrator password in the Windows dialog.
4. Click **Show details** and check the Azure subscription and server names. If correct, answer `yes` and click **Send response**.
5. When finished, find your servers under **Azure Arc > Machines** in the Azure portal. Azure services may cost money.

![Azure Arc configuration with explicit VM names selected (simulated preview)](./images/lab-launcher-arc.png)

#### 8. Close the window

Click **Exit** at the top right. If a build is running, choose:

- **Keep running and exit:** close the window, but let the build continue. Reopen the shortcut to check it later.
- **Stop and exit:** ask the build to stop, then close when confirmed. Existing VMs and disks stay.
- **Cancel:** stay in the window.

![Exit dialog offering Stop and exit, Keep running and exit, and Cancel during a build (simulated preview)](./images/lab-launcher-exit.png)

Stopping does not undo completed work. Some installers may keep running inside the lab. Use **Exit**, not window **X**, to request a stop.

<details>
<summary>More details (optional)</summary>

### Progress details

The launcher uses [Invoke-LabScenario.ps1](./scenarios/Invoke-LabScenario.ps1) to run Bootstrap and the three fixed scenario scripts in a hidden elevated PowerShell process. Bootstrap, AD, and IIS/SQL percentages count completed setup steps, not elapsed time or an individual nested cmdlet's progress; download percentages appear separately in Bootstrap activity. The timeline follows root scenario steps, not nested download/copy progress or the latest log line. Arc publishes verified step boundaries while its overall percentage remains indeterminate until completion. Older saved runs without step metadata use only recognized root-stage percentages; unknown progress stays unconfirmed. The environment map shows configured AD settings, not discovered resources or live VM state, and is unavailable when those settings are unknown after reconnection. Arc Run enables monitoring and uses the host's configured identity mode. Cleanup remains a separate, deliberate operation; see each scenario's removal instructions below.

### Bootstrap the lab

Azure host setup creates the network, storage directories, tools, and launcher but does **not** download the Windows Server evaluation ISO. On the host, choose **Bootstrap**, select **Start Bootstrap**, confirm, and approve Windows elevation. No lab password is requested.

[Initialize-Lab.ps1](./scenarios/Initialize-Lab.ps1) downloads the Windows Server 2025 evaluation ISO from Microsoft's fixed URL to `F:\VMS\ISO\WindowsServer2025Eval.iso`, then applies its Datacenter Desktop Experience image to `F:\VMS\Templates\WS2025-Base.vhdx`. The 80 GB dynamically expanding base disk is made read-only before publication. It is shared by all environments; Bootstrap creates no VMs and does not change guest DNS or Azure resources.

Follow download progress and preparation messages under **Setup activity**. A first run can take several minutes or longer depending on bandwidth and storage performance. Downloading uses a partial file, and the base disk has a separate `.building.vhdx` name until preparation succeeds. BITS errors, empty files, image/boot preparation errors, and invalid existing base disks are reported rather than marked successful. A download that does not complete within two hours fails explicitly.

Wait for **Setup completed** before starting AD. The AD and IIS/SQL buttons are unavailable while the default base disk is missing and become available after successful Bootstrap. Subsequent Bootstrap runs reuse an existing non-empty ISO and a verified read-only, unmounted standalone dynamic base disk; they never overwrite an existing final base disk. Closing and reopening the launcher reconnects to the same Bootstrap runner, just like other builds.

For direct elevated Windows PowerShell use:

```powershell
& 'F:\VMS\Scenarios\Initialize-Lab.ps1'
```

Advanced CLI users can set `-IsoPath` and `-BaseVhd` on Bootstrap, then pass the matching `-BaseVhd` to AD and IIS/SQL. AD no longer accepts `-IsoPath` or creates the base disk itself. The HTA uses the fixed default paths. Keep the ISO/base disk needed by any existing guests; do not delete or rebuild a parent disk used by differencing disks.

### Multiple environments on one host

The **VM name prefix** is prepopulated with `LAB`, preserving `LAB-DC01`, `LAB-SRV01`, `LAB-WEB01`, and `LAB-SQL01`. Use 1-9 letters or digits, optionally separated by internal hyphens; prefixes are normalized to uppercase so generated Windows computer names stay within 15 characters.

For a second environment, choose a different prefix, DNS domain, NetBIOS domain, and **DC IP**. For example, use `DEMO`, `demo.lab.internal`, `DEMO`, and `172.16.0.6`. The launcher accepts static DC addresses `172.16.0.2` through `172.16.0.9` and `172.16.0.101` through `172.16.0.254`, outside the host DHCP range (`.10` through `.100`); the default remains `172.16.0.5`. An address such as `172.16.0.50` is rejected because DHCP can lease it to another guest. Use the **same settings and password** when adding IIS/SQL to that environment. The scripts check reported host/guest IP conflicts, VM/disk name collisions, and the selected DC's domain before reuse. You must also ensure the IP is not assigned to an offline guest or otherwise unreported device.

All environments share `Nat-Switch`, `172.16.0.0/24`, DHCP, and the read-only base disk. AD members and IIS/SQL guests use their own DC for DNS; builds no longer overwrite shared DHCP DNS options. This avoids cross-environment DNS changes but is **not network isolation**: guests can reach other environments on the subnet. Reserve enough RAM and disk space for all guests. Build environments sequentially; the launcher still permits only one active runner per host.

In **Azure Arc**, choose **AD members with this prefix**, or **Explicit VM names** and enter a comma-separated list such as `DEMO-SRV01,DEMO-WEB01`. Prefix mode selects running numbered `<prefix>-SRV` guests, not DCs or application servers. Explicit mode can include guests from different environments and does not use the prefix. The real Azure subscription and VM list must still be confirmed before changes.

Equivalent elevated PowerShell commands (passwords are prompted securely):

```powershell
& 'F:\VMS\Scenarios\Deploy-ADScenario.ps1' -VmPrefix DEMO `
    -DomainName demo.lab.internal -NetBiosName DEMO -DcIp 172.16.0.6
& 'F:\VMS\Scenarios\Deploy-WebSqlScenario.ps1' -VmPrefix DEMO `
    -DomainName demo.lab.internal -NetBiosName DEMO -DcIp 172.16.0.6
& 'F:\VMS\Scenarios\Deploy-ArcScenario.ps1' -VmPrefix DEMO -EnableMonitoring
& 'F:\VMS\Scenarios\Deploy-ArcScenario.ps1' -VMName 'DEMO-SRV01','DEMO-WEB01' -EnableMonitoring
```

For Arc cleanup, `-Remove -VmPrefix DEMO` disconnects only this environment's owned numbered DC/SRV/WEB/SQL resources and keeps shared monitoring resources. Explicit `-VMName` takes precedence. **Bare `-Remove` still targets all Arc servers owned by this host and removes its shared monitoring resources**; do not use it to remove just one environment. VM/disk deletion examples below use default `LAB` names; substitute only the environment you intend to delete.

Upgrade Bootstrap, the three scenario scripts, HTA, and runner together on an existing host after any active build finishes. Previously created guests retain their existing DNS settings. If an older build set scope-wide DNS options, inspect those settings and other DHCP clients before changing them; new builds do not automatically remove existing options.

### Logs, reconnection, and stopping

**Build records:** Setup options, recent logs, progress, and non-secret prompt responses are exchanged in `F:\VMS\Scenarios\Runs\<run-id>`. The runner restricts the run directory to the launching account, administrators, and SYSTEM. Passwords are not written to these files or process arguments. Logs may contain VM names, Azure subscription details, and errors; inspect them before sharing. Do not enter passwords in the response box. Existing guest setup still temporarily stores its password as described below.

Routine log/progress updates are batched into the runner's approximately one-second heartbeat; prompts and final results are published immediately. Atomic status, fallback, and active-owner file operations retry Windows sharing/lock errors for up to 10 seconds, covering short-lived launcher reads or other file contention. Other write errors fail immediately; a persistent lock is reported explicitly rather than hiding a failure.

Run the launcher under the host administrator account and approve elevation for that same account. The window **X** retains its existing active-build warning and does not stop setup. The dedicated **Exit** button offers three choices while a build is active:

- **Keep running and exit:** close only the launcher. Reopen it to restore the same build's progress, logs, and pending confirmation without launching another runner or asking for its password again. If it finished while the launcher was closed, its final result is displayed instead.
- **Stop and exit:** request cancellation from the owning runner and wait for a confirmed terminal result before closing. The sidebar shows **Stopping**. The launcher stays open if stopping fails, so the error and activity can be inspected.
- **Cancel:** return to the launcher without stopping setup or closing it. Once a stop request has been sent, choosing to keep the launcher open cancels automatic exit only; it does not undo cancellation. Open Exit again and choose **Exit when stopped** to resume waiting for cancellation before closing.

Stopping cancels the scenario's PowerShell execution and allows its cleanup to finish. It does **not** delete or shut down existing guests, remove their disks, undo Azure resources, or roll back completed steps. An external installer already started inside a guest may continue. Cancellation confirms that the pipeline stopped, not that every cleanup operation succeeded: PowerShell can suppress exceptions thrown in `finally` during a stop. Observable errors remain failures. Inspect interrupted guests and partial Bootstrap files before retrying; scenarios do not automatically resume. If a native credential/sign-in dialog is open, dismiss it so the runner can observe the stop request.

Cancellation requires an updated runner advertising support in its status record. Until that capability is confirmed, or when reconnecting to an older runner, the launcher does not offer unsupported stopping; keep setup running or wait for it to finish before upgrading. Stop requests are atomically published as non-secret, run-ID-matched `cancel.json` records in the current run directory, not as process-kill commands.

The launcher saves only the scenario, run ID, and start time in `F:\VMS\Scenarios\Runs\last-run.json` before requesting elevation. The runner publishes `active-run.json` after acquiring the host's build lock and removes it on exit. Reconnection prioritizes that active owner, so a rejected second attempt cannot hide the original build. Selecting Start while an owner is recorded reconnects instead of launching a second runner.

Recovery requires the updated HTA and runner; older running copies have no active-owner record. Confirmation prompts still time out after 30 minutes. Reopening does not revive a runner killed by a host restart or process termination: stale or missing status is reported, so check the host before retrying. A malformed saved record blocks new builds until inspected. A second active runner is rejected to prevent conflicting VM changes. Terminal failures are not rolled back automatically. Direct PowerShell commands below remain available for troubleshooting.

**Verify on Windows before sharing:** Run Bootstrap on a fresh host and verify download/base-disk progress, **Setup completed**, and no credential dialog. Run it again to verify reuse without rebuilding. Cancel an AD credential dialog and check for **Setup cancelled** without new VMs. Then run an AD build and verify progress/log updates and **Setup completed**. Expand and collapse **Setup activity**; ensure logs continue updating and confirmations remain visible while details are hidden. Verify sidebar status transitions, the **Exit** dialog's Cancel and Keep running choices, and restoration without a second credential prompt. Test Stop and exit during Bootstrap and while Arc awaits confirmation: confirm **Stopping**, terminal cancellation, ownership release, and preservation of existing guests/disks. Check that window X still shows its original warning. For Arc, expand activity and review the real subscription and server list before its confirmation; close and reopen while it waits, then answer `no` to confirm cancellation before retrying with `yes`. Automated runner/launcher tests do not replace these native-dialog, close-warning, elevation, and live Hyper-V checks.

**Fresh deployments:** Host setup automatically writes `F:\VMS\Scenarios\LabLauncher.config.json` before downloading the optional launcher files. The deployment's `assignManagedIdentity` setting determines the JSON boolean: `true` uses managed identity; `false` uses interactive Azure sign-in. No manual JSON creation is needed. A configuration write failure stops host setup rather than reporting success. Deployment downloads use this repository's published `main` branch, so publish the updated host setup and launcher files there before testing a fresh deployment.

**Trust and compatibility:** HTA files can execute local code. Open only your trusted copy of [LabLauncher.hta](./scenarios/LabLauncher.hta) and its runner. The launcher has no remote JavaScript and starts only the fixed runner command with an allowlisted scenario and generated run ID. Windows HTML Application Host (`mshta.exe`) and ActiveX must be allowed by your organization's policy; do not bypass policy restrictions. If blocked, use the documented PowerShell commands instead. The hidden-runner/native-dialog workflow still needs live Windows validation.

### Install on an existing host

Copy [Initialize-Lab.ps1](./scenarios/Initialize-Lab.ps1), the three scenario scripts, [Invoke-LabScenario.ps1](./scenarios/Invoke-LabScenario.ps1), [LabLauncher.hta](./scenarios/LabLauncher.hta), [LabLauncher.ico](./scenarios/LabLauncher.ico), and [LabBanner.png](./scenarios/LabBanner.png) into `F:\VMS\Scenarios`. When upgrading, replace Bootstrap, AD, the HTA, and runner together after any active build finishes, then reopen it; keep its existing configuration. Existing hosts can reuse their ISO and base disk. For a first manual installation, create the identity configuration in Windows PowerShell:

```powershell
# Use $false if this host was deployed without the scenario's managed identity.
@{ useManagedIdentity = $true } | ConvertTo-Json |
    Set-Content -LiteralPath 'F:\VMS\Scenarios\LabLauncher.config.json' -Encoding ASCII
```

Open `F:\VMS\Scenarios\LabLauncher.hta` with **Microsoft HTML Application Host**. New deployments install the launcher desktop entry automatically; rerunning host setup replaces the old scenario shortcuts after successfully installing the launcher.

Host setup also gives **Microsoft Evaluation Center** a four-color Microsoft-style icon and removes the old **MSLAB GitHub Repository** desktop shortcut. To update that icon on an existing host without rerunning setup, copy [EvaluationCenter.ico](./scenarios/EvaluationCenter.ico) into `F:\VMS\Scenarios`, then run:

```powershell
Set-Content -LiteralPath 'C:\Users\Public\Desktop\Microsoft Evaluation Center.url' -Encoding ASCII -Value @(
    '[InternetShortcut]'
    'URL=https://www.microsoft.com/en-us/evalcenter/'
    'IconFile=F:\VMS\Scenarios\EvaluationCenter.ico'
    'IconIndex=0'
)
$oldShortcut = 'C:\Users\Public\Desktop\MSLAB GitHub Repository.url'
if (Test-Path -LiteralPath $oldShortcut) { Remove-Item -LiteralPath $oldShortcut -Force }
```

For an existing desktop shortcut, open **Properties > Change Icon > Browse** and choose `F:\VMS\Scenarios\LabLauncher.ico`. The HTA uses the same icon for its window. The icon of the `.hta` file itself in File Explorer is controlled by Windows file associations; use the desktop shortcut for the custom icon.

**Arc button disabled:** The launcher reports the exact missing script or executable below the button. Check that `F:\VMS\Scenarios\Deploy-ArcScenario.ps1` and 64-bit PowerShell 7 are installed. The launcher uses the native Program Files directory even when started by a 32-bit HTA host. If necessary, install PowerShell 7 on the host from [Microsoft's installation instructions](https://learn.microsoft.com/en-us/powershell/scripting/install/installing-powershell-on-windows), then close and reopen the launcher.

</details>

## Optional Active Directory lab

The [AD scenario](./scenarios/Deploy-ADScenario.ps1) creates a small Windows domain inside the host:

| Item | Default |
| --- | --- |
| Domain | `corp.lab.internal` |
| Domain controller | `LAB-DC01` at `172.16.0.5` |
| Domain-joined servers | `LAB-SRV01` and `LAB-SRV02` |
| Domain administrator | `CORP\Administrator` |
| Sample objects | Ten fictional employees, ten department security groups, a shared Lab Users group, OUs, and a Group Policy |

The sample company is **Helios Business Services SA**, with a fictional office at **24 Helios Avenue, Athens, Attica 10563, Greece**. Each employee has a Greek name written in Latin letters, given name, surname, display name, job title, department, company, office, and postal address. Email and sign-in UPN use the selected lab domain, for example `nikos.papadopoulos@corp.lab.internal`.

| Department | Staff / manager security groups | Sample employees |
| --- | --- | --- |
| IT | `LAB-IT` / `LAB-IT-MGR` | Nikos Papadopoulos (IT Manager), Eleni Dimitriou (IT Support Specialist) |
| Finance | `LAB-FINANCE` / `LAB-FINANCE-MGR` | Maria Georgiou (Finance Manager), Georgios Nikolaou (Financial Analyst) |
| Human Resources | `LAB-HR` / `LAB-HR-MGR` | Anna Konstantinou (HR Manager), Dimitris Ioannou (Recruitment Specialist) |
| Sales | `LAB-SALES` / `LAB-SALES-MGR` | Sofia Andreou (Sales Manager), Kostas Pappas (Account Executive) |
| Operations | `LAB-OPERATIONS` / `LAB-OPERATIONS-MGR` | Katerina Alexiou (Operations Manager), Panagiotis Vasileiou (Service Coordinator) |

Each employee belongs to **Lab Users** and their department's **staff group**. The five managers also belong to their department's **manager group**. All eleven groups are global security groups and do not grant administrative privileges. Users remain in `OU=Users,OU=Lab` and groups in `OU=Groups,OU=Lab` within the selected domain. Sample accounts use lowercase `firstname.surname` usernames and the supplied lab password. These objects are created during a new AD build; updating the script does not migrate accounts in an existing lab.

### Create the AD lab

**Before running:** Guests use their selected environment's DC for DNS without changing shared DHCP options. The scenario reuses an existing `<prefix>-DC01` only after checking its domain and reported DC IP, and refuses to overwrite existing member VMs or disks. Do not use these names for unrelated VMs.

New guests automatically sign in once as their local Administrator. The script attempts to disable automatic sign-in, remove its stored password and delete the unattended setup file before domain promotion or joining. The password is temporarily stored in plaintext in setup and automatic-sign-in settings; an interrupted or failed setup can leave it behind, and the automatic session may remain open until the guest restarts. Inspect and clean up affected guests if setup fails. Use a disposable password and an isolated lab.

1. Finish the host deployment, connect with Remote Desktop, and complete **Bootstrap lab** in the launcher.
2. Open **Azure Hyper-V Lab** on the host desktop, select **Active Directory**, configure the prefix, domain, DC IP, and member count, then select **Start build**, confirm, and approve elevation.
3. Enter a disposable lab password in the Windows credential dialog. It is used for the domain administrator, the guests' local administrators, and the sample users.
4. Leave the launcher open and follow **Setup activity** while the script creates the VMs, configures the domain, and joins the servers. Bootstrap has already prepared the reusable base disk; allow about 20 minutes for AD setup. Temporary credential and Active Directory Web Services errors in the waiting messages can be normal while guests start.
5. When the launcher reports **Setup completed**, open **Hyper-V Manager** on the host. Select a guest and choose **Connect** to open its console. Sign in with `CORP\Administrator` and the lab password (use your chosen NetBIOS domain if customized).

The progress percentage reflects completed stages, not elapsed time; individual stages can take different amounts of time. Plan for about 12 GB of guest RAM with the default two members, plus memory for the host. The script configures new guests to shut down with the host and start again, with members delayed to give the domain controller time to start. Automatic sign-in for newly created AD guests has not yet been verified on a real host.

### Choose the number of member servers

The launcher defaults to two member servers; select one to four in its setup form before starting. For direct command-line use, open **Windows PowerShell** as administrator on the host and run, for example:

```powershell
& 'F:\VMS\Scenarios\Deploy-ADScenario.ps1' -MemberCount 3
```

Enter the lab password when prompted. Choose this before creating the member VMs: the script stops if any requested member VM already exists.

### Remove the AD lab

If you created the IIS and SQL lab, [remove it first](#remove-the-iis-and-sql-lab). If you connected the guests to Azure Arc, [disconnect them first](#disconnect-the-arc-lab). Then open **Windows PowerShell** as administrator on the host and run the following.

**This permanently deletes** the named VMs and their differencing disks, but keeps the base disk and shared DHCP settings. Review the VM names and disk paths before running it; substitute your chosen prefix when deleting a non-default environment.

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

If an older script set scope-wide DNS options, inspect and restore those separately without disrupting other environments. Restarting the completed lab after all guests are shut down has not yet been verified on a real host.

## Optional IIS and SQL Express lab

The [IIS and SQL scenario](./scenarios/Deploy-WebSqlScenario.ps1) adds two new domain-joined VMs to the existing AD lab:

| VM | Role |
| --- | --- |
| `LAB-WEB01` | IIS and a sample notes application on TCP port 8080 |
| `LAB-SQL01` | SQL Server Express and the application's database on TCP port 1433 |

The application lets you add and view notes. It connects to SQL using the web VM's domain computer account; no SQL password is stored in the application. This is a disposable lab example, not a production application. The site allows anonymous access and uses HTTP, not HTTPS; SQL connections are not configured to require encryption. Firewall rules allow access from the `172.16.0.0/24` lab subnet, and the scenario does not publish the site to the internet. Use only a trusted, isolated lab and do not enter sensitive data.

The app has a responsive card layout, keyboard focus indicators, and an empty-state message. Styling is included in the page, with no external font or stylesheet downloads.

### Create the IIS and SQL lab

1. Complete the [AD lab](#create-the-ad-lab), and make sure `LAB-DC01` is running. The scenario uses its domain and the existing base disk.
2. Ensure `LAB-WEB01` and `LAB-SQL01`, and disks with those names in `F:\VMS\Disks`, do not already exist. The script refuses to overwrite them.
3. Allow for two additional guests with up to 4 GB of memory each. The default AD lab and these two guests can use up to 20 GB combined, plus host memory.
4. Open **Azure Hyper-V Lab** on the host desktop, select **IIS + SQL Express**, confirm the existing domain names in the setup form, select **Start build**, confirm, and approve elevation. Enter the AD lab's administrator password in the Windows credential dialog; it also becomes the new guests' initial local administrator password.
5. Running the scenario accepts the [SQL Server license terms](https://aka.ms/useterms) and [privacy notice](https://learn.microsoft.com/sql/sql-server/sql-server-privacy). The script downloads and installs SQL Server Express, creates both VMs, and configures IIS and the database. Leave the launcher open and follow its live log; installation and downloads can take time.
6. When the launcher reports **Setup completed**, open the `http://...:8080/` address shown in its log in a browser on the Hyper-V host. Add a note and refresh the page to see it again. The automated setup also creates a test note to check that the application can write to and read from SQL.

The progress percentage reflects completed stages, not elapsed time; SQL downloads and installation can take several minutes. If the script repeatedly reports invalid credentials while a new guest is starting, open that guest's console in Hyper-V Manager. Complete any Windows setup prompts and, if a sign-in screen is available, sign in as `.\Administrator` with the lab password while the script continues to retry. Invalid credentials can also indicate an incorrect password. Domain joining triggers a restart; the warning that changes take effect after restarting is expected.

To run without the launcher, copy the scenario script from this repository to `F:\VMS\Scenarios`, open **Windows PowerShell** as administrator, and run:

```powershell
& 'F:\VMS\Scenarios\Deploy-WebSqlScenario.ps1'
```

The script uses the default `corp.lab.internal` domain and `CORP` NetBIOS name. For a differently named AD lab, pass `-DomainName` and `-NetBiosName`. It requires the domain Administrator password and uses it for the new guests' local Administrator accounts.

Each new guest is configured to sign in automatically as its local Administrator for initial setup. The script attempts to disable automatic sign-in, remove its stored password and delete the unattended setup file before joining the domain. The password is temporarily stored in plaintext in setup and automatic-sign-in settings; an interrupted or failed setup can leave it behind, and the automatic session may remain open until the guest restarts. Inspect and clean up affected guests if setup fails. Use a disposable password and an isolated lab.

The script stops rather than reusing existing VMs or disks, so a failed run can leave partially configured resources that require inspection before retrying. It does not delete the AD lab or its shared base disk. SQL Express installation, guest provisioning, and the end-to-end app have not yet been verified on a real Windows host.

### Update the app on an existing lab

Copy the updated [scenario script](./scenarios/Deploy-WebSqlScenario.ps1) to `F:\VMS\Scenarios` on the host. Do not rerun the deployment to update the UI. Instead, run the following in elevated Windows PowerShell on the host and enter `CORP\Administrator` credentials (or your domain's administrator). This replaces only the app page and preserves the database and existing notes:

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

Refresh the app in your browser. The update command and new ASP.NET layout still need verification on a Windows host.

### Remove the IIS and SQL lab

If these VMs are connected to Arc, disconnect them first using `-Remove -VMName 'LAB-WEB01','LAB-SQL01'`. Back up anything you need: the following permanently deletes both VMs and their disks, including the SQL database. It leaves the AD lab and base disk intact. Review the names and paths before running it in elevated Windows PowerShell on the host.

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

Computer accounts and DNS records in the domain may remain and should be reviewed separately. Remove this lab before removing its domain controller.

## Optional Azure Arc lab

The [Arc scenario](./scenarios/Deploy-ArcScenario.ps1) connects nested Windows servers to Azure Arc so you can see and manage them in Azure. By default, it selects running numbered `LAB-SRV` guests and places their Arc resources in the host's resource group and region. Use `-VmPrefix` for another environment or `-VMName` for an explicit list. It does not select the domain controller unless you explicitly name it.

### Before connecting

1. Create the AD lab above, or prepare your own Windows Server guests. Start the guests you want to connect and make sure they can access the internet.
2. Have the guests' local Administrator password ready. The script uses the same password for every selected guest.
3. Register the following providers once per subscription. For example, in **Azure Cloud Shell (Bash)**, select the host's subscription and run these commands with an account authorized to register providers:

```sh
az account set --subscription "<subscription-id>"

for p in Microsoft.HybridCompute Microsoft.GuestConfiguration Microsoft.HybridConnectivity Microsoft.Monitor Microsoft.Insights; do
  az provider register --namespace "$p" --wait
done
```

### Connect the servers

1. Connect to the Hyper-V host with Remote Desktop.
2. Open **Azure Hyper-V Lab** on the host desktop, select **Azure Arc**, select **Start build**, confirm, and approve elevation.
3. Enter the guests' local Administrator password in the Windows credential dialog. If prompted, sign in to Azure with an account that has the required access to the resource group.
4. Check the subscription, resource group, and server names shown in the launcher's live log. When its confirmation appears, enter `yes` in the response box and select **Send response** to continue.
5. Wait for **Setup completed**. In the Azure portal, open **Azure Arc > Machines** and look for the connected servers. Metrics can take several minutes to appear.

The launcher enables monitoring and uses the host's managed identity when configured; otherwise, it prompts for Azure sign-in. Newly assigned roles can take up to 10 minutes to propagate. The guest agent receives a short-lived access token on its command line, which local administrators may be able to inspect while it runs.

The monitoring option creates an Azure Monitor workspace and data collection rule and installs Azure Monitor Agent. Basic Azure Arc connectivity is free; Microsoft lists the [10 default OpenTelemetry metrics](https://learn.microsoft.com/en-us/azure/azure-monitor/vm/metrics-opentelemetry-guest-modify) as free to collect. Other services, additional metrics, logs, storage, and queries may incur charges; check [Azure Monitor pricing](https://azure.microsoft.com/pricing/details/monitor/) and the pricing for any enabled services.

### Connect a specific server without monitoring

To select a guest manually, open **PowerShell 7** as administrator on the host and run:

```powershell
& 'F:\VMS\Scenarios\Deploy-ArcScenario.ps1' -VMName 'LAB-SRV01' -UseManagedIdentity
```

Enter its local Administrator password and confirm the displayed details. This example does not enable monitoring. Omit `-UseManagedIdentity` to sign in interactively; add `-EnableMonitoring` if you want monitoring.

### Disconnect the Arc lab

Disconnect before deleting or rebuilding the nested VMs:

1. Start all selected guests.
2. Open **PowerShell 7** as administrator on the host.
3. Run the following command, enter the guests' local Administrator password, review the server list, and type `yes` to confirm:

```powershell
& 'F:\VMS\Scenarios\Deploy-ArcScenario.ps1' -Remove -UseManagedIdentity
```

Omit `-UseManagedIdentity` for interactive sign-in. To disconnect only specific guests, add `-VMName 'LAB-SRV01'`; this keeps the shared monitoring resources.

Removal checks the host ownership tag on Arc servers, extensions, the workspace, and the rule. Associations cannot be tagged, so it checks their name and referenced rule instead. It refuses to disconnect a server with unrelated extensions or monitoring associations. It does not delete the resource group; deleting the entire resource group also deletes its Arc resources. Resources without the host ownership tag must be reviewed manually. If an existing Arc record conflicts with a guest that is not connected to it, review the record and its associated resources before removing it manually. Arc monitoring, removal, both-server onboarding, and the final interactive sign-in flow have not yet been verified on a real lab deployment.

The scenario follows the approach used by [Azure Arc Jumpstart ArcBox](https://github.com/microsoft/azure_arc).

## Troubleshooting

- **Deployment cannot allocate the VM:** Check the selected region, subscription restrictions, available capacity, and vCPU quota. Try another supported size or region if necessary.
- **An extension fails:** Inspect the VM's extension status and logs in the Azure portal. Resolve the reported error before retrying. The Custom Script Extension has a 90-minute execution limit; see [Microsoft's troubleshooting guidance](https://learn.microsoft.com/en-us/azure/virtual-machines/extensions/custom-script-windows).
- **Retrying host setup:** Change the extension's `timestamp` setting to trigger a rerun. A software installer may require a reboot first. The script refuses to initialize disks if it finds more than one RAW disk or an unexpected `F:` volume; inspect the disks before taking further action.
- **Launcher fails with `Replace` / `The path is empty`:** Replace `F:\VMS\Scenarios\Invoke-LabScenario.ps1` with the current [runner](./scenarios/Invoke-LabScenario.ps1), reopen the launcher, and start a new build after the failed runner has exited. Older copies passed an empty backup path to the status-file replacement API. Keep the launcher configuration; no host redeployment is needed.
- **Launcher fails with `Replace` / `The process cannot access the file because it is being used by another process`:** Update the [runner](./scenarios/Invoke-LabScenario.ps1) after the failed runner exits. Current copies batch routine updates and retry temporary file locks for up to 10 seconds. If it persists, inspect the specific run folder and any program reading or holding its JSON files; do not disable security software or delete active records blindly. The runner can stop a scenario after VMs were created, so inspect the prefixed guests and disks before retrying. Back up anything needed and deliberately remove only incomplete disposable members if necessary; the AD script refuses to overwrite them. Do not remove the original environment.
- **Nested guests have no connectivity:** Check the `Nat-Switch` virtual switch, the NAT configuration, DHCP service, and guest network settings.

The [DSC extension is scheduled for retirement on March 31, 2028](https://learn.microsoft.com/en-us/azure/virtual-machines/extensions/dsc-overview). Plan to replace it before that date.

## Learn more

- [Windows Server Hyper-V learning path](https://learn.microsoft.com/en-us/training/paths/windows-server-hyper-v-virtualization/)
- [Nested virtualization for Hyper-V](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/nested-virtualization)
- [Microsoft Evaluation Center](https://www.microsoft.com/evalcenter/)
- [MSLab GitHub project](https://github.com/microsoft/MSLab)
