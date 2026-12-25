# Azure Hyper-V Lab

Deploy a Windows Server 2025 Datacenter VM in Azure with Hyper-V, DHCP, and tools for running nested virtual machines. The lab is intended for learning, testing, and proof-of-concept workloads.

## What is deployed

- A Windows Server 2025 Generation 2 VM with Trusted Launch and nested virtualization.
- A virtual network, subnet, network interface, static public IP, and network security group.
- A Premium SSD OS disk and a 512 GiB Premium SSD data disk.
- Hyper-V, DHCP, Containers, and related management tools, installed by a DSC extension.
- An internal Hyper-V switch, NAT network, DHCP scope, and ReFS volume for nested VMs.
- Chocolatey packages for Azure PowerShell, Azure CLI, Azure Storage Explorer, AzCopy, PowerShell, Windows Admin Center, and 7-Zip, plus a Windows Server 2025 evaluation ISO.

The host setup runs through a Custom Script Extension after the DSC extension. See [DSCInstallWindowsFeatures.ps1](./dsc/DSCInstallWindowsFeatures.ps1) and [HostConfig.ps1](./HostConfig.ps1).

## Architecture

![Azure Hyper-V Lab resource deployment architecture](./images/azure-hyperv-lab.png)

## Before you deploy

- **Costs:** This template creates a standard, non-Spot VM. Compute, disks, public IP, and other resources can incur charges. Check [Azure VM pricing](https://azure.microsoft.com/pricing/details/virtual-machines/windows/) and disk pricing before deploying. Deallocate the VM when it is not in use; retained resources can still incur charges.
- **Access:** The network security group allows RDP on TCP 3389 from any IP address. Restrict the source before deployment or use a private access method such as Azure Bastion.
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

Enter a VM name, administrator username, and password, and select an available region and VM size. The VM name must be at most 15 characters; use letters and numbers.

### Azure CLI

From the repository directory, deploy the local Bicep template to an existing resource group:

```sh
az deployment group create \
  --resource-group my-resource-group \
  --template-file main.bicep \
  --parameters computerName=HyperVLab01 AdminUsername=labadmin
```

In an interactive session, Azure CLI prompts for the secure `AdminPassword` parameter. The location defaults to the resource group's location. If overriding it, choose a region where the selected VM size and image are available.

The CLI uses the local template, but the extensions still download their scripts from the published `main` branch. Ensure those published files match the version you intend to deploy.

## Connect and use the lab

1. Wait for the deployment and both VM extensions to finish; setup time depends on downloads and package installation.
2. Connect to the VM's public IP with Remote Desktop using the administrator credentials.
3. Open Hyper-V Manager or Windows Admin Center on the host.
4. Create nested VMs and attach the evaluation ISO from `F:\VMS\ISO`.

The host setup uses these paths:

| Purpose | Path |
| --- | --- |
| VM configurations | `F:\VMS` |
| Virtual disks | `F:\VMS\Disks` |
| Evaluation ISO | `F:\VMS\ISO` |
| Templates | `F:\VMS\Templates` |
| Optional scenarios | `F:\VMS\Scenarios` |

The internal switch and NAT use `172.16.0.0/24`; DHCP assigns addresses from `172.16.0.10` through `172.16.0.100`.

## Optional Active Directory lab

The [AD scenario](./scenarios/Deploy-ADScenario.ps1) creates a `corp.lab.internal` domain with one domain controller, two member servers by default, sample users, a group, OUs, and a Group Policy. It builds a reusable base disk from the evaluation ISO and uses differencing disks for the guests. Up to four member servers are supported.

On the host, open **Deploy AD Lab** on the public desktop, approve the elevation prompt, and enter a lab password. The scenario runs only when started manually. Allow about 20 minutes when the base disk already exists; the first run also needs time to build it. Plan for about 12 GB of guest RAM with two members, plus memory for the host. Temporary credential and Active Directory Web Services errors in the waiting messages can be normal while guests start.

The scenario changes DNS for the shared DHCP scope, so other DHCP clients also use the lab domain controller after renewing their leases. It reuses an existing `LAB-DC01` and refuses to create member VMs with names that already exist; do not use these names for unrelated VMs.

The password is used for the domain administrator, local administrator, and sample users. The scenario temporarily writes it in plaintext to each guest's unattended setup file; if setup fails before cleanup, remove that file from the affected guest or its disk. Use a disposable password and an isolated lab.

### Remove the AD lab

Run the following on the host in an elevated Windows PowerShell window. This permanently deletes the named VMs and their differencing disks, but keeps the base disk. It also removes scope-level DNS options 6 and 15, including any pre-existing custom values; DHCP clients must renew their leases to pick up the server-level settings.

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
Remove-DhcpServerv4OptionValue -ScopeId 172.16.0.0 -OptionId 6, 15
```

The scope-option removal and restarting the completed lab after all guests are shut down have not yet been verified on a real host.

## Troubleshooting

- **Deployment cannot allocate the VM:** Check the selected region, subscription restrictions, available capacity, and vCPU quota. Try another supported size or region if necessary.
- **An extension fails:** Inspect the VM's extension status and logs in the Azure portal. Resolve the reported error before retrying. The Custom Script Extension has a 90-minute execution limit; see [Microsoft's troubleshooting guidance](https://learn.microsoft.com/en-us/azure/virtual-machines/extensions/custom-script-windows).
- **Retrying host setup:** Change the extension's `timestamp` setting to trigger a rerun. A software installer may require a reboot first. The script refuses to initialize disks if it finds more than one RAW disk or an unexpected `F:` volume; inspect the disks before taking further action.
- **Nested guests have no connectivity:** Check the `Nat-Switch` virtual switch, the NAT configuration, DHCP service, and guest network settings.

The [DSC extension is scheduled for retirement on March 31, 2028](https://learn.microsoft.com/en-us/azure/virtual-machines/extensions/dsc-overview). Plan to replace it before that date.

## Learn more

- [Windows Server Hyper-V learning path](https://learn.microsoft.com/en-us/training/paths/windows-server-hyper-v-virtualization/)
- [Nested virtualization for Hyper-V](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/nested-virtualization)
- [Microsoft Evaluation Center](https://www.microsoft.com/evalcenter/)
- [MSLab GitHub project](https://github.com/microsoft/MSLab)
