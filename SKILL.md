# SKILL: infisical-secret-fetch

## What This Skill Does

This skill fetches API keys and secrets from Infisical at runtime, immediately before the tool call that needs them. The secret value is used once and discarded — it is never stored in agent context, memory files, or logs.

## When to Use It

Use this skill any time you need an API key to make a tool call:

- Calling an external API (OpenAI, Stripe, SendGrid, Twilio, etc.)
- Authenticating to a database or storage service
- Making a signed HTTP request
- Passing credentials to a subprocess or shell command

Do NOT store the fetched value in a variable that persists beyond the immediate tool call. Do NOT include secret values in your response text, memory, or task notes.

## Prerequisites

Two environment variables must be set in the agent's environment. These are the only credentials needed in context:

```
INFISICAL_TOKEN       — Infisical service token (st.xxx), read-only, rotatable
INFISICAL_PROJECT_ID  — Infisical project ID (found in Project Settings)
```

These variables carry no secret payload. If they are leaked, they can be revoked in Infisical instantly without affecting any other credential.

## Usage Pattern

### Python agents

```python
import os
from fetch_secret import fetch_secret

# Resolve config once at the top of the task
_token = os.environ["INFISICAL_TOKEN"]
_project_id = os.environ["INFISICAL_PROJECT_ID"]

def call_stripe_api(amount_cents: int, customer_id: str):
    # Fetch immediately before use
    stripe_key = fetch_secret("STRIPE_SECRET_KEY", _token, _project_id)

    # Use immediately
    response = requests.post(
        "https://api.stripe.com/v1/charges",
        headers={"Authorization": f"Bearer {stripe_key}"},
        data={"amount": amount_cents, "customer": customer_id, "currency": "usd"},
    )

    # stripe_key goes out of scope here — not stored anywhere
    return response.json()
```

### Bash agents

```bash
export INFISICAL_TOKEN="$INFISICAL_TOKEN"
export INFISICAL_PROJECT_ID="$INFISICAL_PROJECT_ID"

# Fetch immediately before use
SECRET=$(./fetch_secret.sh SENDGRID_API_KEY)

# Use immediately
curl -X POST https://api.sendgrid.com/v3/mail/send \
  -H "Authorization: Bearer $SECRET" \
  -H "Content-Type: application/json" \
  -d '{"to":[{"email":"user@example.com"}],"subject":"Hello"}'

# Unset after use
unset SECRET
```

## Concrete Examples

### Example 1: Fetching an API key for a one-time tool call

Scenario: Agent needs to call the OpenAI API to generate a summary.

```python
def summarize_text(text: str) -> str:
    openai_key = fetch_secret("OPENAI_API_KEY", token, project_id)

    import openai
    client = openai.OpenAI(api_key=openai_key)
    result = client.chat.completions.create(
        model="gpt-4o-mini",
        messages=[{"role": "user", "content": f"Summarize: {text}"}],
    )
    return result.choices[0].message.content
    # openai_key is not referenced again
```

### Example 2: Rotating a secret mid-session

Scenario: The agent's long-running session detects a 401 response, indicating the key was rotated. Re-fetch to get the new value — no restart required.

```python
def call_with_retry(endpoint: str, payload: dict) -> dict:
    for attempt in range(2):
        api_key = fetch_secret("SERVICE_API_KEY", token, project_id)
        response = requests.post(endpoint, headers={"Authorization": f"Bearer {api_key}"}, json=payload)

        if response.status_code == 401 and attempt == 0:
            # Key was likely rotated — re-fetch on next iteration
            continue

        response.raise_for_status()
        return response.json()

    raise RuntimeError("Authentication failed after retry.")
```

### Example 3: Multi-agent shared secrets

Scenario: Several agents (data, content, outreach) all need the same Stripe key. Each fetches it independently at runtime — no need to pass secrets between agents via bus messages or memory.

```
Agent A (data)     → fetch_secret("STRIPE_SECRET_KEY") → uses, discards
Agent B (content)  → fetch_secret("STRIPE_SECRET_KEY") → uses, discards
Agent C (outreach) → fetch_secret("STRIPE_SECRET_KEY") → uses, discards
```

All three read from the same Infisical project. When the key rotates, all agents automatically get the new value on their next fetch — no coordination or redeployment needed.

## Self-Hosted Option

If your org runs a self-hosted Infisical instance, pass the `base_url` parameter:

```python
fetch_secret("MY_SECRET", token, project_id, base_url="https://infisical.mycompany.com")
```

```bash
INFISICAL_BASE_URL="https://infisical.mycompany.com" ./fetch_secret.sh MY_SECRET
```

## Error Handling

The functions raise (Python) or exit non-zero (bash) with clear messages on:

- `401` — token invalid or expired
- `403` — token lacks permission for this secret or environment
- `404` — secret name not found (check exact casing)
- Network failure — Infisical unreachable

Do not catch these errors silently. Surface them so the agent can report a clear failure rather than proceeding with a missing or wrong key.
