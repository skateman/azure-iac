# azure-iac [![Deploy](https://github.com/skateman/azure-iac/actions/workflows/deploy.yml/badge.svg)](https://github.com/skateman/azure-iac/actions/workflows/deploy.yml)

Declarative configuration of an Azure resource group with reconciliation.

## Contents
`main.bicep` and `keyvault.bicep` (deployed by CI) describe:
* Key Vault
* Virtual Network - `vnet-bifrost`
  * Routes `onsiteNetworkPrefixes` through Heimdall
  * Allows only Home Assistant to reach those networks on Tuya TCP port `6668`
    and ESPHome native API/OTA TCP ports `6053`/`3232`
  * Allows Home Assistant ICMP echo for ESPHome dashboard status checks
* Virtual Machine - `vm-heimdall`
  * With a public IP
  * Exposing WireGuard
* Virtual Machine - `vm-hamlah27`
  * Without a public IP
  * Accessible via `vm-heimdall`
  * Running Home Assistant OS
* Function App - `fn-nexus`
  * Node.js 24 runtime
  * Running functions from https://github.com/skateman/nexus
  * Hosts the SPA platform APIs under `/api/<app>/*`
* Azure OpenAI - `oai`
  * GPT-5.4-nano model with Global deployment
* Azure Speech Services - `speech`
* Static Web Apps - `swa-<app>` (one per app in `apps`)
  * Free tier; hosts each PWA. Custom domain derived as `<app>.<suffix>`
  * Per-app module under `modules/static-web-app`, instantiated in a loop over the `apps` list
