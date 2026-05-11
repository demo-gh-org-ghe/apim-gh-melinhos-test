import datetime as dt
import json
import logging
import os
from typing import Any

import azure.functions as func
import jwt
import redis
import requests
from azure.identity import DefaultAzureCredential


GITHUB_API_BASE = "https://api.github.com"
GITHUB_API_VERSION = "2022-11-28"
STATUS_KEY = "copilot:credits:status"
REMAINING_KEY = "copilot:credits:remaining"
INSTALLATION_TOKEN_KEY = "github:installation:token"
STATUS_TTL_SECONDS = 360
REMAINING_TTL_SECONDS = 360
INSTALLATION_TOKEN_TTL_SECONDS = 3500

app = func.FunctionApp()
credential = DefaultAzureCredential()


def _get_required_env(name: str) -> str:
    value = os.getenv(name)
    if not value:
        raise ValueError(f"Missing required environment variable: {name}")
    return value


def _get_int_env(name: str, default: int | None = None) -> int:
    value = os.getenv(name)
    if value is None:
        if default is None:
            raise ValueError(f"Missing required environment variable: {name}")
        return default
    return int(value)


def _github_headers(token: str) -> dict[str, str]:
    return {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": GITHUB_API_VERSION,
        "User-Agent": "azure-function-copilot-credit-monitor",
    }


def generate_github_app_jwt(private_key_pem: str, client_id: str) -> str:
    now = dt.datetime.now(dt.timezone.utc)
    payload = {
        "iat": int((now - dt.timedelta(seconds=60)).timestamp()),
        "exp": int((now + dt.timedelta(minutes=9)).timestamp()),
        "iss": client_id,
    }
    encoded = jwt.encode(payload, private_key_pem, algorithm="RS256")
    return encoded if isinstance(encoded, str) else encoded.decode("utf-8")


def create_installation_access_token(app_jwt: str, installation_id: str) -> str:
    # Enterprise Copilot metrics access is granted by the GitHub App installation itself.
    response = requests.post(
        f"{GITHUB_API_BASE}/app/installations/{installation_id}/access_tokens",
        headers=_github_headers(app_jwt),
        timeout=30,
    )
    response.raise_for_status()
    return response.json()["token"]


def get_billing_cycle_days(today: dt.date | None = None) -> list[str]:
    effective_today = today or dt.datetime.now(dt.timezone.utc).date()
    first_day = effective_today.replace(day=1)
    days: list[str] = []
    cursor = first_day
    while cursor <= effective_today:
        days.append(cursor.isoformat())
        cursor += dt.timedelta(days=1)
    return days


def get_copilot_billing(installation_token: str, enterprise_slug: str) -> dict[str, Any]:
    response = requests.get(
        f"{GITHUB_API_BASE}/enterprises/{enterprise_slug}/copilot/billing",
        headers=_github_headers(installation_token),
        timeout=30,
    )
    response.raise_for_status()
    return response.json()


def get_seat_count(billing_payload: dict[str, Any]) -> int | None:
    seat_count = billing_payload.get("total_seats")
    if isinstance(seat_count, (int, float)):
        return int(seat_count)

    seat_breakdown = billing_payload.get("seat_breakdown")
    if isinstance(seat_breakdown, dict):
        total = seat_breakdown.get("total")
        if isinstance(total, (int, float)):
            return int(total)

    seats = billing_payload.get("seats")
    if isinstance(seats, list):
        return len(seats)

    return None


def fetch_report_records_for_day(installation_token: str, enterprise_slug: str, day: str) -> list[dict[str, Any]]:
    response = requests.get(
        f"{GITHUB_API_BASE}/enterprises/{enterprise_slug}/copilot/metrics/reports/enterprise-1-day",
        headers=_github_headers(installation_token),
        params={"day": day},
        timeout=60,
    )
    response.raise_for_status()
    payload = response.json()

    if isinstance(payload, dict) and payload.get("download_links"):
        records: list[dict[str, Any]] = []
        for download_link in payload["download_links"]:
            download_response = requests.get(download_link, timeout=60)
            download_response.raise_for_status()
            records.extend(parse_report_content(download_response))
        return records

    return normalize_report_payload(payload)


def parse_report_content(response: requests.Response) -> list[dict[str, Any]]:
    body = response.text.strip()
    if not body:
        return []

    try:
        return normalize_report_payload(response.json())
    except ValueError:
        pass

    records: list[dict[str, Any]] = []
    for line in body.splitlines():
        line = line.strip()
        if not line:
            continue
        parsed = json.loads(line)
        records.extend(normalize_report_payload(parsed))
    return records


def normalize_report_payload(payload: Any) -> list[dict[str, Any]]:
    if isinstance(payload, list):
        return [item for item in payload if isinstance(item, dict)]

    if not isinstance(payload, dict):
        return []

    for key in ("records", "items", "data", "day_totals"):
        value = payload.get(key)
        if isinstance(value, list):
            return [item for item in value if isinstance(item, dict)]

    return [payload]


def sum_premium_usage(records: list[dict[str, Any]]) -> int:
    return sum(_extract_premium_usage(record) for record in records)


