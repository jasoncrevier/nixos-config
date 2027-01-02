# Starts nextcloud-mcp-server with two limits it doesn't offer itself (nixos/nextcloud-mcp.nix):
#
# - Only the tools in ALLOWED_TOOLS exist. Upstream's MCP_DISABLED_TOOLS is a denylist, so a
#   new version could bring write tools it doesn't name. Here anything not listed is removed.
#   The list is calendar reads plus create/update event (Meal planner slots on the shared
#   'Sian & Jason' calendar). Deletes, meeting/attendee tools, bulk operations, calendar
#   management and todo writes stay out. create/update still accept attendees and
#   reminder_email arguments; the planner's prompt forbids using them.
# - Every request needs "Authorization: Bearer <MCP_ACCESS_TOKEN>". With the Nextcloud login in
#   its environment, upstream serves /mcp to anyone who can open the port.
#
# If upstream changes so that a limit no longer applies, this exits instead of serving without it.

import hmac
import os
import sys

import nextcloud_mcp_server.app as server
from nextcloud_mcp_server import cli

ALLOWED_TOOLS = {
    "nc_calendar_list_calendars",
    "nc_calendar_list_events",
    "nc_calendar_get_event",
    "nc_calendar_get_upcoming_events",
    "nc_calendar_list_todos",
    "nc_calendar_search_todos",
    # Event writes (Homelab #7): create/update only, no deletes, no attendee/bulk tools.
    # Names verified against a live run of the pinned 0.265.0 image (2027-01-02).
    "nc_calendar_create_event",
    "nc_calendar_update_event",
}

for name in (
    "NEXTCLOUD_HOST",
    "NEXTCLOUD_USERNAME",
    "NEXTCLOUD_PASSWORD",
    "MCP_ACCESS_TOKEN",
):
    if not os.environ.get(name):
        sys.exit(f"{name} is not set")

# Out of the environment, so the server itself never sees it
TOKEN = os.environ.pop("MCP_ACCESS_TOKEN").encode()
if len(TOKEN) < 32:
    sys.exit("MCP_ACCESS_TOKEN is too short, use at least 32 characters")

filtered = []


def tool_names(mcp):
    return {tool.name for tool in mcp._tool_manager.list_tools()}


def keep_allowed_tools(mcp, _disabled_tools):
    """Stands in for upstream's remove_disabled_tools, which runs after the last registration."""
    for name in tool_names(mcp) - ALLOWED_TOOLS:
        mcp.remove_tool(name)
    filtered.append(mcp)


class RequireToken:
    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] == "lifespan":
            return await self.app(scope, receive, send)
        if scope["type"] != "http":
            return  # No websockets here; returning refuses the connection
        sent = dict(scope["headers"]).get(b"authorization", b"")
        if hmac.compare_digest(sent, b"Bearer " + TOKEN):
            return await self.app(scope, receive, send)
        await send(
            {
                "type": "http.response.start",
                "status": 401,
                "headers": [(b"content-type", b"text/plain")],
            }
        )
        await send({"type": "http.response.body", "body": b"Unauthorized\n"})


def get_app(*args, **kwargs):
    app = upstream_get_app(*args, **kwargs)
    if len(filtered) != 1 or tool_names(filtered[0]) != ALLOWED_TOOLS:
        sys.exit("The tools don't match ALLOWED_TOOLS, not starting (did upstream change?)")
    return RequireToken(app)


# Fails here if upstream renames either one
upstream_get_app = cli.get_app
server.remove_disabled_tools
server.remove_disabled_tools = keep_allowed_tools
cli.get_app = get_app

cli.run()
