// Virtual Network Bifrost Module
@description('WireGuard IP address/network range')
@secure()
param wgIpAddress string

@description('Onsite network prefixes routed through Heimdall')
param onsiteNetworkPrefixes array

var onsiteRoutes = [for networkPrefix in onsiteNetworkPrefixes: {
  name: 'route-to-onsite-${replace(replace(networkPrefix, '.', '-'), '/', '-')}'
  properties: {
    addressPrefix: networkPrefix
    nextHopType: 'VirtualAppliance'
    nextHopIpAddress: '10.45.9.9' // Heimdall
  }
}]
var onsiteSecurityRules = empty(onsiteNetworkPrefixes)
  ? []
  : [
      {
        name: 'AllowHamlah27ToTuya'
        properties: {
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '6668'
          sourceAddressPrefix: '10.45.9.27/32'
          destinationAddressPrefixes: onsiteNetworkPrefixes
          access: 'Allow'
          priority: 1020
          direction: 'Outbound'
        }
      }
      {
        name: 'AllowHamlah27ToShelly'
        properties: {
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '80'
          sourceAddressPrefix: '10.45.9.27/32'
          destinationAddressPrefixes: onsiteNetworkPrefixes
          access: 'Allow'
          priority: 1024
          direction: 'Outbound'
        }
      }
      {
        name: 'AllowHamlah27ToESPHome'
        properties: {
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRanges: [
            '3232'
            '6053'
          ]
          sourceAddressPrefix: '10.45.9.27/32'
          destinationAddressPrefixes: onsiteNetworkPrefixes
          access: 'Allow'
          priority: 1025
          direction: 'Outbound'
        }
      }
      {
        name: 'AllowHamlah27ToPingOnsite'
        properties: {
          protocol: 'Icmp'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: '10.45.9.27/32'
          destinationAddressPrefixes: onsiteNetworkPrefixes
          access: 'Allow'
          priority: 1026
          direction: 'Outbound'
        }
      }
      {
        name: 'DenyOtherTrafficToOnsiteNetworks'
        properties: {
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: '*'
          destinationAddressPrefixes: onsiteNetworkPrefixes
          access: 'Deny'
          priority: 1030
          direction: 'Outbound'
        }
      }
    ]

// Route Table to override Azure's default 10.0.0.0/8 drop route
resource routeTable 'Microsoft.Network/routeTables@2023-11-01' = {
  name: 'rt-bifrost'
  location: resourceGroup().location
  properties: {
    routes: [
      {
        name: 'route-to-wireguard'
        properties: {
          addressPrefix: '${substring(wgIpAddress, 0, lastIndexOf(wgIpAddress, '.'))}.0/24'
          nextHopType: 'VirtualAppliance'
          nextHopIpAddress: '10.45.9.9' // Heimdall
        }
      }
      ...onsiteRoutes
    ]
  }
}

// Virtual Network
resource virtualNetwork 'Microsoft.Network/virtualNetworks@2023-11-01' = {
  name: 'vnet-bifrost'
  location: resourceGroup().location
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.45.9.0/24'
        '10.45.18.0/28' // longitude decimal (9.18°E), Flex Consumption integration
      ]
    }
    subnets: [
      {
        name: 'snet-bifrost'
        properties: {
          addressPrefix: '10.45.9.0/24'
          networkSecurityGroup: {
            id: networkSecurityGroup.id
          }
          routeTable: {
            id: routeTable.id
          }
        }
      }
      {
        name: 'snet-gjallarhorn'
        properties: {
          addressPrefix: '10.45.18.0/28' // 10.45.18.1 - 10.45.18.14 (delegated to Flex Consumption, ~11 usable instances)
          networkSecurityGroup: {
            id: networkSecurityGroup.id
          }
          delegations: [
            {
              name: 'flex-consumption'
              properties: {
                serviceName: 'Microsoft.App/environments'
              }
            }
          ]
        }
      }
    ]
  }
}

// Network Security Group for the subnets
resource networkSecurityGroup 'Microsoft.Network/networkSecurityGroups@2023-11-01' = {
  name: 'nsg-bifrost'
  location: resourceGroup().location
  properties: {
    securityRules: [
      {
        name: 'AllowInternalCommunication'
        properties: {
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefixes: [
            '10.45.9.0/24'
            '10.45.18.0/28'
          ]
          destinationAddressPrefixes: [
            '10.45.9.0/24'
            '10.45.18.0/28'
          ]
          access: 'Allow'
          priority: 1000
          direction: 'Inbound'
        }
      }
      {
        name: 'AllowWireGuardClients'
        properties: {
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: '${substring(wgIpAddress, 0, lastIndexOf(wgIpAddress, '.'))}.0/24'
          destinationAddressPrefix: '10.45.9.0/24'
          access: 'Allow'
          priority: 1010
          direction: 'Inbound'
        }
      }
      {
        name: 'AllowWireGuardClientsOutbound'
        properties: {
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: '10.45.9.0/24'
          destinationAddressPrefix: '${substring(wgIpAddress, 0, lastIndexOf(wgIpAddress, '.'))}.0/24'
          access: 'Allow'
          priority: 1010
          direction: 'Outbound'
        }
      }
      {
        name: 'AllowWireGuardInbound'
        properties: {
          protocol: 'UDP'
          sourcePortRange: '*'
          destinationPortRange: '51820'
          sourceAddressPrefix: '*'
          destinationAddressPrefix: '10.45.9.9'
          access: 'Allow'
          priority: 1020
          direction: 'Inbound'
        }
      }
      ...onsiteSecurityRules
    ]
  }
}

// Outputs
@description('The resource ID of the virtual network')
output virtualNetworkId string = virtualNetwork.id

@description('The name of the virtual network')
output virtualNetworkName string = virtualNetwork.name

@description('The resource ID of the default subnet')
output defaultSubnetId string = virtualNetwork.properties.subnets[0].id

@description('The name of the default subnet')
output defaultSubnetName string = virtualNetwork.properties.subnets[0].name

@description('The resource ID of the Gjallarhorn subnet (for Flex Consumption VNet integration)')
output gjallarhornSubnetId string = virtualNetwork.properties.subnets[1].id

@description('The resource ID of the network security group')
output networkSecurityGroupId string = networkSecurityGroup.id

@description('The address space of the virtual network')
output addressSpace string = virtualNetwork.properties.addressSpace.addressPrefixes[0]

@description('The default subnet address prefix')
output defaultSubnetAddressPrefix string = virtualNetwork.properties.subnets[0].properties.addressPrefix
