using 'main.bicep'

param publisherEmail = 'admin@contoso.com'
param publisherName = 'Contoso'
param githubAppClientId = 'Iv23liPw4NhbZ7Aw5Z89'
param githubAppInstallationId = '131436392'
param githubEnterpriseSlug = 'melinhos'
param githubAppPrivateKey = readEnvironmentVariable('GITHUB_APP_PRIVATE_KEY', '')
param environmentName = 'dev'
param apimSku = 'Developer'
param modelName = 'gpt-4o'
param modelVersion = '2024-11-20'
param modelCapacity = 30
param copilotMonthlyQuota = 300