* Microsoft Entra app registrations - `modules/auth`
  * `spa` - browser sign-in for every PWA (see [SPA app registration](#spa-app-registration))
  * `homeapp` - server-side web sign-in, e.g. for an OIDC reverse proxy
    (see [Home app registration](#home-app-registration))

## Setup
First of all, you would need a resource group that ARM/bicep would fully manage. Ideally, this should be empty to avoid collisions with the reconciler.

```sh
az group create --name <rgName> --location <rgLocation>
```

### OIDC for GitHub in Azure
1. Create an application and a service principal:
```sh
az ad app create --display-name "github-oidc-app" --sign-in-audience AzureADMyOrg
az ad sp create --id <appId>
```

2. Create a custom role for accessing the Key Vault for deployment
```sh
az role definition create --role-definition '{
  "Name": "Key Vault Deploy Only",
  "Description": "Allows ARM to resolve Key Vault parameter references during deployment",
  "Actions": [
    "Microsoft.KeyVault/vaults/deploy/action"
  ],
  "AssignableScopes": [
    "/subscriptions/<subId>"
  ]
}'
```

3. Create a custom role for assigning roles to the Managed Identities the templates create. On
its own it can assign any role to anyone in the Resource Group; the condition in step 5
narrows it:
```sh
az role definition create --role-definition '{
  "Name": "Key Vault Access Grantor",
  "Description": "Allows granting roles to Managed Identities under a Resource Group; restricted by the assignment condition",
  "Actions": [
    "Microsoft.Authorization/roleAssignments/write",
    "Microsoft.Authorization/roleAssignments/read",
    "Microsoft.Authorization/roleDefinitions/read"
  ],
  "AssignableScopes": [
    "/subscriptions/<subId>/resourceGroups/<rgName>"
  ]
}'
```

4. Create a custom Azure Policy that prevents self-assignment. A role assignment's
`principalId` is the Service Principal's object id (`<spObjectId>`,
`az ad sp show --id <appId> --query id -o tsv`), not the application id:
```sh
az policy definition create \
  --name "prevent-github-oidc-self-assignment" \
  --display-name "Prevent GitHub OIDC Self-Assignment" \
  --description "Prevents GitHub OIDC Service Principal from assigning roles to itself" \
  --mode "All" \
  --rules '{
    "if": {
      "allOf": [
        {
          "field": "type",
          "equals": "Microsoft.Authorization/roleAssignments"
        },
        {
          "value": "[requestContext().identity.appid]",
          "equals": "<appId>"
        },
        {
          "field": "Microsoft.Authorization/roleAssignments/principalId",
          "equals": "<spObjectId>"
        }
      ]
    },
    "then": {
      "effect": "deny"
    }
  }'

az policy assignment create --name "no-github-oidc-self-assignment" --policy "prevent-github-oidc-self-assignment" --scope "/subscriptions/<subId>/resourceGroups/<rgName>"
```

5. Assign the Contributor role and the custom roles to the Service Principal. The condition
on `Key Vault Access Grantor` lets it assign only the built-in roles the templates use
(Storage Blob Data Owner, Storage Account Contributor, Storage Table Data Contributor,
Key Vault Secrets User, Website Contributor), only to service principals and never to
itself. Add a role's id to the list when a template starts assigning it:
```sh
az role assignment create --assignee <appId> --role Contributor --scope /subscriptions/<subId>/resourceGroups/<rgName>
az role assignment create --assignee <appId> --role "Key Vault Deploy Only" --scope /subscriptions/<subId>/resourceGroups/<rgName>
az role assignment create --assignee <appId> --role "Key Vault Access Grantor" --scope /subscriptions/<subId>/resourceGroups/<rgName> \
  --condition-version 2.0 --condition "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {b7e6dc6d-f1e8-4753-8033-0f276bb0955b, 17d1049b-9a84-46fb-8f53-869881c3d3ab, 0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3, 4633458b-17de-408a-b874-0445c86b69e6, de139f84-1756-47ae-9be6-808fbbe84772} AND @Request[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAllValues:StringEqualsIgnoreCase {'ServicePrincipal'} AND @Request[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAllValues:GuidNotEquals {<spObjectId>}))"
```

6. Grant the Service Principal the Microsoft Graph application permission
`Application.ReadWrite.OwnedBy`, so `modules/auth` can create and update the app
registrations, then admin-consent it (needs Global Administrator or Privileged Role
Administrator):
```sh
az ad app permission add --id <appId> --api 00000003-0000-0000-c000-000000000000 \
  --api-permissions 18a4783c-866b-4cc7-a460-3d5e5662c884=Role
az ad app permission admin-consent --id <appId>
```
The permission only covers apps the Service Principal owns. A registration that already
existed before CI managed it (for example `spa`, if it was created by hand) needs the
Service Principal added as an owner of both the app and its service principal first:
```sh
CI_SP=$(az ad sp show --id <appId> --query id -o tsv)
EXISTING_SP=$(az ad sp show --id <existing app appId> --query id -o tsv)
az ad app owner add --id <existing app appId> --owner-object-id "$CI_SP"
az rest --method post \
  --url "https://graph.microsoft.com/v1.0/servicePrincipals/$EXISTING_SP/owners/\$ref" \
  --body "{\"@odata.id\": \"https://graph.microsoft.com/v1.0/directoryObjects/$CI_SP\"}"
```
If `admin-consent` does not take effect (`az rest --method get --url
"https://graph.microsoft.com/v1.0/servicePrincipals/$CI_SP/appRoleAssignments"` stays
empty), grant the permission directly:
```sh
az rest --method post \
  --url "https://graph.microsoft.com/v1.0/servicePrincipals/$CI_SP/appRoleAssignments" \
  --body "{\"principalId\": \"$CI_SP\", \"resourceId\": \"$(az ad sp show --id 00000003-0000-0000-c000-000000000000 --query id -o tsv)\", \"appRoleId\": \"18a4783c-866b-4cc7-a460-3d5e5662c884\"}"
```
CI never holds tenant-wide Graph permissions, so the home app's consent and user assignments
are one-off manual steps (see [Home app registration](#home-app-registration)).

7. Create federated credentials for GitHub:
```sh
az ad app federated-credential create --id <appId> --parameters '{
  "name": "github-oidc-deploy",
  "issuer": "https://token.actions.githubusercontent.com",
  "subject": "repo:<user>/<repo>:refs/heads/master",
  "audiences": [
    "api://AzureADTokenExchange"
  ]
}'
az ad app federated-credential create --id <appId> --parameters '{
  "name": "github-oidc-validate",
  "issuer": "https://token.actions.githubusercontent.com",
  "subject": "repo:<user>/<repo>:pull_request",
  "audiences": [
    "api://AzureADTokenExchange"
  ]
}'
```

8. In the repository set the following secrets:
* `AZURE_CLIENT_ID`
* `AZURE_TENANT_ID`
* `AZURE_SUBSCRIPTION_ID`
* `AZURE_RESOURCE_GROUP`

### Key Vault secrets
The pipeline deploys two bicep files after each other. The first step is the creation of a Key Vault defined in `keyvault.bicep` that needs to be manually populated with the following secrets:
* `ssh-public-key`
* `wg-ip-address`
* `wg-private-key`
* `wg-peer-*`
* `apps`, `apps-domain-suffix`, `owner-oid` - see [SPA app registration](#spa-app-registration)
* `home-apps`, `home-apps-domain-suffix` - see [Home app registration](#home-app-registration)
* the function secrets listed in `secretNames` in `modules/fn-nexus/main.bicep`

As long as the Key Vault does not contain these secrets, the resources defined in the `main.bicep` will fail to deploy. By default, not even the owner of the Resource Group has access to the contents of the Key Vault. Our proposed approach is to create a role that enables the creation but not the reading of secrets and assign it to a user:

1. Create a custom role:
```sh
az role definition create --role-definition '{
  "Name": "Key Vault Secrets Write Only",
  "Description": "Can create, write, and list Key Vault secrets but cannot read secret values",
  "Actions": [],
  "DataActions": [
    "Microsoft.KeyVault/vaults/secrets/setSecret/action",
    "Microsoft.KeyVault/vaults/secrets/readMetadata/action",
    "Microsoft.KeyVault/vaults/secrets/delete"
  ],
  "AssignableScopes": [
    "/subscriptions/<subId>"
  ]
}'
```

2. Assign the custom role to your user:
```sh
az role assignment create --assignee <userId> --role "Key Vault Secrets Write Only" --scope /subscriptions/<subId>/resourceGroups/<rgName>
```

After this your user can populate the Key Vault with the required secrets without being able to read them.

### HAOS base image
The Home Assistant Operating System [image](https://github.com/home-assistant/operating-system/releases) is only published in VHDX format, which is not supported by Azure. Therefore, you have to convert it to fixed-size VHD after unzipping:
```powershell
Convert-VHD -Path "haos_ova-xx.y.vhdx" -DestinationPath "haos.vhd" -VHDType Fixed
```

Unfortunately, uploading the image turned out to be the biggest challenge, the only way it was sucessful was to use the Azure Storage Explorer with the following parameters:
* Disk name: hamlah27
* OS type: Linux
* Availability Zone: None
* Account type: Premium SSD
* Hyper-V generation: V2
* Architecture: x64

It is important that you name the image `hamlah27` as ARM will expect it under this name.

## SPA app registration
`modules/auth/spa` defines `spa`, a single-tenant Microsoft Entra app registration shared by
every PWA. The PWAs sign in in the browser (no client secret) and request its
`access_as_user` scope to call `fn-nexus`, which validates the tokens against its client id.
Redirect URIs are derived from the `apps` list + the domain suffix as `https://<app>.<suffix>`,
plus `http://localhost:5173` for local development. `main.bicep` deploys it through
`modules/auth` and passes the client id to `fn-nexus`.

Populate its Key Vault secrets before the first deployment. `owner-oid` is the object id
of the user `fn-nexus` treats as the owner:

```sh
az keyvault secret set --vault-name <kv> --name apps --value <apps>
az keyvault secret set --vault-name <kv> --name apps-domain-suffix --value <suffix>
az keyvault secret set --vault-name <kv> --name owner-oid \
  --value "$(az ad signed-in-user show --query id -o tsv)"
```

After a deployment, read the client id for the PWA build (`VITE_ENTRA_CLIENT_ID`):

```sh
az ad app list --filter "uniqueName eq 'spa'" --query "[0].appId" -o tsv
```

### Onboarding an app / binding custom domains
1. Add the app to the `apps` Key Vault secret, then deploy `main.bicep`: its redirect URI
   is added and its `swa-<app>` is created. Read its default `*.azurestaticapps.net` hostname.
2. Add a Namecheap CNAME `<app>.<suffix>` → that default hostname.
3. Bind the custom domain **once** (out-of-band — not in the reconciling template):
   ```sh
   az staticwebapp hostname set --name swa-<app> --hostname <app>.<suffix>
   ```
   The binding persists; the auto-deploying `main.bicep` never touches it (ARM incremental
   mode leaves resources it doesn't declare alone).

`corsAllowedOrigins` and the redirect URIs are derived from the `apps` list + the suffix,
so no per-app edits are needed there.

## Home app registration
`modules/auth/homeapp` defines `homeapp`, a single-tenant confidential (server-side) web
client, e.g. for an OIDC reverse proxy. One registration serves any number of clients:
each signs users in on its own host and keeps its own client secret. Only users or groups assigned to the app can sign in. `main.bicep`
deploys it through `modules/auth`.

Redirect URIs are derived from the `home-apps` list + its domain suffix as
`https://<host>.<suffix>/oauth2/callback`. `home-apps` holds the client host names without
the suffix, comma-separated; onboard a client by adding its host and redeploying:

```sh
az keyvault secret set --vault-name <kv> --name home-apps --value <hosts>
az keyvault secret set --vault-name <kv> --name home-apps-domain-suffix --value <suffix>
```

### Allowing a user to sign in
After the first deployment, allow each user once with your own `az login`. This needs Cloud
Application Administrator, Application Administrator or Global Administrator, which is why
CI does not do it. The first command consents to `openid profile email` on that user's
behalf only, so they never see a consent prompt; the second assigns them to the app, which
is what lets them sign in. The example allows the signed-in user:

```sh
USER_ID=$(az ad signed-in-user show --query id -o tsv)
SP_ID=$(az ad sp list --filter "displayName eq 'homeapp'" --query '[0].id' -o tsv)
GRAPH_SP_ID=$(az ad sp show --id 00000003-0000-0000-c000-000000000000 --query id -o tsv)
az rest --method post --url "https://graph.microsoft.com/v1.0/oauth2PermissionGrants" \
  --body "{\"clientId\": \"$SP_ID\", \"consentType\": \"Principal\", \"principalId\": \"$USER_ID\", \"resourceId\": \"$GRAPH_SP_ID\", \"scope\": \"openid profile email\"}"
az rest --method post \
  --url "https://graph.microsoft.com/v1.0/servicePrincipals/$SP_ID/appRoleAssignedTo" \
  --body "{\"principalId\": \"$USER_ID\", \"resourceId\": \"$SP_ID\", \"appRoleId\": \"00000000-0000-0000-0000-000000000000\"}"
```

For another user, set `USER_ID` to their object id. To allow a group, assign its object id
instead; its members then need tenant-wide consent (`az ad app permission admin-consent`),
because per-user consent cannot target a group.

### Client credentials
Give every client its own client secret (`--append` keeps the others), so one can be
revoked alone. Store it only on that client, never in this repository:

```sh
APP_OBJECT_ID=$(az ad app list --filter "uniqueName eq 'homeapp'" --query '[0].id' -o tsv)
az ad app credential reset --id "$APP_OBJECT_ID" --append \
  --display-name <client> --years 2 --query password -o tsv
```

Retire a client by removing its host from `home-apps`, redeploying and deleting its
credential:

```sh
az ad app credential list --id "$APP_OBJECT_ID" --query "[].{name:displayName,keyId:keyId}"
az ad app credential delete --id "$APP_OBJECT_ID" --key-id <keyId>
```

### When Entra is unavailable
Entra is only contacted when a browser signs in. During an outage new sign-ins fail, but
existing sessions keep working as long as the client validates its own session
cookie and does not refresh tokens with Entra. Falling back to each service's own login is
the client's job, not this registration's.

## Troubleshooting
The VM deployment might fail if you have not accepted the license agreements for the SKU. Unfortunately, this cannot be done via bicep:
```sh
az vm image terms accept --publisher kinvolk --offer flatcar-container-linux-free --plan lts2024-gen2
```

The first deployment of a new app registration can fail with `Authorization_RequestDenied: ... the
backing application of the service principal being created must in the local tenant`. Entra has
not yet replicated the application created a moment earlier; re-run the failed job.

## License
The application is available as open source under the terms of the [MIT License](http://opensource.org/licenses/MIT).
