# Architecture Decision Record: APIM AI Gateway for GitHub Copilot

## Status: Accepted

## Context
Enterprise needs to manage GitHub Copilot premium request consumption and automatically fail over to BYOK models in Azure AI Foundry when credits are exhausted.

## Decision
Use Azure API Management as a centralized AI Gateway with:
- Credit-based routing (Copilot → Foundry switchover)
- Azure Function for credit monitoring via GitHub App JWT auth
- Redis cache for routing state
- Managed Identity everywhere (except GitHub API which uses GitHub App JWT)

## Architecture Diagram
```mermaid
flowchart LR
    Dev[Developer IDE / Client] --> APIM[Azure API Management<br/>Copilot Gateway API]
    APIM -->|Credits available| Copilot[GitHub Copilot Chat Completions API]
    APIM -->|Credits exhausted or fallback| Foundry[Azure AI Foundry / Azure OpenAI BYOK Deployment]

    APIM <-->|cache lookup/store| Redis[(Azure Cache for Redis<br/>Routing state + installation token)]
    APIM -->|Managed Identity| KV[Azure Key Vault]
    APIM -->|Telemetry| AppInsights[Application Insights / Log Analytics]

    Func[Azure Function<br/>Credit Monitor - every 5 min] -->|GitHub App JWT| GitHubApp[GitHub App]
    GitHubApp -->|Installation token| GitHubAPI[GitHub Copilot Billing + Metrics APIs]
    Func -->|Read private key via Managed Identity| KV
    Func -->|Write credit status| Redis
    Func -->|Telemetry + alerts| AppInsights

    Actions[GitHub Actions CI/CD<br/>OIDC federation] --> Azure[Azure Resource Manager]
    Azure --> APIM
    Azure --> Func
    Azure --> Redis
    Azure --> KV
    Azure --> Foundry
```

## Key Design Decisions

1. **Proactive credit monitoring**: GitHub Copilot silently downgrades to the default model when credits run out (no 429). We poll the Copilot Usage Metrics API every 5 minutes and cache the credit status.

2. **Three-signal approach**: Proactive polling (primary), silent downgrade detection in APIM outbound (secondary), reactive 429 retry (safety net).

3. **GitHub App JWT auth**: Eliminates PAT dependency. Private key stored in Key Vault, accessed via MI. Installation tokens auto-refresh (1hr TTL).

4. **Managed Identity first**: All Azure service-to-service auth uses MI. Only GitHub API requires non-MI auth (GitHub App JWT).

5. **APIOps declarative-first**: All infrastructure defined in Bicep modules following Azure-Samples/AI-Gateway patterns. Policy XML loaded via loadTextContent().

6. **SSE streaming support**: buffer-response="false" in APIM forward-request to support Copilot's SSE streaming.

## Components

| Component | Purpose |
| --- | --- |
| Developer IDE / client | Sends OpenAI-compatible `/chat/completions` requests to the gateway. |
| Azure API Management | Central AI gateway, validates subscription key access, applies routing policy, emits LLM token metrics, and adds diagnostic headers. |
| Copilot backend | Primary backend while premium credits remain available. |
| Azure AI Foundry / Azure OpenAI deployment | BYOK fallback backend when Copilot credits are exhausted or a reactive retry is needed. |
| Azure Function credit monitor | Polls GitHub billing and metrics APIs every 5 minutes, calculates remaining credits, and updates routing state. |
| GitHub App | Provides JWT-based app authentication and short-lived installation tokens for GitHub API access. |
| Azure Cache for Redis | Stores `copilot:credits:status`, remaining credits, and the cached GitHub installation token for APIM lookups. |
| Azure Key Vault | Stores the GitHub App private key and serves secrets over RBAC + Managed Identity. |
| Managed Identities | Authenticate APIM to Azure OpenAI and Key Vault, and authenticate the Function to Key Vault and Redis. |
| Application Insights / Log Analytics | Collect request telemetry, token metrics, and Function diagnostics for monitoring and troubleshooting. |
| GitHub Actions with OIDC | Deploys infrastructure and function code without long-lived Azure credentials. |

## Security
- No API keys in code or config (Key Vault + MI)
- disableLocalAuth: true on Azure OpenAI (MI-only)
- RBAC-based Key Vault access
- OIDC federated credentials for CI/CD

## Consequences
- 5-minute credit monitoring lag (acceptable for PoC)
- APIM Developer SKU limits (1 scale unit, no SLA)
- GitHub App debug endpoint override is unsupported (risk of breaking)
