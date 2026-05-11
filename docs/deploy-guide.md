# Deployment Guide: APIM Copilot AI Gateway

This guide covers the full manual deployment path for this repository, from creating the GitHub App through validating the Azure API Management (APIM) gateway end to end.

Assumptions:

- You are starting from a clean Azure subscription.
- You have Azure CLI access and permission to create role assignments.
- You are running commands from a Linux shell (Ubuntu/Debian examples below).
- You cloned this repo to `/home/fred/projects/apim-gh`.

This repo deploys:

- Azure API Management (Developer SKU by default)
- Azure OpenAI / Azure AI Foundry fallback deployment
- Azure Function (Python 3.11, timer-triggered every 5 minutes)
- Azure Cache for Redis
- Azure Key Vault
- Log Analytics + Application Insights

The Bicep entry point is `infra/main.bicep`, the default parameter file is `infra/main.bicepparam`, the Function code is `function/function_app.py`, and the APIM policy is `policies/copilot-gateway.xml`.

## Prerequisites

### Tooling

The commands below assume Ubuntu/Debian. Install everything up front:

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl apt-transport-https lsb-release gnupg software-properties-common unzip jq python3 python3-pip python3-venv redis-tools

# Azure CLI
curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash

# Bicep CLI via Azure CLI
az bicep install

# GitHub CLI
curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg
sudo chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
sudo apt-get update
sudo apt-get install -y gh

# Azure Functions Core Tools v4
DISTRO_CODENAME=$(lsb_release -cs)
curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | sudo gpg --dearmor -o /usr/share/keyrings/microsoft-prod.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/microsoft-prod.gpg] https://packages.microsoft.com/ubuntu/${DISTRO_CODENAME}/prod ${DISTRO_CODENAME} main" | sudo tee /etc/apt/sources.list.d/microsoft-prod.list >/dev/null
sudo apt-get update
sudo apt-get install -y azure-functions-core-tools-4
```

Verify versions:

```bash
az version
az bicep version
gh --version
python3 --version
func --version
redis-cli --version
```

### Azure subscription requirements

You need, at minimum, the following on the target subscription or resource group:

- **Contributor**
- **User Access Administrator**

Why both are required in this repo:

- `infra/main.bicep` creates resources.
- The deployment also creates RBAC assignments for:
  - APIM -> Key Vault Secrets User
  - Function App -> Key Vault Secrets User
  - Function App -> Redis Cache Contributor
  - APIM -> Cognitive Services OpenAI User
  - Function App -> Storage Blob Data Owner / Storage Account Contributor

### GitHub requirements

You need:

- A GitHub Enterprise with one or more organizations using **Copilot Business or Copilot Enterprise**
- Permission to create and install a GitHub App at the enterprise level
- A repository where GitHub Actions can use OIDC (optional CI/CD step later)

## Step 1: Create a GitHub App

This repo authenticates to GitHub using a **GitHub App JWT** plus a short-lived **installation token**. The GitHub App must be installed at the **enterprise level**, not just on an individual organization, so the enterprise Copilot metrics endpoints can see usage across every organization in the enterprise. The Function uses:

- `GITHUB_APP_CLIENT_ID`
- `GITHUB_APP_INSTALLATION_ID`
- `GITHUB_APP_PRIVATE_KEY`
- `GITHUB_ENTERPRISE_SLUG`

### 1.1 Create the app in the GitHub UI

1. Open GitHub.
2. Go to **Settings** -> **Developer settings** -> **GitHub Apps**.
3. Click **New GitHub App**.
4. Fill in:
   - **GitHub App name**: `apim-copilot-gateway-<env>`
   - **Homepage URL**: your repo URL, for example `https://github.com/<your-org>/<your-repo>`
   - **Webhook**: leave disabled unless you need it for something else; this repo does not use webhooks.
5. Under **Enterprise permissions**, grant:
   - **Enterprise Copilot metrics** -> **Read-only**
   - **GitHub Copilot Business** -> **Read-only**
6. Create the app.

### 1.2 Generate the private key

1. On the app page, click **Generate a private key**.
2. GitHub downloads a `.pem` file.
3. Store it somewhere secure outside the repo, for example:

