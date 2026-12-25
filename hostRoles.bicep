@description('Principal ID of the lab host managed identity.')
param principalId string

var roleIds = [
  'cd570a14-e51a-42ad-bac8-bafd67325302'
  '749f88d5-cbae-40b8-bcfc-e573ddc772fa'
]

resource roles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for roleId in roleIds: {
  name: guid(resourceGroup().id, principalId, roleId)
  properties: {
    principalId: principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleId)
  }
}]
