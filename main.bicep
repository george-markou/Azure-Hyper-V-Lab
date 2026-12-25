@description('Location for all resources.')
param location string = resourceGroup().location

@description('Name of Hyper-V Host Virtual Machine, Maximum of 15 characters, use letters and numbers only.')
@maxLength(15)
param computerName string

@description('Admin Username for the Host Virtual Machine')
param AdminUsername string

@description('Admin User Password for the Host Virtual Machine')
@secure()
param AdminPassword string

@description('Assign the host a managed identity and resource-group roles for Azure Arc. Deployment requires permission to create role assignments.')
param assignManagedIdentity bool = true

@description('RDP source IP address or CIDR range. The default allows access from any IP; restrict it to your trusted public IP.')
param rdpSourceAddressPrefix string = '*'

@description('Host VM size supporting nested virtualization, Premium SSDs, and Trusted Launch. Availability varies by region and subscription.')
@allowed([
  'Standard_D2s_v3'
  'Standard_D4s_v3'
  'Standard_D8s_v3'
  'Standard_D16s_v3'
  'Standard_D32s_v3'
  'Standard_D48s_v3'
  'Standard_D64s_v3'
  'Standard_D2s_v4'
  'Standard_D4s_v4'
  'Standard_D8s_v4'
  'Standard_D16s_v4'
  'Standard_D32s_v4'
  'Standard_D48s_v4'
  'Standard_D64s_v4'
  'Standard_D2s_v5'
  'Standard_D4s_v5'
  'Standard_D8s_v5'
  'Standard_D16s_v5'
  'Standard_D32s_v5'
  'Standard_D48s_v5'
  'Standard_D64s_v5'
  'Standard_D96s_v5'
  'Standard_D2as_v5'
  'Standard_D4as_v5'
  'Standard_D8as_v5'
  'Standard_D16as_v5'
  'Standard_D32as_v5'
  'Standard_D48as_v5'
  'Standard_D64as_v5'
  'Standard_D96as_v5'
  'Standard_D2s_v6'
  'Standard_D4s_v6'
  'Standard_D8s_v6'
  'Standard_D16s_v6'
  'Standard_D32s_v6'
  'Standard_D48s_v6'
  'Standard_D64s_v6'
  'Standard_D96s_v6'
  'Standard_D128s_v6'
  'Standard_D192s_v6'
  'Standard_D2s_v7'
  'Standard_D4s_v7'
  'Standard_D8s_v7'
  'Standard_D16s_v7'
  'Standard_D32s_v7'
  'Standard_D48s_v7'
  'Standard_D64s_v7'
  'Standard_D96s_v7'
  'Standard_D128s_v7'
  'Standard_D192s_v7'
  'Standard_D248s_v7'
  'Standard_D372s_v7'
  'Standard_E2s_v3'
  'Standard_E4s_v3'
  'Standard_E8s_v3'
  'Standard_E16s_v3'
  'Standard_E20s_v3'
  'Standard_E32s_v3'
  'Standard_E48s_v3'
  'Standard_E64s_v3'
  'Standard_E64is_v3'
  'Standard_E2s_v4'
  'Standard_E4s_v4'
  'Standard_E8s_v4'
  'Standard_E16s_v4'
  'Standard_E20s_v4'
  'Standard_E32s_v4'
  'Standard_E48s_v4'
  'Standard_E64s_v4'
  'Standard_E80is_v4'
  'Standard_E2s_v5'
  'Standard_E4s_v5'
  'Standard_E8s_v5'
  'Standard_E16s_v5'
  'Standard_E20s_v5'
  'Standard_E32s_v5'
  'Standard_E48s_v5'
  'Standard_E64s_v5'
  'Standard_E96s_v5'
  'Standard_E104is_v5'
  'Standard_E2as_v5'
  'Standard_E4as_v5'
  'Standard_E8as_v5'
  'Standard_E16as_v5'
  'Standard_E20as_v5'
  'Standard_E32as_v5'
  'Standard_E48as_v5'
  'Standard_E64as_v5'
  'Standard_E96as_v5'
  'Standard_E112ias_v5'
  'Standard_E2s_v6'
  'Standard_E4s_v6'
  'Standard_E8s_v6'
  'Standard_E16s_v6'
  'Standard_E20s_v6'
  'Standard_E32s_v6'
  'Standard_E48s_v6'
  'Standard_E64s_v6'
  'Standard_E96s_v6'
  'Standard_E128s_v6'
  'Standard_E192is_v6'
  'Standard_E2s_v7'
  'Standard_E4s_v7'
  'Standard_E8s_v7'
  'Standard_E16s_v7'
  'Standard_E20s_v7'
  'Standard_E32s_v7'
  'Standard_E48s_v7'
  'Standard_E64s_v7'
  'Standard_E96s_v7'
  'Standard_E128s_v7'
  'Standard_E192s_v7'
  'Standard_E248s_v7'
  'Standard_E372is_v7'
  'Standard_F2s_v2'
  'Standard_F4s_v2'
  'Standard_F8s_v2'
  'Standard_F16s_v2'
  'Standard_F32s_v2'
  'Standard_F48s_v2'
  'Standard_F64s_v2'
  'Standard_F72s_v2'
])
param VirtualMachineSize string = 'Standard_D8s_v5'

@description('Virtual Network(VNet) Configuration')
param vnetName string = 'vnet-hypervlab-01'
param vnetaddressPrefix string = '192.168.0.0/24'
param subnetName string = 'snet-hypervlab-01'
param subnetPrefix string = '192.168.0.0/28'