```bash
mkdir -p "$HOME/.config/apim-copilot-gateway"
mv "$HOME/Downloads"/apim-copilot-gateway-*.private-key.pem "$HOME/.config/apim-copilot-gateway/github-app-private-key.pem"
chmod 600 "$HOME/.config/apim-copilot-gateway/github-app-private-key.pem"
```

### 1.3 Record the identifiers

On the GitHub App settings page, note:

- **App ID** (informational; useful for human reference)
- **Client ID** (**this repo uses the Client ID**)

In this repo:

- `githubAppClientId` in `infra/main.bicepparam` = **GitHub App Client ID**
- `githubAppInstallationId` in `infra/main.bicepparam` = **GitHub App installation ID**

### 1.4 Install the app on the enterprise

Install the app from the GitHub Enterprise settings flow: **Settings** -> **Developer settings** -> **GitHub Apps** -> *your app* -> **Install App** -> select the enterprise.

1. On the GitHub App page, click **Install App**.
2. Select your target enterprise.
3. Approve the installation at the enterprise scope.

### 1.5 Find the installation ID

After installation:

1. Go to **Settings** -> **Developer settings** -> **GitHub Apps** -> your app -> **Install App**.
2. Click the enterprise installation.
3. The browser URL contains the numeric installation ID.

Example:

```text
https://github.com/enterprises/<your-enterprise>/settings/installations/12345678
```

In that example, `12345678` is the installation ID.

## Step 2: Prepare Azure Environment

Set shell variables first:

```bash
cd /home/fred/projects/apim-gh

export AZURE_SUBSCRIPTION_ID="<your-subscription-id>"
export RESOURCE_GROUP="rg-copilot-gateway"
export LOCATION="swedencentral"
export ENVIRONMENT_NAME="dev"
```

Login and select the subscription:

```bash
az login
az account set --subscription "$AZURE_SUBSCRIPTION_ID"
az account show --query "{name:name,id:id,tenantId:tenantId}" -o yaml
```

Create the resource group:

```bash
az group create \
  --name "$RESOURCE_GROUP" \
  --location "$LOCATION"
```

Register required resource providers. The prompt list below is necessary, and this repo also needs `Microsoft.Storage` for the Function App storage account:

```bash
for RP in \
  Microsoft.ApiManagement \
  Microsoft.CognitiveServices \
  Microsoft.Cache \
  Microsoft.Web \
  Microsoft.KeyVault \
  Microsoft.OperationalInsights \
  Microsoft.Insights \
  Microsoft.Storage
do
  az provider register --namespace "$RP"
done
```

Wait until they are registered:

```bash
for RP in \
  Microsoft.ApiManagement \
  Microsoft.CognitiveServices \
  Microsoft.Cache \
  Microsoft.Web \
  Microsoft.KeyVault \
  Microsoft.OperationalInsights \
  Microsoft.Insights \
  Microsoft.Storage
do
  az provider show --namespace "$RP" --query "registrationState" -o tsv
done
```

## Step 3: Configure Parameters

`infra/main.bicepparam` is the default parameter file:

```bicep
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
```

### 3.1 What each parameter does

| Parameter | Source | Required | Meaning |
| --- | --- | --- | --- |
| `publisherEmail` | `main.bicepparam` | Yes | APIM publisher email shown in the APIM service. |
| `publisherName` | `main.bicepparam` | Yes | APIM publisher name shown in the APIM service. |
| `githubAppClientId` | `main.bicepparam` | Yes | GitHub App **Client ID** used by the Function to mint the app JWT. |
| `githubAppInstallationId` | `main.bicepparam` | Yes | GitHub App installation ID used to request installation tokens. |
| `githubEnterpriseSlug` | `main.bicepparam` | Yes | GitHub Enterprise slug whose Copilot metrics/billing APIs are queried. |
| `githubAppPrivateKey` | environment variable | Yes | PEM content stored into Key Vault as `github-app-private-key`. |
| `environmentName` | `main.bicepparam` | Yes | Naming seed for every resource (`apim-<env>-<hash>`, `kv-<env>-<hash>`, `func-<env>-<hash>-credit-monitor`, etc.). |
| `apimSku` | `main.bicepparam` | Yes | APIM SKU. Default is `Developer`. |
| `modelName` | `main.bicepparam` | Yes | Azure OpenAI deployment name. Also stored in APIM named value `foundry-deployment-name`. |
| `modelVersion` | `main.bicepparam` | Yes | Azure OpenAI model version. |
| `modelCapacity` | `main.bicepparam` | Yes | Azure OpenAI deployment capacity in thousands of TPM. |
| `copilotMonthlyQuota` | `main.bicepparam` | Yes | Monthly premium request budget used by the timer function to compute remaining credits. |

