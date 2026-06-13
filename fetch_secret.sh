#!/usr/bin/env bash
# fetch_secret.sh — Infisical runtime secret fetching for shell-based agents.
#
# Fetches a single secret from Infisical at runtime via curl.
# Prints the secret value to stdout. Exits non-zero on any failure.
#
# USAGE:
#   ./fetch_secret.sh SECRET_NAME [TOKEN] [PROJECT_ID] [ENVIRONMENT] [BASE_URL]
#
# ARGUMENTS (positional, all optional if env vars are set):
#   SECRET_NAME   The exact key name (e.g. "OPENAI_API_KEY")
#   TOKEN         Infisical service token (overrides $INFISICAL_TOKEN)
#   PROJECT_ID    Infisical project ID (overrides $INFISICAL_PROJECT_ID)
#   ENVIRONMENT   Environment slug, default: "prod" (overrides $INFISICAL_ENVIRONMENT)
#   BASE_URL      Override for self-hosted Infisical (overrides $INFISICAL_BASE_URL)
#
# ENV VARS:
#   INFISICAL_TOKEN       Required service token
#   INFISICAL_PROJECT_ID  Required project ID
#   INFISICAL_ENVIRONMENT Optional, defaults to "prod"
#   INFISICAL_BASE_URL    Optional, defaults to "https://app.infisical.com"
#
# EXAMPLES:
#   # Using env vars
#   export INFISICAL_TOKEN="st.xxx"
#   export INFISICAL_PROJECT_ID="abc123"
#   SECRET=$(./fetch_secret.sh OPENAI_API_KEY)
#   curl -H "Authorization: Bearer $SECRET" https://api.openai.com/v1/models
#   unset SECRET
#
#   # Inline args (useful in CI)
#   SECRET=$(./fetch_secret.sh STRIPE_SECRET_KEY "$TOKEN" "$PROJECT_ID" staging)

set -euo pipefail

# ---------- argument resolution ----------

SECRET_NAME="${1:-}"
TOKEN="${2:-${INFISICAL_TOKEN:-}}"
PROJECT_ID="${3:-${INFISICAL_PROJECT_ID:-}}"
ENVIRONMENT="${4:-${INFISICAL_ENVIRONMENT:-prod}}"
BASE_URL="${5:-${INFISICAL_BASE_URL:-https://app.infisical.com}}"

# ---------- validation ----------

if [[ -z "$SECRET_NAME" ]]; then
    echo "ERROR: SECRET_NAME is required as the first argument." >&2
    echo "Usage: $0 SECRET_NAME [TOKEN] [PROJECT_ID] [ENVIRONMENT] [BASE_URL]" >&2
    exit 1
fi

if [[ -z "$TOKEN" ]]; then
    echo "ERROR: Infisical token is required." >&2
    echo "Set INFISICAL_TOKEN env var or pass it as the second argument." >&2
    exit 1
fi

if [[ -z "$PROJECT_ID" ]]; then
    echo "ERROR: Infisical project ID is required." >&2
    echo "Set INFISICAL_PROJECT_ID env var or pass it as the third argument." >&2
    exit 1
fi

# Check for curl
if ! command -v curl &>/dev/null; then
    echo "ERROR: curl is required but not found in PATH." >&2
    exit 1
fi

# Check for jq (used to parse JSON response)
if ! command -v jq &>/dev/null; then
    echo "ERROR: jq is required but not found in PATH." >&2
    echo "Install: brew install jq  OR  apt-get install jq" >&2
    exit 1
fi

# ---------- API call ----------

URL="${BASE_URL%/}/api/v3/secrets/raw/${SECRET_NAME}"

HTTP_RESPONSE=$(curl \
    --silent \
    --write-out "\n%{http_code}" \
    --max-time 10 \
    --request GET \
    --header "Authorization: Bearer ${TOKEN}" \
    --header "Content-Type: application/json" \
    --get \
    --data-urlencode "workspaceId=${PROJECT_ID}" \
    --data-urlencode "environment=${ENVIRONMENT}" \
    --data-urlencode "type=shared" \
    "${URL}" \
) || {
    echo "ERROR: curl failed to reach Infisical at ${BASE_URL}." >&2
    echo "Check network connectivity or BASE_URL setting." >&2
    exit 1
}

# Split body and status code (last line is the HTTP code).
# Use `sed '$d'` (delete last line) rather than GNU-only `head -n -1`,
# which is unavailable on macOS/BSD and aborts the script under `set -e`.
HTTP_BODY=$(printf '%s' "$HTTP_RESPONSE" | sed '$d')
HTTP_CODE=$(printf '%s' "$HTTP_RESPONSE" | tail -n 1)

# ---------- error handling ----------

case "$HTTP_CODE" in
    200)
        # Success — extract value
        ;;
    401)
        echo "ERROR: Infisical authentication failed for secret '${SECRET_NAME}'." >&2
        echo "Check that INFISICAL_TOKEN is valid and not expired." >&2
        exit 1
        ;;
    403)
        echo "ERROR: Token does not have permission to read '${SECRET_NAME}'" >&2
        echo "in environment '${ENVIRONMENT}'. Check token scopes in Infisical." >&2
        exit 1
        ;;
    404)
        echo "ERROR: Secret '${SECRET_NAME}' not found in project '${PROJECT_ID}'" >&2
        echo "environment '${ENVIRONMENT}'. Verify the name matches exactly (case-sensitive)." >&2
        exit 1
        ;;
    000)
        echo "ERROR: No response from Infisical (connection timeout or refused)." >&2
        echo "URL attempted: ${URL}" >&2
        exit 1
        ;;
    *)
        echo "ERROR: Infisical returned unexpected HTTP ${HTTP_CODE} for '${SECRET_NAME}'." >&2
        echo "Response: $(printf '%s' "$HTTP_BODY" | head -c 200)" >&2
        exit 1
        ;;
esac

# ---------- parse and output ----------

SECRET_VALUE=$(printf '%s' "$HTTP_BODY" | jq -r '.secret.secretValue // empty' 2>/dev/null)

if [[ -z "$SECRET_VALUE" ]]; then
    echo "ERROR: Could not extract secretValue from Infisical response for '${SECRET_NAME}'." >&2
    echo "Raw response: $(printf '%s' "$HTTP_BODY" | head -c 300)" >&2
    exit 1
fi

# Print to stdout (caller captures with $(...))
printf '%s' "$SECRET_VALUE"