@description('Deployment of Network Security Group(NSG)')
resource nsg 'Microsoft.Network/networkSecurityGroups@2021-05-01' = {
  name: '${computerName}-nsg'
  location: location
  properties: {
    securityRules: [
      {
        name: 'Allow_RDP'
        properties: {
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '3389'
          sourceAddressPrefix: rdpSourceAddressPrefix
          destinationAddressPrefix: '*'
          access: 'Allow'
          priority: 100
          direction: 'Inbound'
          sourcePortRanges: []
          destinationPortRanges: []
          sourceAddressPrefixes: []
          destinationAddressPrefixes: []
        }
      }
    ]
  }
}

@description('Deployment of Virtual Network(VNet)')
resource vnet 'Microsoft.Network/virtualNetworks@2021-05-01' = {
  name: '${vnetName}-vnet'
  location: location
   properties: {
    addressSpace: {
      addressPrefixes: [
        vnetaddressPrefix
      ]
    }
    subnets: [
      {
        name: subnetName
        properties: {
          addressPrefix: subnetPrefix
        }
      }
    ]
  }
}

@description('Deployment of Public IP Address(PIP)')
resource vmPip 'Microsoft.Network/publicIPAddresses@2021-02-01' = {
  name: '${computerName}-pip'
  location: location
  sku: {
    name: 'Standard'
    tier: 'Regional'
  }
  properties: {
    deleteOption: 'Delete'
    publicIPAllocationMethod: 'Static'
  }
}

@description('Deployment of Network Interface Card(NIC)')
resource vmNic 'Microsoft.Network/networkInterfaces@2021-05-01' = {
  name: '${computerName}-nic'
  location: location
  properties: {
  ipConfigurations: [
  {
    name: 'ipconfig01'
    properties: {
      privateIPAllocationMethod: 'Dynamic'
      subnet: {
        id: '${vnet.id}/subnets/${subnetName}'
      }
      publicIPAddress: {
      id: resourceId(resourceGroup().name, 'Microsoft.Network/publicIPAddresses', vmPip.name)
    }
    }
  }
  ]
  dnsSettings: {
    dnsServers: [
      
    ]
  }
  enableIPForwarding: true
  enableAcceleratedNetworking: true
  networkSecurityGroup: {
    id: nsg.id
    location: location
  }
  }
}

@description('Deployment of Virtual Machine with Nested Virtualization')
resource vm 'Microsoft.Compute/virtualMachines@2021-03-01' = {
  name: computerName
  location: location
  identity: assignManagedIdentity ? {
    type: 'SystemAssigned'
  } : null
  properties: {
    hardwareProfile: {
      vmSize: VirtualMachineSize
    }
    diagnosticsProfile: {
      bootDiagnostics: {
        enabled: true
      }
    }
    storageProfile: {
      imageReference: {
        publisher: 'MicrosoftWindowsServer'
        offer: 'WindowsServer'
        sku: '2025-datacenter-g2'
        version: 'latest'
      }
      osDisk: {
        name: '${computerName}-OsDisk'
        createOption: 'FromImage'
        deleteOption: 'Delete'
        managedDisk: {
          storageAccountType: 'Premium_LRS'
        }
        caching: 'ReadWrite'
      }
      dataDisks: [
        {
          lun: 0
          name: '${computerName}-DataDisk1'
          createOption: 'Empty'
          diskSizeGB: 512
          caching: 'ReadOnly'
          deleteOption: 'Delete'
          managedDisk: {
            storageAccountType: 'Premium_LRS'
          }
        }
      ]
    }
    osProfile: {
      computerName: computerName
      adminUsername: AdminUsername
      adminPassword: AdminPassword
    }
    securityProfile: {
      uefiSettings: {
        secureBootEnabled: true
        vTpmEnabled: true
      }
      securityType: 'TrustedLaunch'
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: vmNic.id
          properties: {
            primary: true
            deleteOption: 'Delete'
          }        
        }
      ]
    }
  }
}

@description('Deployment of DSC Configuration. Enablement of Hyper-V and DHCP Roles along with RSAT Tools.')
resource vmExtension 'Microsoft.Compute/virtualMachines/extensions@2021-03-01' = {
  parent: vm
  name: 'InstallWindowsFeatures'
  location: location
  properties: {
    publisher: 'Microsoft.Powershell'
    type: 'DSC'
    typeHandlerVersion: '2.77'
    autoUpgradeMinorVersion: true
    settings: {
      wmfVersion: 'latest'
      configuration: {
        url: 'https://github.com/george-markou/Azure-Hyper-V-Lab/raw/main/dsc/DSCInstallWindowsFeatures.zip'
        script: 'DSCInstallWindowsFeatures.ps1'
        function: 'InstallWindowsFeatures'
      }
    }
  }
}

@description('Custom Script Execution. Configuration of Server Roles, installation of Chocolatey and deployment of software.')
resource hostVmSetupExtension 'Microsoft.Compute/virtualMachines/extensions@2021-03-01' = {
  parent: vm
  name: 'HostConfiguration'
  location: location
  properties: {
    publisher: 'Microsoft.Compute'
    type: 'CustomScriptExtension'
    typeHandlerVersion: '1.9'
    autoUpgradeMinorVersion: true
    settings: {
      fileUris: [
        'https://raw.githubusercontent.com/george-markou/Azure-Hyper-V-Lab/main/HostConfig.ps1'
      ]
      commandToExecute: 'powershell -ExecutionPolicy Unrestricted -File HostConfig.ps1${assignManagedIdentity ? ' -UseManagedIdentity' : ''}'
    }

  }
  dependsOn: [
    vmExtension
  ]
}

@description('Assign the host identity Arc and monitoring roles in this resource group.')
module hostRoles 'hostRoles.bicep' = if (assignManagedIdentity) {
  name: '${computerName}-hostRoles'
  params: {
    principalId: vm.identity.principalId
  }
}
