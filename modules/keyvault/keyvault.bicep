@description('Azure region for the Key Vault deployment.')
param location string

@description('Resource suffix used to build the Key Vault name.')
param resourceSuffix string

@description('Tags applied to the Key Vault resource.')
param tags object = {}

@secure()
@description('GitHub App private key PEM stored as a Key Vault secret.')
param githubAppPrivateKey string

@description('Object IDs for managed identities that require the Key Vault Secrets User role.')
param principalIds array = []

var rawKeyVaultName = 'kv-${resourceSuffix}'
var keyVaultName = substring(rawKeyVaultName, 0, min(length(rawKeyVaultName), 24))
var secretName = 'github-app-private-key'
var keyVaultSecretsUserRoleDefinitionId = '4633458b-17de-408a-b874-0445c86b69e6'

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: keyVaultName
  location: location
  tags: tags
  properties: {
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 7
    sku: {
      family: 'A'
      name: 'standard'
    }
    tenantId: tenant().tenantId
  }
}

resource githubAppPrivateKeySecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  name: '${keyVault.name}/${secretName}'
  properties: {
    value: githubAppPrivateKey
  }
}

resource keyVaultSecretsUserAssignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for principalId in principalIds: {
  name: guid(keyVault.id, principalId, keyVaultSecretsUserRoleDefinitionId)
  scope: keyVault
  properties: {
    principalId: principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', keyVaultSecretsUserRoleDefinitionId)
  }
}]

output keyVaultName string = keyVault.name
output keyVaultUri string = keyVault.properties.vaultUri
output secretUri string = '${keyVault.properties.vaultUri}secrets/${secretName}'