Parameters defined in `infra/main.bicep` but **not** present in `infra/main.bicepparam`:

| Parameter | Default | Notes |
| --- | --- | --- |
| `location` | resource group location | Inherits from the resource group unless overridden on the CLI. |
| `alertWebhookUrl` | empty string | Optional. If set, the Function posts alert messages when credits are exhausted or below threshold. |
| `tags` | `{ project: 'apim-copilot-gateway', environment: environmentName }` | Applied to all resources. |

### 3.2 Update the parameter file

Edit `infra/main.bicepparam` and replace the placeholders:

```bash
cat > infra/main.bicepparam <<'BICEPPARAM'
using 'main.bicep'

param publisherEmail = '<your-email@example.com>'
param publisherName = '<your-team-or-company-name>'
param githubAppClientId = '<your-github-app-client-id>'
param githubAppInstallationId = '<your-github-app-installation-id>'
param githubEnterpriseSlug = '<your-enterprise-slug>'
param githubAppPrivateKey = readEnvironmentVariable('GITHUB_APP_PRIVATE_KEY', '')
param environmentName = 'dev'
param apimSku = 'Developer'
param modelName = 'gpt-4o'
param modelVersion = '2024-11-20'
param modelCapacity = 30
param copilotMonthlyQuota = 300
BICEPPARAM
```

### 3.3 Export the GitHub App private key securely

The Bicep parameter file does **not** store the private key itself. It reads it from the environment:

```bicep
readEnvironmentVariable('GITHUB_APP_PRIVATE_KEY', '')
```

Export the PEM content into your shell session:

```bash
export GITHUB_APP_PRIVATE_KEY="$(cat "$HOME/.config/apim-copilot-gateway/github-app-private-key.pem")"
```

Sanity-check that the variable is populated without printing the full key:

```bash
python3 - <<'PY'
import os
value = os.environ.get("GITHUB_APP_PRIVATE_KEY", "")
print("Loaded GITHUB_APP_PRIVATE_KEY:", "yes" if value.startswith("-----BEGIN") else "no")
print("Length:", len(value))
PY
```

Optional: pass the alert webhook URL at deploy time without storing it in the parameter file:

```bash
export ALERT_WEBHOOK_URL="<optional-webhook-url>"
```

## Step 4: Deploy Infrastructure (Manual)

This deployment creates:

- Log Analytics workspace + Application Insights
- Key Vault + `github-app-private-key` secret
- Redis (AAD enabled)
- API Management + external Redis cache + named values
- Azure OpenAI account + deployment + APIM RBAC
- Linux Function App + storage + managed identity + app settings
- APIM backends, API, diagnostics, and policy

### 4.1 Validate the template

```bash
az deployment group validate \
  --resource-group "$RESOURCE_GROUP" \
  --template-file infra/main.bicep \
  --parameters infra/main.bicepparam \
  --parameters alertWebhookUrl="${ALERT_WEBHOOK_URL:-}"
```

### 4.2 Run what-if

```bash
az deployment group what-if \
  --resource-group "$RESOURCE_GROUP" \
  --template-file infra/main.bicep \
  --parameters infra/main.bicepparam \
  --parameters alertWebhookUrl="${ALERT_WEBHOOK_URL:-}"
```

### 4.3 Run the deployment

```bash
export DEPLOYMENT_NAME="deploy-$(date +%Y%m%d-%H%M%S)"

az deployment group create \
  --name "$DEPLOYMENT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --template-file infra/main.bicep \
  --parameters infra/main.bicepparam \
  --parameters alertWebhookUrl="${ALERT_WEBHOOK_URL:-}"
```

Expected duration:

- **20-30 minutes** is normal, mostly because **APIM Developer SKU is slow to provision**.

### 4.4 Monitor progress

Check overall provisioning state:

```bash
az deployment group show \
  --name "$DEPLOYMENT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query "properties.provisioningState" \
  -o tsv
```

