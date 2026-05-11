targetScope = 'resourceGroup'

@description('Azure region for all resources in this deployment.')
param location string = resourceGroup().location

@description('Environment name used in resource naming.')
param environmentName string = 'dev'

@description('Publisher email address for API Management notifications.')
param publisherEmail string

@description('Publisher name displayed in API Management.')
param publisherName string

@secure()
@description('GitHub App private key PEM stored in Key Vault.')
param githubAppPrivateKey string

@description('GitHub App client ID.')
param githubAppClientId string

@description('GitHub App installation ID.')
param githubAppInstallationId string

@description('GitHub Enterprise slug to monitor.')
param githubEnterpriseSlug string

@description('Monthly GitHub Copilot credit quota.')
param copilotMonthlyQuota int = 300

@description('SKU for the API Management service.')
param apimSku string = 'Developer'

@description('Azure OpenAI model name to deploy.')
param modelName string = 'gpt-4o'

@description('Azure OpenAI model version to deploy.')
param modelVersion string = '2024-11-20'

@description('Azure OpenAI deployment capacity in thousands of TPM.')
param modelCapacity int = 30

@description('Optional webhook URL for alert notifications.')
param alertWebhookUrl string = ''

@description('Tags applied to all deployed resources.')
param tags object = {
  project: 'apim-copilot-gateway'
  environment: environmentName
}

var resourceSuffix = '${environmentName}-${uniqueString(resourceGroup().id)}'
var policyXml = loadTextContent('../policies/copilot-gateway.xml')
var keyVaultSecretsUserRoleDefinitionId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6')
var redisCacheContributorRoleDefinitionId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'e0f68234-74aa-48ed-b826-c38b57376e17')
var rawKeyVaultName = 'kv-${resourceSuffix}'
var keyVaultName = substring(rawKeyVaultName, 0, min(length(rawKeyVaultName), 24))
var redisName = 'redis-${resourceSuffix}'

// Monitoring foundation shared by APIM and the Function App.
module monitorModule '../modules/monitor/monitor.bicep' = {
  name: 'monitor-${resourceSuffix}'
  params: {
    location: location
    resourceSuffix: resourceSuffix
    tags: tags
  }
}

// Key Vault is created first; RBAC is added later once managed identities exist.
module keyVaultModule '../modules/keyvault/keyvault.bicep' = {
  name: 'keyvault-${resourceSuffix}'
  params: {
    location: location
    resourceSuffix: resourceSuffix
    tags: tags
    githubAppPrivateKey: githubAppPrivateKey
    principalIds: []
  }
}

// Redis is created before the Function App; access RBAC is added later to avoid a circular dependency.
module redisModule '../modules/redis/redis.bicep' = {
  name: 'redis-${resourceSuffix}'
  params: {
    location: location
    resourceSuffix: resourceSuffix
    tags: tags
    functionAppPrincipalId: ''
  }
}

// APIM can be created before OpenAI because it only needs the deployment name as configuration.
module apimModule '../modules/apim/apim.bicep' = {
  name: 'apim-${resourceSuffix}'
  params: {
    location: location
    resourceSuffix: resourceSuffix
    tags: tags
    apimSku: apimSku
    publisherEmail: publisherEmail
    publisherName: publisherName
    lawId: monitorModule.outputs.workspaceId
    appInsightsId: monitorModule.outputs.appInsightsId
    appInsightsInstrumentationKey: monitorModule.outputs.appInsightsInstrumentationKey
    appInsightsConnectionString: monitorModule.outputs.appInsightsConnectionString
    keyVaultName: keyVaultModule.outputs.keyVaultName
    redisHostname: redisModule.outputs.redisHostname
    redisAccessKey: redisModule.outputs.redisAccessKey
    githubAppClientId: githubAppClientId
    githubAppInstallationId: githubAppInstallationId
    foundryDeploymentName: modelName
  }
}

// Azure OpenAI depends on APIM so the APIM managed identity can receive RBAC during deployment.
module openaiModule '../modules/cognitive-services/openai.bicep' = {
  name: 'openai-${resourceSuffix}'
  params: {
    location: location
    resourceSuffix: resourceSuffix
    tags: tags
    modelName: modelName
    modelVersion: modelVersion
    modelCapacity: modelCapacity
    apimPrincipalId: apimModule.outputs.principalId
  }
}

// Function App depends on shared monitoring, Key Vault, and Redis outputs.
module functionAppModule '../modules/function-app/function-app.bicep' = {
  name: 'function-${resourceSuffix}'
  params: {
    location: location
    resourceSuffix: resourceSuffix
    tags: tags
    keyVaultName: keyVaultModule.outputs.keyVaultName
    redisHostname: redisModule.outputs.redisHostname
    redisSslPort: redisModule.outputs.redisSslPort
    githubAppClientId: githubAppClientId
    githubAppInstallationId: githubAppInstallationId
    githubEnterpriseSlug: githubEnterpriseSlug
    copilotMonthlyQuota: copilotMonthlyQuota
    alertWebhookUrl: alertWebhookUrl
    appInsightsConnectionString: monitorModule.outputs.appInsightsConnectionString
  }
}

// APIM backends for GitHub Copilot and Azure OpenAI.
module backendsModule '../modules/apim/backends.bicep' = {
  name: 'backends-${resourceSuffix}'
  params: {
    apimServiceName: apimModule.outputs.name
    foundryEndpoint: openaiModule.outputs.endpoint
    foundryDeploymentName: openaiModule.outputs.deploymentName
  }
}

// Public API surface and policy wiring.
module apiModule '../modules/apim/api.bicep' = {
  name: 'api-${resourceSuffix}'
  params: {
    apimServiceName: apimModule.outputs.name
    policyXml: policyXml
    copilotBackendId: backendsModule.outputs.copilotBackendId
    foundryBackendId: backendsModule.outputs.foundryBackendId
    apimLoggerId: apimModule.outputs.loggerId
  }
}

resource existingKeyVault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: keyVaultName
}

resource existingRedis 'Microsoft.Cache/redis@2023-08-01' existing = {
  name: redisName
}

// Post-deployment RBAC to break circular dependencies.
resource keyVaultSecretsUserForApim 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, keyVaultName, 'apim-keyvault-secrets-user')
  scope: existingKeyVault
  properties: {
    roleDefinitionId: keyVaultSecretsUserRoleDefinitionId
    principalId: apimModule.outputs.principalId
    principalType: 'ServicePrincipal'
  }
}

resource keyVaultSecretsUserForFunction 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, keyVaultName, 'function-keyvault-secrets-user')
  scope: existingKeyVault
  properties: {
    roleDefinitionId: keyVaultSecretsUserRoleDefinitionId
    principalId: functionAppModule.outputs.functionAppPrincipalId
    principalType: 'ServicePrincipal'
  }
}

resource redisCacheContributorForFunction 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, redisName, 'function-redis-cache-contributor')
  scope: existingRedis
  properties: {
    roleDefinitionId: redisCacheContributorRoleDefinitionId
    principalId: functionAppModule.outputs.functionAppPrincipalId
    principalType: 'ServicePrincipal'
  }
}

output apimName string = apimModule.outputs.name
output apimGatewayUrl string = apimModule.outputs.gatewayUrl
output keyVaultName string = keyVaultModule.outputs.keyVaultName
output openAiEndpoint string = openaiModule.outputs.endpoint
output openAiDeploymentName string = openaiModule.outputs.deploymentName
output functionAppName string = functionAppModule.outputs.functionAppName
output redisHostname string = redisModule.outputs.redisHostname
output apiId string = apiModule.outputs.apiId