def _extract_premium_usage(node: Any, parent_key: str = "") -> int:
    total = 0

    if isinstance(node, list):
        return sum(_extract_premium_usage(item, parent_key) for item in node)

    if not isinstance(node, dict):
        return 0

    premium_context = _dict_indicates_premium(node) or "premium" in parent_key.lower()

    for key, value in node.items():
        key_lower = key.lower()

        if isinstance(value, (int, float)):
            if "premium" in key_lower and any(
                marker in key_lower for marker in ("request", "count", "usage", "unit", "total")
            ):
                total += int(value)
                continue

            if premium_context and key_lower in {
                "request_count",
                "requests",
                "count",
                "total_requests",
                "premium_request_count",
                "premium_requests",
                "premium_request_units",
            }:
                total += int(value)
                continue

        total += _extract_premium_usage(value, key)

    return total


def _dict_indicates_premium(node: dict[str, Any]) -> bool:
    for key, value in node.items():
        key_lower = key.lower()

        if isinstance(value, bool) and "premium" in key_lower and value:
            return True

        if isinstance(value, str):
            value_lower = value.lower()
            if any(marker in value_lower for marker in ("premium", "premium_request")):
                return True
            if key_lower in {"sku", "product", "tier", "license", "license_type"} and "premium" in value_lower:
                return True

    return False


def fetch_redis_token() -> str:
    return credential.get_token("https://redis.azure.com/.default").token


def build_redis_client() -> redis.Redis:
    host = _get_required_env("REDIS_HOSTNAME")
    port = _get_int_env("REDIS_SSL_PORT", 6380)
    common_kwargs = {
        "host": host,
        "port": port,
        "ssl": True,
        "decode_responses": True,
    }

    provider_cls = getattr(redis, "CredentialProvider", None)
    if provider_cls is not None:
        try:
            provider = provider_cls(supplier=lambda: (None, fetch_redis_token()))
            return redis.Redis(credential_provider=provider, **common_kwargs)
        except Exception as exc:  # pragma: no cover - fallback depends on redis implementation
            logging.warning("Falling back to password-based token auth for Redis: %s", exc)

    return redis.Redis(password=fetch_redis_token(), **common_kwargs)


def write_status_to_redis(redis_client: redis.Redis, status: bool, remaining_credits: int, installation_token: str) -> None:
    redis_client.setex(STATUS_KEY, STATUS_TTL_SECONDS, "true" if status else "false")
    redis_client.setex(REMAINING_KEY, REMAINING_TTL_SECONDS, str(remaining_credits))
    redis_client.setex(INSTALLATION_TOKEN_KEY, INSTALLATION_TOKEN_TTL_SECONDS, installation_token)


def post_alert(webhook_url: str, message: str) -> None:
    response = requests.post(webhook_url, json={"text": message}, timeout=15)
    response.raise_for_status()


@app.timer_trigger(schedule="0 */5 * * * *", arg_name="timer", run_on_startup=False, use_monitor=True)
def copilot_credit_monitor(timer: func.TimerRequest) -> None:
    if timer.past_due:
        logging.warning("Copilot credit monitor timer execution is past due.")

    try:
        private_key_pem = _get_required_env("GITHUB_APP_PRIVATE_KEY")
        client_id = _get_required_env("GITHUB_APP_CLIENT_ID")
        installation_id = _get_required_env("GITHUB_APP_INSTALLATION_ID")
        enterprise_slug = _get_required_env("GITHUB_ENTERPRISE_SLUG")
        monthly_quota = _get_int_env("COPILOT_MONTHLY_QUOTA")
        alert_threshold = _get_int_env("COPILOT_ALERT_THRESHOLD", 0)
        webhook_url = os.getenv("ALERT_WEBHOOK_URL")

        app_jwt = generate_github_app_jwt(private_key_pem, client_id)
        installation_token = create_installation_access_token(app_jwt, installation_id)

        billing_payload = get_copilot_billing(installation_token, enterprise_slug)
        seat_count = get_seat_count(billing_payload)
        logging.info("Retrieved Copilot billing for enterprise %s; total seats=%s", enterprise_slug, seat_count)

        used_premium = 0
        for day in get_billing_cycle_days():
            daily_records = fetch_report_records_for_day(installation_token, enterprise_slug, day)
            day_total = sum_premium_usage(daily_records)
            used_premium += day_total
            logging.info("Premium usage for %s: %s", day, day_total)

        remaining_credits = monthly_quota - used_premium
        credits_healthy = remaining_credits > 0 and remaining_credits >= alert_threshold

        redis_client = build_redis_client()
        write_status_to_redis(redis_client, credits_healthy, remaining_credits, installation_token)

        if webhook_url and (remaining_credits <= 0 or remaining_credits < alert_threshold):
            if remaining_credits <= 0:
                state = "exhausted"
            else:
                state = "below threshold"
            post_alert(
                webhook_url,
                (
                    f"GitHub Copilot premium credits are {state}. "
                    f"Remaining={remaining_credits}, Used={used_premium}, "
                    f"Quota={monthly_quota}, Seats={seat_count or 'unknown'}, Enterprise={enterprise_slug}."
                ),
            )

        logging.info(
            "Copilot credit monitor completed. Used premium=%s, remaining credits=%s, healthy=%s",
            used_premium,
            remaining_credits,
            credits_healthy,
        )
    except Exception:
        logging.exception("Copilot credit monitor execution failed.")
        raise
