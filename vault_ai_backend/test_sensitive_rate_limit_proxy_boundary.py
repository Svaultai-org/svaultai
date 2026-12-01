"""Sensitive-route budgets must not be selectable with forged IP headers."""

from types import SimpleNamespace

from starlette.datastructures import Headers

from rate_limit_sensitive import client_ip
from device_monitor import ip_prefix_from


def _request(*, client: str, xff: str, real: str = ""):
    values = {"x-forwarded-for": xff}
    if real:
        values["x-real-ip"] = real
    return SimpleNamespace(headers=Headers(values), client=SimpleNamespace(host=client))


def test_untrusted_forwarding_header_cannot_select_sensitive_budget(monkeypatch):
    monkeypatch.delenv("VAULTAI_AUTH_PROXY_HEADER_BOUNDARY", raising=False)
    first = _request(client="192.0.2.4", xff="198.51.100.12")
    second = _request(client="192.0.2.4", xff="198.51.100.99")
    assert client_ip(first) == client_ip(second) == "192.0.2.4"


def test_single_hop_boundary_uses_verified_nginx_address(monkeypatch):
    monkeypatch.setenv("VAULTAI_AUTH_PROXY_HEADER_BOUNDARY", "nginx_single_hop")
    good = _request(
        client="198.51.100.99", xff="203.0.113.7, 192.0.2.4",
        real="192.0.2.4",
    )
    forged = _request(
        client="198.51.100.99", xff="203.0.113.7, 192.0.2.4",
        real="192.0.2.5",
    )
    assert client_ip(good) == "192.0.2.4"
    assert client_ip(forged) == "unknown"


def test_device_security_metadata_does_not_trust_forged_forwarding(monkeypatch):
    monkeypatch.delenv("VAULTAI_AUTH_PROXY_HEADER_BOUNDARY", raising=False)
    forged = _request(client="192.0.2.4", xff="203.0.113.7")
    assert ip_prefix_from(forged) == "192.0.2.0/24"
