using 'main.bicep'

param publisherEmail = 'admin@contoso.com'
param publisherName = 'Contoso'
param githubAppClientId = '<REPLACE-WITH-YOUR-GITHUB-APP-CLIENT-ID>'
param githubAppInstallationId = '<REPLACE-WITH-YOUR-GITHUB-APP-INSTALLATION-ID>'
param githubEnterpriseSlug = '<REPLACE-WITH-YOUR-GITHUB-ENTERPRISE>'
param githubAppPrivateKey = readEnvironmentVariable('GITHUB_APP_PRIVATE_KEY', '')
param environmentName = 'dev'
param apimSku = 'Developer'
param modelName = 'gpt-4o'
param modelVersion = '2024-11-20'
param modelCapacity = 30
param copilotMonthlyQuota = 300
