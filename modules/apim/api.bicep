@description('Existing API Management service name to add the Copilot gateway API to.')
param apimServiceName string

@description('Raw API policy XML loaded by the caller with loadTextContent().')
param policyXml string

@description('API Management backend resource name for the GitHub Copilot upstream.')
param copilotBackendId string

@description('API Management backend resource name for the Azure AI Foundry upstream.')
param foundryBackendId string

@description('Public path segment exposed by API Management for the Copilot gateway API.')
param apiPath string = 'copilot-gateway'

@description('Full resource ID of the API Management Azure Monitor logger used for diagnostics.')
param apimLoggerId string = ''

resource apimService 'Microsoft.ApiManagement/service@2024-06-01-preview' existing = {
  name: apimServiceName
}

var processedPolicyXml = replace(
  replace(policyXml, '{backend-id}', foundryBackendId),
  '{copilot-backend-id}',
  copilotBackendId
)

resource api 'Microsoft.ApiManagement/service/apis@2024-06-01-preview' = {
  name: 'copilot-gateway-api'
  parent: apimService
  properties: {
    apiType: 'http'
    format: 'openapi+json'
    value: string(loadJsonContent('../../specs/copilot-gateway.json'))
    path: apiPath
    protocols: [
      'https'
    ]
    subscriptionRequired: true
    subscriptionKeyParameterNames: {
      header: 'api-key'
      query: 'api-key'
    }
    displayName: 'Copilot AI Gateway'
    description: 'OpenAI-compatible gateway with credit-based Copilot/Foundry routing'
  }
}

resource apiPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-06-01-preview' = {
  name: 'policy'
  parent: api
  properties: {
    format: 'rawxml'
    value: processedPolicyXml
  }
}

resource apiDiagnostics 'Microsoft.ApiManagement/service/apis/diagnostics@2024-06-01-preview' = if (!empty(apimLoggerId)) {
  name: 'azuremonitor'
  parent: api
  properties: {
    loggerId: apimLoggerId
    logClientIp: true
    sampling: {
      percentage: 100
      samplingType: 'fixed'
    }
    verbosity: 'information'
    largeLanguageModel: {
      logs: 'enabled'
      requests: {
        messages: 'all'
        maxSizeInBytes: 32768
      }
      responses: {
        messages: 'all'
        maxSizeInBytes: 32768
      }
    }
  }
}

output apiId string = api.id
output apiName string = api.name
