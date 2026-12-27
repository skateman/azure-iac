// Home app registration module
// Microsoft Entra app registration for server-side OIDC sign-in (confidential
// web client). Sign-in is limited to assigned users or groups. Tenant-wide consent, user
// assignments and client secrets are not declared here: they would need tenant-wide Graph
// permissions on the deploying identity, so they are one-off manual steps (see the README).

extension 'br:mcr.microsoft.com/bicep/extensions/microsoftgraph/v1.0:1.0.0'

@description('Display / unique name of the app registration')
param appName string

@description('OIDC redirect URIs')
param redirectUris array

var graphAppId = '00000003-0000-0000-c000-000000000000'
var signInScopes = [
  { id: '37f7f235-527c-4136-accd-4a02d197296e', value: 'openid' }
  { id: '14dad69e-099b-42c9-810b-d002981feec1', value: 'profile' }
  { id: '64a6cdd6-aab1-4aaf-94b8-3cc8405e90d0', value: 'email' }
]

resource app 'Microsoft.Graph/applications@v1.0' = {
  displayName: appName
  uniqueName: appName
  signInAudience: 'AzureADMyOrg'
  web: {
    redirectUris: redirectUris
    implicitGrantSettings: {
      enableAccessTokenIssuance: false
      enableIdTokenIssuance: false
    }
  }
  requiredResourceAccess: [
    {
      resourceAppId: graphAppId
      resourceAccess: [for scope in signInScopes: { id: scope.id, type: 'Scope' }]
    }
  ]
  optionalClaims: {
    idToken: [
      { name: 'email', essential: false }
    ]
  }
}

resource sp 'Microsoft.Graph/servicePrincipals@v1.0' = {
  appId: app.appId
  appRoleAssignmentRequired: true
}

@description('Application (client) id (non-secret).')
output clientId string = app.appId

@description('Object id of the application, for `az ad app credential reset --id`.')
output appObjectId string = app.id

@description('Object id of the service principal, for user or group assignments.')
output servicePrincipalId string = sp.id

@description('OIDC issuer URL.')
output issuerUrl string = '${environment().authentication.loginEndpoint}${tenant().tenantId}/v2.0'
