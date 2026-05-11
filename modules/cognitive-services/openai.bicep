@description('Azure region for the Azure OpenAI account.')
param location string

@description('Unique suffix used in resource naming.')
param resourceSuffix string

@description('Tags applied to the Azure OpenAI account.')
param tags object

@description('Azure OpenAI model name to deploy.')
param modelName string = 'gpt-4o'

@description('Azure OpenAI model version to deploy.')
param modelVersion string = '2024-11-20'

@description('Azure OpenAI deployment capacity in thousands of TPM.')
param modelCapacity int = 30

@description('Principal ID of APIM managed identity granted Azure OpenAI user access.')
param apimPrincipalId string

var accountName = 'aoai-${resourceSuffix}'
var openAiUserRoleDefinitionId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')

resource openAiAccount 'Microsoft.CognitiveServices/accounts@2024-10-01' = {
  name: accountName
  location: location
  tags: tags
  kind: 'OpenAI'
  sku: {
    name: 'S0'
  }
  properties: {
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
  }
}

resource modelDeployment 'Microsoft.CognitiveServices/accounts/deployments@2024-10-01' = {
  name: modelName
  parent: openAiAccount
  sku: {
    name: 'Standard'
    capacity: modelCapacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: modelName
      version: modelVersion
    }
  }
}

resource apimOpenAiUserRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(openAiAccount.id, apimPrincipalId, openAiUserRoleDefinitionId)
  scope: openAiAccount
  properties: {
    roleDefinitionId: openAiUserRoleDefinitionId
    principalId: apimPrincipalId
    principalType: 'ServicePrincipal'
  }
}

output endpoint string = openAiAccount.properties.endpoint
output deploymentName string = modelDeployment.name
output accountId string = openAiAccount.id
