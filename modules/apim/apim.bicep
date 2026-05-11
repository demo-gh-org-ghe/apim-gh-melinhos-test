@description('Azure region for the API Management deployment.')
param location string

@description('Resource suffix used to build the API Management service name.')
param resourceSuffix string

@description('Tags applied to the API Management resources.')
param tags object = {}

@description('SKU for the API Management service.')
param apimSku string = 'Developer'

@description('Publisher email address for API Management notifications.')
param publisherEmail string

@description('Publisher name displayed in API Management.')
param publisherName string

@description('Log Analytics workspace resource ID used for the Azure Monitor logger.')
param lawId string

@description('Application Insights resource ID used for the Application Insights logger.')
param appInsightsId string = ''

@description('Application Insights instrumentation key used by the Application Insights logger.')
param appInsightsInstrumentationKey string = ''

@description('Application Insights connection string reserved for downstream module composition.')
param appInsightsConnectionString string = ''

@description('Key Vault name used for API Management named value secret references.')
param keyVaultName string

@description('Redis hostname used for the external API Management cache.')
param redisHostname string

@secure()
@description('Redis access key used for the external API Management cache connection string.')
param redisAccessKey string

@description('GitHub App client ID stored as a named value.')
param githubAppClientId string

@description('GitHub App installation ID stored as a named value.')
param githubAppInstallationId string

@description('Azure AI Foundry deployment name stored as a named value.')
param foundryDeploymentName string

var apimName = 'apim-${resourceSuffix}'
var githubAppPrivateKeySecretIdentifier = 'https://${keyVaultName}${environment().suffixes.keyvaultDns}/secrets/github-app-private-key'
var externalCacheConnectionString = '${redisHostname}:6380,password=${redisAccessKey},ssl=True,abortConnect=False'
var appInsightsLoggerCredentials = union({
  instrumentationKey: appInsightsInstrumentationKey
}, empty(appInsightsConnectionString) ? {} : {
  connectionString: appInsightsConnectionString
})

resource apimService 'Microsoft.ApiManagement/service@2024-06-01-preview' = {
  name: apimName
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  sku: {
    name: apimSku
    capacity: 1
  }
  properties: {
    publicNetworkAccess: 'Enabled'
    publisherEmail: publisherEmail
    publisherName: publisherName
    virtualNetworkType: 'None'
  }
}

resource azureMonitorLogger 'Microsoft.ApiManagement/service/loggers@2024-06-01-preview' = if (!empty(lawId)) {
  name: 'azuremonitor'
  parent: apimService
  properties: {
    description: 'Azure Monitor logger for API Management diagnostics'
    isBuffered: false
    loggerType: 'azureMonitor'
    resourceId: lawId
  }
}

resource appInsightsLogger 'Microsoft.ApiManagement/service/loggers@2024-06-01-preview' = if (!empty(appInsightsId)) {
  name: 'appinsights-logger'
  parent: apimService
  properties: {
    credentials: appInsightsLoggerCredentials
    description: 'Application Insights logger for API Management diagnostics'
    isBuffered: false
    loggerType: 'applicationInsights'
    resourceId: appInsightsId
  }
}

resource githubAppPrivateKeyNamedValue 'Microsoft.ApiManagement/service/namedValues@2024-06-01-preview' = {
  name: 'github-app-private-key'
  parent: apimService
  properties: {
    displayName: 'github-app-private-key'
    keyVault: {
      secretIdentifier: githubAppPrivateKeySecretIdentifier
    }
    secret: true
  }
}

resource githubAppClientIdNamedValue 'Microsoft.ApiManagement/service/namedValues@2024-06-01-preview' = {
  name: 'github-app-client-id'
  parent: apimService
  properties: {
    displayName: 'github-app-client-id'
    secret: false
    value: githubAppClientId
  }
}

resource githubAppInstallationIdNamedValue 'Microsoft.ApiManagement/service/namedValues@2024-06-01-preview' = {
  name: 'github-app-installation-id'
  parent: apimService
  properties: {
    displayName: 'github-app-installation-id'
    secret: false
    value: githubAppInstallationId
  }
}

resource foundryDeploymentNameNamedValue 'Microsoft.ApiManagement/service/namedValues@2024-06-01-preview' = {
  name: 'foundry-deployment-name'
  parent: apimService
  properties: {
    displayName: 'foundry-deployment-name'
    secret: false
    value: foundryDeploymentName
  }
}

resource defaultCache 'Microsoft.ApiManagement/service/caches@2024-06-01-preview' = {
  name: 'default'
  parent: apimService
  properties: {
    connectionString: externalCacheConnectionString
    description: 'Redis external cache for credit routing state'
    useFromLocation: 'default'
  }
}

output id string = apimService.id
output name string = apimService.name
output principalId string = apimService.identity.principalId!
output gatewayUrl string = apimService.properties.gatewayUrl
output loggerId string = empty(lawId) ? '' : azureMonitorLogger.id