Inspect deployment operations:

```bash
az deployment operation group list \
  --name "$DEPLOYMENT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  -o table
```

### 4.5 Capture deployment outputs

The names include a deterministic hash (`uniqueString(resourceGroup().id)`), so save the outputs immediately:

```bash
export APIM_NAME="$(az deployment group show --name "$DEPLOYMENT_NAME" --resource-group "$RESOURCE_GROUP" --query "properties.outputs.apimName.value" -o tsv)"
export APIM_GATEWAY_URL="$(az deployment group show --name "$DEPLOYMENT_NAME" --resource-group "$RESOURCE_GROUP" --query "properties.outputs.apimGatewayUrl.value" -o tsv)"
export FUNCTION_APP_NAME="$(az deployment group show --name "$DEPLOYMENT_NAME" --resource-group "$RESOURCE_GROUP" --query "properties.outputs.functionAppName.value" -o tsv)"
export KEY_VAULT_NAME="$(az deployment group show --name "$DEPLOYMENT_NAME" --resource-group "$RESOURCE_GROUP" --query "properties.outputs.keyVaultName.value" -o tsv)"
export OPENAI_ENDPOINT="$(az deployment group show --name "$DEPLOYMENT_NAME" --resource-group "$RESOURCE_GROUP" --query "properties.outputs.openAiEndpoint.value" -o tsv)"
export OPENAI_DEPLOYMENT_NAME="$(az deployment group show --name "$DEPLOYMENT_NAME" --resource-group "$RESOURCE_GROUP" --query "properties.outputs.openAiDeploymentName.value" -o tsv)"
export OPENAI_ACCOUNT_NAME="$(echo "$OPENAI_ENDPOINT" | sed -E 's#https://([^./]+)\..*#\1#')"
export REDIS_HOSTNAME="$(az deployment group show --name "$DEPLOYMENT_NAME" --resource-group "$RESOURCE_GROUP" --query "properties.outputs.redisHostname.value" -o tsv)"
export REDIS_NAME="${REDIS_HOSTNAME%%.*}"

printf '%s\n' \
  "APIM_NAME=$APIM_NAME" \
  "APIM_GATEWAY_URL=$APIM_GATEWAY_URL" \
  "FUNCTION_APP_NAME=$FUNCTION_APP_NAME" \
  "KEY_VAULT_NAME=$KEY_VAULT_NAME" \
  "OPENAI_ENDPOINT=$OPENAI_ENDPOINT" \
  "OPENAI_ACCOUNT_NAME=$OPENAI_ACCOUNT_NAME" \
  "OPENAI_DEPLOYMENT_NAME=$OPENAI_DEPLOYMENT_NAME" \
  "REDIS_NAME=$REDIS_NAME" \
  "REDIS_HOSTNAME=$REDIS_HOSTNAME"
```

### 4.6 Common deployment errors

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `AuthorizationFailed` on role assignments | Missing **User Access Administrator** | Grant yourself User Access Administrator at RG or subscription scope, then redeploy. |
| APIM create hangs for a long time | Normal for Developer SKU | Wait; 20-30 minutes is common. |
| `Deployment model ... not available in region` | Azure OpenAI model/region mismatch | Pick a supported `location`, `modelName`, or `modelVersion`. |
| `NameAlreadyExists` | Resource name collision from a previously used RG/name pattern | Use a new resource group or a different `environmentName`. |
| `MissingSubscriptionRegistration` | Provider not registered | Re-run provider registration from Step 2. |
| Quota or capacity failure on OpenAI | No quota in region | Request quota or deploy to a different region that supports the model. |

## Step 5: Deploy the Azure Function Code

The infrastructure deployment creates the Function App and app settings, but you still need to publish the code from `function/`.

The Function expects these app settings, all wired by `modules/function-app/function-app.bicep`:

- `APPLICATIONINSIGHTS_CONNECTION_STRING`
- `GITHUB_APP_PRIVATE_KEY` (Key Vault reference)
- `GITHUB_APP_CLIENT_ID`
- `GITHUB_APP_INSTALLATION_ID`
- `GITHUB_ENTERPRISE_SLUG`
- `COPILOT_MONTHLY_QUOTA`
- `REDIS_HOSTNAME`
- `REDIS_SSL_PORT`
- `ALERT_WEBHOOK_URL`

