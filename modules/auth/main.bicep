// Auth module
// Microsoft Entra app registrations: the SPA registration shared by every PWA and the
// home app registration for server-side sign-in. Deploying this needs the Microsoft Graph
// application permission Application.ReadWrite.OwnedBy on the deploying identity (see the README).

@description('Comma-separated app names hosted on the platform.')
@secure()
param apps string

@description('Domain suffix for the apps.')
@secure()
param appsDomainSuffix string

@description('Display / unique name of the home app registration.')
param homeAppName string = 'homeapp'

@description('Comma-separated host names (without the domain suffix) that sign users in. Empty skips the home app registration.')
@secure()
param homeApps string = ''

@description('Domain suffix for the home app hosts.')
@secure()
param homeAppsDomainSuffix string = ''

@description('OIDC callback path on every home app host.')
param homeCallbackPath string = '/oauth2/callback'

var homeRedirectUris = [for app in split(homeApps, ','): 'https://${trim(app)}.${homeAppsDomainSuffix}${homeCallbackPath}']

module spaApp 'spa/main.bicep' = {
  name: 'auth-spa'
  params: {
    apps: apps
    appsDomainSuffix: appsDomainSuffix
  }
}

module homeApp 'homeapp/main.bicep' = if (!empty(homeApps)) {
  name: 'auth-homeapp'
  params: {
    appName: homeAppName
    redirectUris: homeRedirectUris
  }
}

@description('SPA application (client) id (non-secret). The API token audience and the PWA sign-in client id.')
output spaClientId string = spaApp.outputs.clientId

@description('Home app application (client) id (non-secret); empty when skipped.')
output homeClientId string = homeApp.?outputs.clientId ?? ''

@description('Home app application object id, for adding or removing per-client credentials; empty when skipped.')
output homeAppObjectId string = homeApp.?outputs.appObjectId ?? ''
