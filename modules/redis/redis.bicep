param location string
param resourceSuffix string
param tags object = {}
param functionAppPrincipalId string = ''

var redisName = 'redis-${resourceSuffix}'
var redisCacheContributorRoleDefinitionId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'e0f68234-74aa-48ed-b826-c38b57376e17')

resource redis 'Microsoft.Cache/redis@2023-08-01' = {
  name: redisName
  location: location
  tags: tags
  properties: {
    enableNonSslPort: false
    minimumTlsVersion: '1.2'
    redisConfiguration: {
      'aad-enabled': 'true'
    }
  }
  sku: {
    name: 'Basic'
    family: 'C'
    capacity: 0
  }
}

resource redisCacheContributorAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(functionAppPrincipalId)) {
  name: guid(redis.id, functionAppPrincipalId, redisCacheContributorRoleDefinitionId)
  scope: redis
  properties: {
    roleDefinitionId: redisCacheContributorRoleDefinitionId
    principalId: functionAppPrincipalId
    principalType: 'ServicePrincipal'
  }
}

output redisHostname string = redis.properties.hostName
output redisSslPort int = 6380
output redisId string = redis.id
@secure()
output redisAccessKey string = redis.listKeys().primaryKey