### 5.1 Publish with Azure Functions Core Tools

```bash
cd /home/fred/projects/apim-gh/function

python3 -m pip install -r requirements.txt --target ".python_packages/lib/site-packages"

func azure functionapp publish "$FUNCTION_APP_NAME" --python
```

### 5.2 Alternative: zip deploy with Azure CLI

```bash
cd /home/fred/projects/apim-gh/function

python3 -m pip install -r requirements.txt --target ".python_packages/lib/site-packages"
zip -r function-package.zip . -x "function-package.zip" "__pycache__/*" ".pytest_cache/*"

az functionapp deployment source config-zip \
  --resource-group "$RESOURCE_GROUP" \
  --name "$FUNCTION_APP_NAME" \
  --src function-package.zip

rm -f function-package.zip
```

### 5.3 Verify the Function is deployed

CLI:

```bash
az functionapp function list \
  --resource-group "$RESOURCE_GROUP" \
  --name "$FUNCTION_APP_NAME" \
  --query "[].name" \
  -o tsv
```

You should see a function ending with `copilot_credit_monitor`.

Portal:

1. Open **Function App** -> **Functions**.
2. Confirm **copilot_credit_monitor** is present.

## Step 6: Seed Initial Credit State

The timer trigger runs every 5 minutes:

```python
@app.timer_trigger(schedule="0 */5 * * * *", ...)
```

That means APIM may not have any cached credit state immediately after deployment. For immediate testing, run the Function once manually.

### 6.1 Trigger manually from the Azure Portal

1. Open the Function App.
2. Select **Functions** -> **copilot_credit_monitor**.
3. Open **Code + Test**.
4. Click **Test/Run**.

### 6.2 Trigger manually from the CLI

Current Azure CLI does not expose a stable `az functionapp function invoke` command in this environment, so use the admin invoke endpoint instead:

```bash
export FUNCTION_MASTER_KEY="$(az functionapp keys list \
  --resource-group "$RESOURCE_GROUP" \
  --name "$FUNCTION_APP_NAME" \
  --query "masterKey" \
  -o tsv)"

curl -i -X POST \
  "https://${FUNCTION_APP_NAME}.azurewebsites.net/admin/functions/copilot_credit_monitor" \
  -H "x-functions-key: ${FUNCTION_MASTER_KEY}" \
  -H "Content-Type: application/json" \
  -d '{}'
```

### 6.3 Verify Redis was populated

Get the Redis primary key:

```bash
export REDIS_ACCESS_KEY="$(az redis list-keys \
  --resource-group "$RESOURCE_GROUP" \
  --name "$REDIS_NAME" \
  --query "primaryKey" \
  -o tsv)"
```

Check the Redis values written by the Function:

```bash
redis-cli -h "$REDIS_HOSTNAME" -p 6380 --tls -a "$REDIS_ACCESS_KEY" GET copilot:credits:status
redis-cli -h "$REDIS_HOSTNAME" -p 6380 --tls -a "$REDIS_ACCESS_KEY" GET copilot:credits:remaining
redis-cli -h "$REDIS_HOSTNAME" -p 6380 --tls -a "$REDIS_ACCESS_KEY" EXISTS github:installation:token
redis-cli -h "$REDIS_HOSTNAME" -p 6380 --tls -a "$REDIS_ACCESS_KEY" TTL github:installation:token
```

Expected:

- `copilot:credits:status` = `true` or `false`
- `copilot:credits:remaining` = integer
- `github:installation:token` exists with a positive TTL

Important policy wiring from `policies/copilot-gateway.xml`:

- APIM reads Redis keys:
  - `copilot:credits:status`
  - `copilot:credits:remaining`
  - `github:installation:token`
- The APIM policy dereferences the named value:
  - `{{foundry-deployment-name}}`

Named values created by the APIM module:

- `github-app-private-key`
- `github-app-client-id`
- `github-app-installation-id`
- `foundry-deployment-name`

Only `foundry-deployment-name` is currently used directly in the policy file; the Redis keys drive runtime routing and auth.

## Step 7: Test the Gateway

The API path created by `modules/apim/api.bicep` is:

- `/copilot-gateway`

The OpenAPI spec exposes:

