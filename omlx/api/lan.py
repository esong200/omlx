# SPDX-License-Identifier: Apache-2.0
"""Restrict secondary LAN listeners to keyed inference and the chat sign-in."""

import ipaddress
import socket

import psutil
from starlette.responses import JSONResponse
from starlette.types import ASGIApp, Receive, Scope, Send

from ..utils.network import is_loopback_bind_host

_INFERENCE_PATHS = frozenset({
    "/v1/models", "/v1/chat/completions", "/v1/completions",
    "/v1/messages", "/v1/messages/count_tokens", "/v1/embeddings",
    "/v1/rerank", "/v1/tokenize", "/v1/detokenize", "/v1/responses",
})


def is_lan_share(bind_host: str) -> bool:
    """Reserve admin for the loopback listener in a shared configuration."""
    primary, _, secondary = bind_host.partition(",")
    return bool(secondary) and is_loopback_bind_host(primary)


class LANAccess:
    """Enforce the access boundary using actual sockets, independent of Host."""

    def __init__(self, app: ASGIApp):
        self.app = app
        self.networks = {
            addr.address: ipaddress.ip_network(f"{addr.address}/{addr.netmask}", strict=False)
            for addresses in psutil.net_if_addrs().values()
            for addr in addresses
            if addr.family == socket.AF_INET and addr.netmask
            and not is_loopback_bind_host(addr.address)
        }

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] not in {"http", "websocket"}:
            await self.app(scope, receive, send)
            return
        address = scope["server"][0]
        if is_loopback_bind_host(address):
            await self.app(scope, receive, send)
            return
        if scope["type"] == "websocket":
            await send({"type": "websocket.close", "code": 1008})
            return
        network = self.networks.get(address)
        peer = scope.get("client")
        path = scope["path"]
        allowed = path in _INFERENCE_PATHS or path == "/chat" or path.startswith("/admin/static/")
        if allowed and network and peer and ipaddress.ip_address(peer[0]) in network:
            scope["omlx.lan"] = True
            await self.app(scope, receive, send)
            return
        await JSONResponse({"detail": "Local access only"}, status_code=403)(scope, receive, send)
