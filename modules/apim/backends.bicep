@description('Existing API Management service name to add backends to.')
param apimServiceName string

@description('Azure OpenAI endpoint URL (for example, https://aoai-xxx.openai.azure.com).')
param foundryEndpoint string

@description('Azure AI Foundry model deployment name.')
#disable-next-line no-unused-params
param foundryDeploymentName string

resource apimService 'Microsoft.ApiManagement/service@2024-06-01-preview' existing = {
  name: apimServiceName
}

resource copilotBackend 'Microsoft.ApiManagement/service/backends@2024-06-01-preview' = {
  name: 'copilot-backend'
  parent: apimService
  properties: {
    url: 'https://api.githubcopilot.com'
    protocol: 'http'
    description: 'GitHub Copilot Chat API — auth via cached installation token in policy'
    tls: {
      validateCertificateChain: true
      validateCertificateName: true
    }
  }
}

resource foundryBackend 'Microsoft.ApiManagement/service/backends@2024-06-01-preview' = {
  name: 'foundry-backend'
  parent: apimService
  properties: {
    url: '${foundryEndpoint}/openai'
    protocol: 'http'
    description: 'Azure AI Foundry (Azure OpenAI) — BYOK fallback, MI auth'
    credentials: any({
      header: {}
      query: {}
      certificate: []
      managedIdentity: {
        resource: 'https://cognitiveservices.azure.com'
      }
    })
    circuitBreaker: {
      rules: [
        {
          name: 'FoundryBreakerRule'
          failureCondition: {
            count: 3
            interval: 'PT1M'
            statusCodeRanges: [
              {
                min: 429
                max: 429
              }
              {
                min: 500
                max: 599
              }
            ]
          }
          tripDuration: 'PT30S'
          acceptRetryAfter: true
        }
      ]
    }
    tls: {
      validateCertificateChain: true
      validateCertificateName: true
    }
  }
}

output copilotBackendId string = copilotBackend.name
output foundryBackendId string = foundryBackend.name
