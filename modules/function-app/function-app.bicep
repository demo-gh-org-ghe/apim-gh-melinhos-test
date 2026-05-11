@description('Azure region for the Function App deployment.')
param location string

@description('Resource suffix used to build resource names.')
param resourceSuffix string

@description('Tags applied to all resources.')
param tags object = {}

@description('Key Vault name used for the GitHub App private key reference.')
param keyVaultName string

@description('Azure Cache for Redis hostname.')
param redisHostname string

@description('Azure Cache for Redis SSL port.')
param redisSslPort int

@description('GitHub App client ID.')
param githubAppClientId string

@description('GitHub App installation ID.')
param githubAppInstallationId string

@description('GitHub Enterprise slug to monitor.')
param githubEnterpriseSlug string

@description('Monthly GitHub Copilot credit quota.')
param copilotMonthlyQuota int = 300

@description('Optional alert webhook URL.')
param alertWebhookUrl string = ''

@description('Application Insights connection string for the Function App.')
param appInsightsConnectionString string

var storageBlobDataOwnerRoleDefinitionId = 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'
var storageAccountContributorRoleDefinitionId = '17d1049b-9a84-46fb-8f53-869881c3d3ab'

var rawStorageAccountName = 'st${replace(resourceSuffix, '-', '')}func'
var storageAccountName = substring(toLower(rawStorageAccountName), 0, min(length(toLower(rawStorageAccountName)), 24))
var appServicePlanName = 'asp-${resourceSuffix}-func'
var functionAppName = 'func-${resourceSuffix}-credit-monitor'
var githubAppPrivateKeySecretUri = 'https://${keyVaultName}.vault.azure.net/secrets/github-app-private-key'

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
  location: location
  tags: tags
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    accessTier: 'Hot'
    allowSharedKeyAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
  }
}

resource appServicePlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: appServicePlanName
  location: location
  tags: tags
  kind: 'functionapp'
  sku: {
    name: 'Y1'
    tier: 'Dynamic'
  }
  properties: {
    reserved: true
  }
}

resource functionApp 'Microsoft.Web/sites@2023-12-01' = {
  name: functionAppName
  location: location
  tags: tags
  kind: 'functionapp,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: appServicePlan.id
    siteConfig: {
      linuxFxVersion: 'Python|3.11'
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      appSettings: [
        {
          name: 'AzureWebJobsStorage__accountName'
          value: storageAccount.name
        }
        {
          name: 'AzureWebJobsStorage__credential'
          value: 'managedidentity'
        }
        {
          name: 'FUNCTIONS_EXTENSION_VERSION'
          value: '~4'
        }
        {
          name: 'FUNCTIONS_WORKER_RUNTIME'
          value: 'python'
        }
        {
          name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
          value: appInsightsConnectionString
        }
        {
          name: 'GITHUB_APP_PRIVATE_KEY'
          value: '@Microsoft.KeyVault(SecretUri=${githubAppPrivateKeySecretUri})'
        }
        {
          name: 'GITHUB_APP_CLIENT_ID'
          value: githubAppClientId
        }
        {
          name: 'GITHUB_APP_INSTALLATION_ID'
          value: githubAppInstallationId
        }
        {
          name: 'GITHUB_ENTERPRISE_SLUG'
          value: githubEnterpriseSlug
        }
        {
          name: 'COPILOT_MONTHLY_QUOTA'
          value: string(copilotMonthlyQuota)
        }
        {
          name: 'REDIS_HOSTNAME'
          value: redisHostname
        }
        {
          name: 'REDIS_SSL_PORT'
          value: string(redisSslPort)
        }
        {
          name: 'ALERT_WEBHOOK_URL'
          value: alertWebhookUrl
        }
      ]
    }
    httpsOnly: true
  }
}

resource storageBlobDataOwnerAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storageAccount.id, functionApp.id, storageBlobDataOwnerRoleDefinitionId)
  scope: storageAccount
  properties: {
    principalId: functionApp.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataOwnerRoleDefinitionId)
  }
}

resource storageAccountContributorAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storageAccount.id, functionApp.id, storageAccountContributorRoleDefinitionId)
  scope: storageAccount
  properties: {
    principalId: functionApp.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageAccountContributorRoleDefinitionId)
  }
}

output functionAppName string = functionApp.name
output functionAppPrincipalId string = functionApp.identity.principalId!
output functionAppId string = functionApp.id
