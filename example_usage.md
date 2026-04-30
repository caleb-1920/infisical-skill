# Example Usage: Before and After

These examples show the concrete difference between storing API keys in agent context (the common bad pattern) versus fetching them at runtime from Infisical (the correct pattern).

---

## Example 1: OpenAI API Key

### BEFORE — API key baked into environment/context (bad)

```python
# .env file (checked in, leaked in logs, visible in context window)
OPENAI_API_KEY=sk-proj-AbCdEfGhIjKlMnOpQrStUvWxYz...

# agent startup loads it
import os
OPENAI_API_KEY = os.environ["OPENAI_API_KEY"]  # now in memory for the whole session

# system prompt may include:
# "Your OpenAI key is sk-proj-AbCdEf..."
# → visible to prompt injection attacks
# → copied to every subagent
# → appears in conversation logs

def generate_caption(topic: str) -> str:
    import openai
    client = openai.OpenAI(api_key=OPENAI_API_KEY)  # global variable persists
    return client.chat.completions.create(
        model="gpt-4o",
        messages=[{"role": "user", "content": f"Write a caption about {topic}"}],
    ).choices[0].message.content
```

### AFTER — runtime fetch from Infisical (good)

```python
# .env file only holds Infisical access config — no secret payload
INFISICAL_TOKEN=st.v3.serviceToken.xxxxxxxx
INFISICAL_PROJECT_ID=abc123def456

# agent startup
import os
from fetch_secret import fetch_secret

_token = os.environ["INFISICAL_TOKEN"]
_project_id = os.environ["INFISICAL_PROJECT_ID"]
# Note: sk-proj-... never appears in this process at startup

def generate_caption(topic: str) -> str:
    import openai

    # Fetch immediately before use — key never stored in a long-lived variable
    openai_key = fetch_secret("OPENAI_API_KEY", _token, _project_id)

    client = openai.OpenAI(api_key=openai_key)
    result = client.chat.completions.create(
        model="gpt-4o",
        messages=[{"role": "user", "content": f"Write a caption about {topic}"}],
    ).choices[0].message.content

    # openai_key goes out of scope here
    return result
```

**What changed:**
- The actual `sk-proj-...` value is never present at agent startup
- It does not appear in logs, memory, or context
- If this agent spawns subagents, they do not inherit the key
- Rotating the key in Infisical takes effect on the next call with no code changes

---

## Example 2: Stripe Payment Charge

### BEFORE — key in env var, passed through tool chain (bad)

```bash
# Loaded in agent environment at boot
export STRIPE_SECRET_KEY="sk_live_51AbCdEfGhIjKlMnOp..."

# Shell script called by agent
charge_customer() {
    local amount=$1
    local customer=$2

    # Key is already in the environment — any subprocess can read it
    curl -X POST https://api.stripe.com/v1/charges \
        -u "$STRIPE_SECRET_KEY:" \
        -d "amount=$amount" \
        -d "customer=$customer" \
        -d "currency=usd"
}

# Problem: STRIPE_SECRET_KEY is in `env`, in process table, in shell history
# Any agent tool that lists env vars or reads /proc/*/environ leaks it
```

### AFTER — fetched at call time, unset immediately (good)

```bash
#!/usr/bin/env bash
# Assumes INFISICAL_TOKEN and INFISICAL_PROJECT_ID are set
# Assumes fetch_secret.sh is in PATH or same directory

charge_customer() {
    local amount=$1
    local customer=$2

    # Fetch right before the call — not at script load time
    local stripe_key
    stripe_key=$(./fetch_secret.sh STRIPE_SECRET_KEY)

    curl -X POST https://api.stripe.com/v1/charges \
        -u "${stripe_key}:" \
        -d "amount=${amount}" \
        -d "customer=${customer}" \
        -d "currency=usd"

    # local variable goes out of scope when function returns
    # STRIPE_SECRET_KEY is never in the global environment
}

charge_customer 5000 cus_ABC123
```

**What changed:**
- `STRIPE_SECRET_KEY` is not in the process environment — it cannot be leaked by env listing tools
- The value exists only for the duration of the `charge_customer` function call
- The Infisical token in env is scoped read-only — if leaked, it cannot charge cards

---

## Example 3: Multi-Agent Shared SendGrid Key

### BEFORE — key duplicated across all agents (bad)

```
# agent A's .env
SENDGRID_API_KEY=SG.AbCdEf...

# agent B's .env
SENDGRID_API_KEY=SG.AbCdEf...   ← same value, copy-pasted

# agent C's .env
SENDGRID_API_KEY=SG.AbCdEf...   ← same value again

# When the key rotates:
# → Update 3 .env files manually
# → Restart 3 agents
# → Risk one agent running with the old (now invalid) key
# → No audit log of which agents used the key when
```

### AFTER — all agents fetch from shared Infisical project (good)

```python
# Each agent's .env — identical, no actual secret
INFISICAL_TOKEN=st.v3.serviceToken.agent-read-only-token
INFISICAL_PROJECT_ID=shared-project-id

# agent_a.py
from fetch_secret import fetch_secret
import os

def send_notification(to_email: str, subject: str, body: str):
    sg_key = fetch_secret("SENDGRID_API_KEY", os.environ["INFISICAL_TOKEN"], os.environ["INFISICAL_PROJECT_ID"])
    # ... send email using sg_key

# agent_b.py — identical pattern, same project
def send_receipt(to_email: str, order_id: str):
    sg_key = fetch_secret("SENDGRID_API_KEY", os.environ["INFISICAL_TOKEN"], os.environ["INFISICAL_PROJECT_ID"])
    # ... send receipt using sg_key

# agent_c.py — identical pattern
def send_weekly_report(recipients: list):
    sg_key = fetch_secret("SENDGRID_API_KEY", os.environ["INFISICAL_TOKEN"], os.environ["INFISICAL_PROJECT_ID"])
    # ... send report using sg_key

# When the SendGrid key rotates:
# → Update ONE value in Infisical dashboard
# → All three agents automatically use the new value on next call
# → No restarts, no .env edits, no coordination
# → Infisical audit log shows exactly which agent fetched the key and when
```

**What changed:**
- One rotation point for all agents
- Full audit trail in Infisical (which service token fetched which secret at what time)
- Each agent's .env is identical and contains no secret payload — safe to commit

---

## Copy-Paste Bootstrap

```python
# Drop this at the top of any agent that needs external API keys
import os
from fetch_secret import fetch_secret

_INFISICAL_TOKEN = os.environ["INFISICAL_TOKEN"]
_INFISICAL_PROJECT_ID = os.environ["INFISICAL_PROJECT_ID"]

def get_secret(name: str, environment: str = "prod") -> str:
    """Convenience wrapper — fetch a secret from the org vault."""
    return fetch_secret(name, _INFISICAL_TOKEN, _INFISICAL_PROJECT_ID, environment)

# Then anywhere in the agent:
# api_key = get_secret("OPENAI_API_KEY")
# db_url  = get_secret("DATABASE_URL")
# token   = get_secret("STRIPE_SECRET_KEY", environment="staging")
```