- `POST /chat/completions`

### 7.1 Get the gateway URL

```bash
az apim show \
  --name "$APIM_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query "gatewayUrl" \
  -o tsv
```

Build the base URL:

```bash
export BASE_URL="${APIM_GATEWAY_URL%/}/copilot-gateway"
echo "$BASE_URL"
```

### 7.2 Get an APIM subscription key

This API requires a subscription key in header/query parameter `api-key`.

Option A: use the built-in all-access APIM subscription via ARM:

```bash
export APIM_SUBSCRIPTION_KEY="$(az rest \
  --method post \
  --url "https://management.azure.com/subscriptions/${AZURE_SUBSCRIPTION_ID}/resourceGroups/${RESOURCE_GROUP}/providers/Microsoft.ApiManagement/service/${APIM_NAME}/subscriptions/master/listSecrets?api-version=2024-05-01" \
  --query "primaryKey" \
  -o tsv)"
```

If that call returns `404`, use the Azure Portal flow below and create/copy a subscription key there. APIM always has the built-in all-access subscription, but some tenants block or reshape ARM access to subscription secrets.

Option B: Azure Portal:

1. Open **API Management** -> **Subscriptions**.
2. Use the built-in **all-access** subscription, or create a dedicated subscription for testing.
3. Copy the primary key.

### 7.3 Test chat completions

This matches `tests/test-gateway.http`:

```bash
curl -i -X POST "${BASE_URL}/chat/completions" \
  -H "api-key: ${APIM_SUBSCRIPTION_KEY}" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "gpt-4o",
    "messages": [
      {"role": "system", "content": "You are a helpful coding assistant."},
      {"role": "user", "content": "Write a Python function to calculate fibonacci numbers"}
    ],
    "max_tokens": 500,
    "temperature": 0.7,
    "stream": false
  }'
```

### 7.4 Verify response headers

In the response headers, check for:

- `X-Backend-Source`
- `X-Copilot-Credits-Remaining`
- `X-Copilot-Credit-Status` (present only when APIM has detected exhausted credits, silent downgrade, or fallback)

Expected meanings:

- `X-Backend-Source: copilot` -> request went to `https://api.githubcopilot.com`
- `X-Backend-Source: foundry` -> request was rewritten to Azure OpenAI and APIM authenticated with managed identity

### 7.5 Test streaming mode

```bash
curl -N -i -X POST "${BASE_URL}/chat/completions" \
  -H "api-key: ${APIM_SUBSCRIPTION_KEY}" \
  -H "Content-Type: application/json" \
  -H "Accept: text/event-stream" \
  -d '{
    "model": "gpt-4o",
    "messages": [
      {"role": "user", "content": "Explain recursion in one paragraph"}
    ],
    "max_tokens": 200,
    "stream": true
  }'
```

The APIM policy explicitly sets `buffer-response="false"` to support streaming.

### 7.6 Negative test: invalid API key

```bash
curl -i -X POST "${BASE_URL}/chat/completions" \
  -H "api-key: invalid-key" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "gpt-4o",
    "messages": [
      {"role": "user", "content": "test"}
    ]
  }'
```

Expected result: HTTP `401`.

## Step 8: Set Up CI/CD (Optional)

The repo already contains:

- `.github/workflows/deploy-infra.yml`
- `.github/workflows/deploy-function.yml`

Those workflows require:

### GitHub repository secrets

From the workflows:

- `AZURE_CLIENT_ID`
- `AZURE_TENANT_ID`
- `AZURE_SUBSCRIPTION_ID`

### GitHub repository variables

From the workflows:

- `AZURE_RESOURCE_GROUP`
- `FUNCTION_APP_NAME`

### GitHub environment

- `production`

### 8.1 Create an Entra app registration for GitHub Actions OIDC

Set repo metadata:

```bash
export GITHUB_REPO="<owner>/<repo>"
export GITHUB_ENVIRONMENT="production"
```

Create the app registration:

```bash
export OIDC_APP_NAME="GitHub Actions OIDC - apim-gh"

export OIDC_APP_CLIENT_ID="$(az ad app create \
  --display-name "$OIDC_APP_NAME" \
  --query appId \
  -o tsv)"

export OIDC_APP_OBJECT_ID="$(az ad app show \
  --id "$OIDC_APP_CLIENT_ID" \
  --query id \
  -o tsv)"

az ad sp create --id "$OIDC_APP_CLIENT_ID"
```

