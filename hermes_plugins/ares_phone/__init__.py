"""ares_phone — Hermes plugin providing the client-executed ``phone`` toolset for the Ares Android app.

Install (any Hermes: on-device runtime or remote server): copy this directory to
``~/.hermes/plugins/ares_phone`` and add ``ares_phone`` to ``plugins.enabled`` (docs/phone-use-remote-setup.md).
Requires a Hermes with the ``agent.client_tools`` seam (docs/patches/hermes-client-toolsets.patch); on an
older Hermes the tools stay hidden (check_fn False) instead of failing.

The toolset is session-scoped by core: only a session whose connected Ares client sent
``client.capabilities {client_toolsets: ["phone"]}`` gets it; TUI, Desktop and messaging sessions never do.
"""
from __future__ import annotations

from .tools import SPECS_BY_NAME, TOOL_SPECS, TOOLSET, check_client_tools_supported, make_handler

PLUGIN_NAME = "ares_phone"

#: Platform label no surface uses: the toolset is off by default everywhere, and core folds it in per
#: session for declaring clients (agent.client_tools.session_toolset_overrides).
_DEFAULT_PLATFORMS = ("ares-client",)


def register(ctx) -> None:
    try:
        from agent.client_tools import register_client_toolset
        register_client_toolset(TOOLSET)
    except ImportError:
        pass  # older Hermes: check_fn keeps the tools hidden
    for spec in TOOL_SPECS:
        kwargs = dict(
            name=spec.name, toolset=TOOLSET, schema=spec.schema(), handler=make_handler(spec),
            check_fn=check_client_tools_supported, description=spec.description.split(". ")[0][:120], emoji="📱",
        )
        try:
            ctx.register_tool(**kwargs, default_platforms=_DEFAULT_PLATFORMS)
        except TypeError:  # Hermes without default_platforms
            ctx.register_tool(**kwargs)


__all__ = ["PLUGIN_NAME", "TOOLSET", "TOOL_SPECS", "SPECS_BY_NAME", "register"]
