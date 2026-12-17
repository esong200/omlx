# SPDX-License-Identifier: Apache-2.0
"""oMLX browser admin UI, mounted by omlx.server unless it runs headless."""

from .routes import WebUIHost, require_admin, router, set_host, shared_chat_page

__all__ = ["WebUIHost", "require_admin", "router", "set_host", "shared_chat_page"]
