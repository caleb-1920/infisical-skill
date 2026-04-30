"""
fetch_secret.py — Infisical runtime secret fetching for AI agents.

Fetches a secret from Infisical at runtime. The secret value is used
in the tool call and never stored in agent context or logs.

Usage:
    from fetch_secret import fetch_secret
    import os

    token = os.environ["INFISICAL_TOKEN"]
    project_id = os.environ["INFISICAL_PROJECT_ID"]

    api_key = fetch_secret("OPENAI_API_KEY", token, project_id)
    # use api_key immediately, do not store it
"""

import requests


INFISICAL_BASE_URL = "https://app.infisical.com"


def fetch_secret(
    secret_name: str,
    token: str,
    project_id: str,
    environment: str = "prod",
    base_url: str = INFISICAL_BASE_URL,
) -> str:
    """Fetch a secret from Infisical at runtime. Secret never stored in context.

    Args:
        secret_name:  The exact key name as stored in Infisical (e.g. "OPENAI_API_KEY").
        token:        Infisical service token (st.xxx). Grants read access to the project.
        project_id:   Infisical project ID (found in Project Settings).
        environment:  Infisical environment slug. Defaults to "prod".
        base_url:     Override for self-hosted Infisical instances.
                      E.g. "https://infisical.mycompany.com"

    Returns:
        The secret value as a plain string.

    Raises:
        ValueError:   If the secret is not found or the token lacks permission.
        RuntimeError: On unexpected API errors or network failures.

    Example:
        >>> token = os.environ["INFISICAL_TOKEN"]
        >>> project_id = os.environ["INFISICAL_PROJECT_ID"]
        >>> api_key = fetch_secret("STRIPE_SECRET_KEY", token, project_id)
    """
    url = f"{base_url.rstrip('/')}/api/v3/secrets/raw/{secret_name}"

    headers = {
        "Authorization": f"Bearer {token}",
        "Content-Type": "application/json",
    }

    params = {
        "workspaceId": project_id,
        "environment": environment,
        "type": "shared",
    }

    try:
        response = requests.get(url, headers=headers, params=params, timeout=10)
    except requests.exceptions.ConnectionError as exc:
        raise RuntimeError(
            f"Could not reach Infisical at {base_url}. "
            "Check your network connection or base_url setting."
        ) from exc
    except requests.exceptions.Timeout as exc:
        raise RuntimeError(
            f"Infisical request timed out after 10 seconds (secret: {secret_name})."
        ) from exc

    if response.status_code == 401:
        raise ValueError(
            f"Infisical authentication failed for secret '{secret_name}'. "
            "Check that INFISICAL_TOKEN is valid and not expired."
        )

    if response.status_code == 403:
        raise ValueError(
            f"Infisical token does not have permission to read '{secret_name}' "
            f"in environment '{environment}'. Check token scopes."
        )

    if response.status_code == 404:
        raise ValueError(
            f"Secret '{secret_name}' not found in project '{project_id}' "
            f"environment '{environment}'. "
            "Verify the secret name matches exactly (case-sensitive)."
        )

    if not response.ok:
        raise RuntimeError(
            f"Infisical returned unexpected status {response.status_code} "
            f"for secret '{secret_name}': {response.text[:200]}"
        )

    try:
        data = response.json()
    except ValueError as exc:
        raise RuntimeError(
            f"Infisical returned non-JSON response for secret '{secret_name}'."
        ) from exc

    secret = data.get("secret")
    if not secret:
        raise RuntimeError(
            f"Infisical response for '{secret_name}' did not contain a secret object. "
            f"Response keys: {list(data.keys())}"
        )

    value = secret.get("secretValue")
    if value is None:
        raise RuntimeError(
            f"Infisical secret '{secret_name}' exists but has no value."
        )

    return value


def fetch_secrets(
    secret_names: list,
    token: str,
    project_id: str,
    environment: str = "prod",
    base_url: str = INFISICAL_BASE_URL,
) -> dict:
    """Fetch multiple secrets in one call. Returns a dict of {name: value}.

    Fetches each secret individually. Raises on the first failure.
    Use this when a tool call needs several keys (e.g. OAuth client_id + client_secret).

    Args:
        secret_names: List of secret key names.
        token:        Infisical service token.
        project_id:   Infisical project ID.
        environment:  Infisical environment slug. Defaults to "prod".
        base_url:     Override for self-hosted instances.

    Returns:
        Dict mapping each secret name to its value.

    Example:
        >>> secrets = fetch_secrets(
        ...     ["STRIPE_PUBLIC_KEY", "STRIPE_SECRET_KEY"],
        ...     token, project_id
        ... )
        >>> stripe.api_key = secrets["STRIPE_SECRET_KEY"]
    """
    return {
        name: fetch_secret(name, token, project_id, environment, base_url)
        for name in secret_names
    }
