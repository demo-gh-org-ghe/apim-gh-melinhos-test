# APIM AI Gateway — GitHub Copilot Credit-Based Switchover PoC

Azure API Management as an AI Gateway that routes developer requests through GitHub Copilot
while premium credits are available, automatically switching to BYOK models deployed in
Azure AI Foundry when credits are exhausted. The credit monitor uses GitHub Enterprise
metrics so routing decisions reflect usage across every organization in the enterprise.

## Architecture

```
Developer IDE → APIM AI Gateway → [Credits OK?] → GitHub Copilot
                                  [Credits Out?] → Azure AI Foundry (BYOK)
```

## Components

| Component | Technology | Purpose |
|-----------|-----------|---------|
| AI Gateway | Azure API Management (Developer SKU) | Central proxy with credit-based routing |
| Fallback Backend | Azure OpenAI (via AI Foundry) | BYOK model when Copilot credits exhausted |
| Credit Monitor | Azure Function (Python) | Polls GitHub Enterprise Copilot Metrics API |
| Routing State | Azure Cache for Redis | Stores credit status for APIM policy |
| Observability | App Insights + Log Analytics | Token metrics, request logging |
| Secrets | Azure Key Vault | GitHub App private key (MI-accessed) |

## Auth Strategy

All authentication uses **Managed Identity** except GitHub API access (which uses GitHub App JWT):

- APIM → Azure OpenAI: Managed Identity (Cognitive Services OpenAI User)
- APIM → Key Vault: Managed Identity (Key Vault Secrets User)
- Function → Redis: Entra ID auth (Redis Cache Contributor)
- Function → GitHub: GitHub App JWT (enterprise-installed app; private key from Key Vault via MI)
- GitHub Actions → Azure: OIDC federated credential

## Prerequisites

1. Azure subscription with Contributor + User Access Administrator
2. GitHub App with `Enterprise Copilot metrics` (read) permission
3. Azure CLI and Bicep CLI installed
4. GitHub CLI (`gh`) for OIDC setup

## Deployment

```bash
# Login to Azure
az login

# Deploy infrastructure
az deployment group create \
  --resource-group rg-copilot-gateway \
  --template-file infra/main.bicep \
  --parameters infra/main.bicepparam

# Deploy Function code
cd function && func azure functionapp publish <function-app-name>
```

For detailed step-by-step instructions, see [docs/deploy-guide.md](docs/deploy-guide.md).

## Project Structure

```
├── infra/              # Main Bicep deployment
├── modules/            # Shared Bicep modules
├── policies/           # APIM policy XML
├── specs/              # OpenAPI specifications
├── function/           # Azure Function (Python)
├── .github/workflows/  # CI/CD pipelines
├── tests/              # Integration tests
└── docs/               # Architecture docs
```

## License

MIT
