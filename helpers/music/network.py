"""Explicit per-request proxy routing; credentials never enter diagnostics."""
import os
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
import math
from urllib.parse import urlsplit

from errors import Failure

PROXY_ENVIRONMENT = ("http_proxy", "https_proxy", "all_proxy", "no_proxy",
                     "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY")


class RateLimit(Failure):
    def __init__(self, seconds):
        super().__init__("rate_limited")
        self.seconds = seconds


def check_rate_limit(response, **_kwargs):
    header = response.headers.get("Retry-After")
    if response.status_code != 429 and not (response.status_code == 503 and header is not None):
        return response
    value = (header or "").strip()
    try:
        if value.isascii() and value.isdecimal():
            seconds = int(value)
        else:
            retry_at = parsedate_to_datetime(value)
            if retry_at.tzinfo is None:
                retry_at = retry_at.replace(tzinfo=timezone.utc)
            seconds = math.ceil((retry_at - datetime.now(timezone.utc)).total_seconds())
    except (ValueError, OverflowError):
        seconds = 30
    raise RateLimit(max(1, min(604800, seconds)))


def proxy_value(params, key="proxy"):
    if key not in params:
        return None  # Standalone probes retain their existing environment policy.
    value = params[key]
    if not isinstance(value, str) or len(value) > 16384 or any(ord(char) < 32 or ord(char) == 127 for char in value):
        raise Failure("invalid_request")
    if value:
        try:
            proxy = urlsplit(value)
            if (proxy.scheme != "http" or not proxy.hostname or proxy.query or proxy.fragment
                    or proxy.path not in ("", "/") or proxy.port == 0):
                raise ValueError()
        except ValueError:
            raise Failure("invalid_request") from None
    return value


def clear_proxy_environment(proxy):
    if proxy is not None:
        for name in PROXY_ENVIRONMENT:
            os.environ.pop(name, None)


def configure_session(session, proxy):
    session.trust_env = False
    if proxy is not None:
        session.proxies = {"http": proxy, "https": proxy} if proxy else {}


def extractor_arguments(proxy):
    # Authenticated URLs belong in the per-child environment, not /proc cmdline.
    if proxy is None or (proxy and urlsplit(proxy).username is not None):
        return []
    return ["--proxy", proxy]


def extractor_environment(proxy):
    if proxy is None:
        return None
    environment = dict(os.environ)
    for name in PROXY_ENVIRONMENT:
        environment.pop(name, None)
    if proxy and urlsplit(proxy).username is not None:
        environment["http_proxy"] = proxy
        environment["https_proxy"] = proxy
    return environment