Create the federated credential for the GitHub environment:

```bash
az ad app federated-credential create \
  --id "$OIDC_APP_OBJECT_ID" \
  --parameters "{
    \"name\": \"github-actions-production\",
    \"issuer\": \"https://token.actions.githubusercontent.com\",
    \"subject\": \"repo:${GITHUB_REPO}:environment:${GITHUB_ENVIRONMENT}\",
    \"description\": \"GitHub Actions production environment for APIM gateway\",
    \"audiences\": [\"api://AzureADTokenExchange\"]
  }"
```

Get the service principal object ID:

```bash
export OIDC_SP_OBJECT_ID="$(az ad sp show \
  --id "$OIDC_APP_CLIENT_ID" \
  --query id \
  -o tsv)"
```

Assign the required roles on the resource group:

```bash
export RESOURCE_GROUP_SCOPE="/subscriptions/${AZURE_SUBSCRIPTION_ID}/resourceGroups/${RESOURCE_GROUP}"

az role assignment create \
  --assignee-object-id "$OIDC_SP_OBJECT_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "Contributor" \
  --scope "$RESOURCE_GROUP_SCOPE"

az role assignment create \
  --assignee-object-id "$OIDC_SP_OBJECT_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "User Access Administrator" \
  --scope "$RESOURCE_GROUP_SCOPE"
```

### 8.2 Set GitHub repository secrets

Authenticate `gh` if needed:

```bash
gh auth login
```

Set secrets:

```bash
gh secret set AZURE_CLIENT_ID --repo "$GITHUB_REPO" --body "$OIDC_APP_CLIENT_ID"
gh secret set AZURE_TENANT_ID --repo "$GITHUB_REPO" --body "$(az account show --query tenantId -o tsv)"
gh secret set AZURE_SUBSCRIPTION_ID --repo "$GITHUB_REPO" --body "$AZURE_SUBSCRIPTION_ID"
```

Set variables:

```bash
gh variable set AZURE_RESOURCE_GROUP --repo "$GITHUB_REPO" --body "$RESOURCE_GROUP"
gh variable set FUNCTION_APP_NAME --repo "$GITHUB_REPO" --body "$FUNCTION_APP_NAME"
```

### 8.3 Create the `production` environment

Create the environment object:

```bash
gh api \
  --method PUT \
  -H "Accept: application/vnd.github+json" \
  "repos/${GITHUB_REPO}/environments/production"
```

Then add required reviewers in the GitHub UI:

1. Go to **Repo Settings** -> **Environments** -> **production**.
2. Add the required reviewers for your release process.
3. Save the environment.

Why this matters:

- `deploy-infra.yml` uses `environment: production`
- `deploy-function.yml` uses `environment: production`

Without that environment, the workflows will not match your intended approval flow.

## Step 9: Configure IDE (Optional)

This is for test/dev use only.

> **Warning:** routing GitHub Copilot through a custom gateway using the debug override setting is unsupported and may break without notice. Do not treat this as a supported production client configuration.

For VS Code, open **Preferences: Open Settings (JSON)** and add:

```json
{
  "github.copilot.advanced.debug.overrideProxyUrl": "https://<your-apim-name>.azure-api.net/copilot-gateway"
}
```

Notes:

- Use the APIM gateway hostname from Step 4.
- Keep the `/copilot-gateway` suffix.
- This setting is for experimentation only.
- If it causes Copilot errors, remove it and restart VS Code.

## Troubleshooting

### APIM returns 401

Check:

- The request includes `api-key`
- The key is valid
- You are calling `https://<apim>.azure-api.net/copilot-gateway/chat/completions`

Also verify the APIM subscription in the portal:

- **API Management** -> **Subscriptions**

### APIM returns 500

Check APIM diagnostics:

- **API Management** -> **APIs** -> **Copilot AI Gateway** -> **Diagnostics**
- **Application Insights** -> Logs
- **Log Analytics workspace** -> Logs

Useful queries:

```kusto
ApiManagementGatewayLogs
| where TimeGenerated > ago(1h)
| order by TimeGenerated desc
```

```kusto
traces
| where timestamp > ago(1h)
| order by timestamp desc
```

