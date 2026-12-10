// ============================================================================
// FitLife Digital — Infrastructure as Code (IaC) med Azure Bicep (Modul 15)
// Provisionerer VNet, NSG (Least Privilege), Static Public IP + DNS & Ubuntu VM
// ============================================================================

@description('Azure-region til deployment (Sweden Central eller North Europe anbefales på Azure for Students)')
param location string = resourceGroup().location

@description('Navn på den virtuelle container-host i Azure')
param vmName string = 'vm-fitlife-prod'

@description('VM-størrelse (2 vCPU / 8 GiB RAM x64 — Standard_B2s_v2 har fri kvote i norwayeast på Azure for Students)')
@allowed([
  'Standard_B2s_v2'
  'Standard_B2as_v2'
  'Standard_B2ats_v2'
  'Standard_B2ts_v2'
  'Standard_B2s'
  'Standard_B2ms'
  'Standard_D2s_v3'
  'Standard_D2s_v5'
])
param vmSize string = 'Standard_B2s_v2'

@description('Administrator-brugernavn til SSH')
param adminUsername string = 'azureuser'

@description('SSH Public Key (fx indholdet af ~/.ssh/id_ed25519.pub)')
@secure()
param sshPublicKey string

@description('Globalt unikt DNS-præfiks til Azure FQDN og HTTPS/TLS-certifikat')
param dnsLabelPrefix string = 'fitlife-${uniqueString(resourceGroup().id)}'

var vnetName = '${vmName}-vnet'
var subnetName = 'containers-subnet'
var nsgName = '${vmName}-nsg'
var publicIpName = '${vmName}-pip'
var nicName = '${vmName}-nic'

// Cloud-init script der automatisk installerer Docker Engine & Compose Plugin ved første boot
var cloudInitScript = base64('''#cloud-config
package_update: true
packages:
  - ca-certificates
  - curl
  - gnupg
  - git
  - openssl
runcmd:
  - install -m 0755 -d /etc/apt/keyrings
  - curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  - chmod a+r /etc/apt/keyrings/docker.gpg
  - echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" > /etc/apt/sources.list.d/docker.list
  - apt-get update
  - apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  - systemctl enable --now docker
  - usermod -aG docker azureuser
''')

// 1. Statisk offentlig IPv4-adresse med DNS-navn (FQDN til Let's Encrypt HTTPS)
resource publicIp 'Microsoft.Network/publicIPAddresses@2023-11-01' = {
  name: publicIpName
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
    dnsSettings: {
      domainNameLabel: dnsLabelPrefix
    }
  }
}

// 2. Network Security Group — Princippet om mindste privilegium (Modul 10)
// Kun port 22 (SSH), 80 (HTTP -> HTTPS redirect), 443 (HTTPS TLS) og 8000 (API-Gateway) er åbne.
// PostgreSQL, RabbitMQ, Vault, Loki, Grafana og interne microservices er lukket mod internettet.
resource nsg 'Microsoft.Network/networkSecurityGroups@2023-11-01' = {
  name: nsgName
  location: location
  properties: {
    securityRules: [
      {
        name: 'Allow-SSH-22'
        properties: {
          priority: 100
          protocol: 'Tcp'
          access: 'Allow'
          direction: 'Inbound'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '22'
        }
      }
      {
        name: 'Allow-HTTP-80'
        properties: {
          priority: 110
          protocol: 'Tcp'
          access: 'Allow'
          direction: 'Inbound'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '80'
        }
      }
      {
        name: 'Allow-HTTPS-443'
        properties: {
          priority: 120
          protocol: 'Tcp'
          access: 'Allow'
          direction: 'Inbound'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '443'
        }
      }
      {
        name: 'Allow-ApiGateway-8000'
        properties: {
          priority: 130
          protocol: 'Tcp'
          access: 'Allow'
          direction: 'Inbound'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '8000'
        }
      }
    ]
  }
}

// 3. Virtual Network & Subnet
resource vnet 'Microsoft.Network/virtualNetworks@2023-11-01' = {
  name: vnetName
  location: location
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.20.0.0/16'
      ]
    }
    subnets: [
      {
        name: subnetName
        properties: {
          addressPrefix: '10.20.1.0/24'
          networkSecurityGroup: {
            id: nsg.id
          }
        }
      }
    ]
  }
}

// 4. Network Interface Card (NIC)
resource nic 'Microsoft.Network/networkInterfaces@2023-11-01' = {
  name: nicName
  location: location
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          publicIPAddress: {
            id: publicIp.id
          }
          subnet: {
            id: vnet.properties.subnets[0].id
          }
        }
      }
    ]
  }
}

// 5. Ubuntu Server 24.04 LTS Virtual Machine (Docker Container Host)
resource vm 'Microsoft.Compute/virtualMachines@2024-03-01' = {
  name: vmName
  location: location
  properties: {
    hardwareProfile: {
      vmSize: vmSize
    }
    osProfile: {
      computerName: vmName
      adminUsername: adminUsername
      customData: cloudInitScript
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsername}/.ssh/authorized_keys'
              keyData: sshPublicKey
            }
          ]
        }
      }
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        createOption: 'FromImage'
        managedDisk: {
          storageAccountType: 'Premium_LRS'
        }
        diskSizeGB: 32
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: nic.id
        }
      ]
    }
  }
}

output publicIpAddress string = publicIp.properties.ipAddress
output fqdn string = publicIp.properties.dnsSettings.fqdn
output httpsUrl string = 'https://${publicIp.properties.dnsSettings.fqdn}'
output gatewayStatusUrl string = 'https://${publicIp.properties.dnsSettings.fqdn}/status'
output sshCommand string = 'ssh ${adminUsername}@${publicIp.properties.dnsSettings.fqdn}'