### Function not writing to Redis

Check:

- Function logs in **Monitor**
- `REDIS_HOSTNAME` / `REDIS_SSL_PORT`
- The Function managed identity exists
- RBAC assignment **Redis Cache Contributor** exists on the Redis resource

Verify app settings:

```bash
az functionapp config appsettings list \
  --resource-group "$RESOURCE_GROUP" \
  --name "$FUNCTION_APP_NAME" \
  --query "[?name=='REDIS_HOSTNAME' || name=='REDIS_SSL_PORT' || name=='GITHUB_ENTERPRISE_SLUG' || name=='COPILOT_MONTHLY_QUOTA']"
```

### Azure OpenAI returns 403

Check:

- APIM managed identity role assignment on the Azure OpenAI account
- Role is **Cognitive Services OpenAI User**
- The policy is sending the request to the correct backend

Verify role assignments:

```bash
az role assignment list \
  --scope "$(az cognitiveservices account show --name "$OPENAI_ACCOUNT_NAME" --resource-group "$RESOURCE_GROUP" --query id -o tsv)" \
  --query "[].{role:roleDefinitionName,principalId:principalId}" \
  -o table
```

### Deployment fails on APIM

This is usually one of:

- APIM Developer SKU taking a long time
- Name conflict
- Region/provider registration issue

Do not cancel too early; 20-30 minutes is normal.

### Redis auth fails

Check:

- Redis property `aad-enabled` is `true`
- The Function identity has **Redis Cache Contributor**
- For manual `redis-cli` checks, use the primary access key and `--tls`

### GitHub App token errors

Check:

- PEM file is valid and complete
- `githubAppClientId` is the **Client ID**, not the App ID
- `githubAppInstallationId` is the installation ID of the enterprise install
- The app is installed on the target enterprise
- The enterprise permissions are:
  - `Enterprise Copilot metrics` = read
  - `GitHub Copilot Business` = read

### Key Vault reference problems

The Function reads `GITHUB_APP_PRIVATE_KEY` from Key Vault via:

- Key Vault secret name: `github-app-private-key`
- App setting value: `@Microsoft.KeyVault(SecretUri=https://<kv>.vault.azure.net/secrets/github-app-private-key)`

If the secret fails to resolve:

- Check the secret exists
- Check the Function managed identity has **Key Vault Secrets User**
- Restart the Function App after fixing RBAC

## Cleanup

Delete the resource group:

```bash
az group delete --name "$RESOURCE_GROUP" --yes --no-wait
```

Delete the GitHub App if you no longer need it:

1. GitHub -> **Settings** -> **Developer settings** -> **GitHub Apps**
2. Open the app
3. Uninstall it from the enterprise
4. Delete the app

## Appendix: What the repo deploys and configures

### Resource naming

Names are based on:

- `environmentName`
- `uniqueString(resourceGroup().id)`

Examples:

- `apim-<environment>-<hash>`
- `kv-<environment>-<hash>`
- `redis-<environment>-<hash>`
- `aoai-<environment>-<hash>`
- `func-<environment>-<hash>-credit-monitor`

### APIM runtime behavior

From `policies/copilot-gateway.xml`:

- If `copilot:credits:status == true`, APIM routes to GitHub Copilot
- If `copilot:credits:status == false`, APIM routes to Azure OpenAI
- If Copilot returns `429`, APIM retries once against Azure OpenAI and caches credits as exhausted
- If the Copilot response silently downgrades to a default model, APIM also caches credits as exhausted
- APIM always emits:
  - `X-Backend-Source`
  - `X-Copilot-Credits-Remaining`
- APIM may emit:
  - `X-Copilot-Credit-Status`

### Function responsibilities

From `function/function_app.py`, the timer-triggered Function:

1. Reads the GitHub App private key from Key Vault via app setting
2. Mints a GitHub App JWT
3. Exchanges it for an installation token
4. Calls `GET /enterprises/{slug}/copilot/billing` and `GET /enterprises/{slug}/copilot/metrics/reports/enterprise-1-day`
5. Sums premium request usage for the current billing cycle
6. Calculates `remaining_credits = monthly_quota - used_premium`
7. Writes status into Redis
8. Optionally posts an alert webhook when below threshold or exhausted
