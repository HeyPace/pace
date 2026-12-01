"""Read Pace's versioned built-in catalogues through local MCP."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError
from mcp.types import ToolAnnotations

RESOURCES = Path(__file__).resolve().parents[1] / "leanring-buddy" / "Resources"
AUTOMATIONS = RESOURCES / "automations"
ACTION_REGISTRY = RESOURCES / "v10-actions" / "registry.json"
AUTOMATION_FIELDS = ("identifier", "name", "description", "category", "requiredPreferences")
ACTION_FIELDS = ("tool", "kind", "risk", "aliases")
READ_ONLY = ToolAnnotations(read_only_hint=True, open_world_hint=False)

server = MCPServer(
    "Pace Built-in Catalogue",
    instructions="Browse the built-in workflow and action catalogues shipped in the Pace source tree.",
)


def read_json(path: Path) -> dict[str, Any]:
    return json.loads(path.read_text(encoding="utf-8"))


def automation_ids() -> list[str]:
    return read_json(AUTOMATIONS / "automation-index.json")["identifiers"]


def automation_metadata(identifier: str, include_plan: bool = False) -> dict[str, object]:
    record = read_json(AUTOMATIONS / f"{identifier}.json")
    fields = (*AUTOMATION_FIELDS, "invocationPhrases")
    metadata = {field: record[field] for field in fields}
    if include_plan:
        registry = read_json(ACTION_REGISTRY)
        registered_risks = {action["tool"]: action["risk"] for action in registry["actions"]}
        metadata["actionPlan"] = {
            "executionMode": record["executionMode"],
            "schemaVersion": record["schemaVersion"],
            "actionRegistryVersion": registry["version"],
            "steps": [
                [
                    {"tool": call["tool"], "declaredRisk": registered_risks.get(call["tool"])}
                    for call in step["toolCalls"]
                ]
                for step in record["steps"]
            ],
        }
    return metadata


@server.tool(annotations=READ_ONLY, structured_output=True)
def pace_list_builtin_automations(category: str = "") -> dict[str, object]:
    """List bundled automations by optional category and see their requirements."""
    category = category.strip().casefold()
    records = [automation_metadata(identifier) for identifier in automation_ids()]
    categories = sorted({str(record["category"]) for record in records})
    return {
        "categories": categories,
        "automations": [
            {field: record[field] for field in AUTOMATION_FIELDS}
            for record in records
            if not category or record["category"] == category
        ],
    }


@server.tool(annotations=READ_ONLY, structured_output=True)
def pace_get_builtin_automation(identifier: str, include_plan: bool = False) -> dict[str, object]:
    """Get a bundled automation's description, preferences and spoken phrases.

    Set include_plan to inspect its ordered registered tools and declared risks.
    Pace evaluates approvals and preferences when an automation runs in the app.
    """
    if identifier not in automation_ids():
        raise ToolError("No bundled automation matches that identifier.")
    return {"automation": automation_metadata(identifier, include_plan)}


@server.tool(annotations=READ_ONLY, structured_output=True)
def pace_list_builtin_actions(risk: str = "") -> dict[str, object]:
    """List action names, aliases and risk classifications from the registered planner catalogue."""
    risk = risk.strip().casefold()
    records = read_json(ACTION_REGISTRY)["actions"]
    return {
        "riskLevels": sorted({record["risk"] for record in records}),
        "actions": [
            {field: record[field] for field in ACTION_FIELDS}
            for record in records
            if not risk or record["risk"].casefold() == risk
        ],
    }


if __name__ == "__main__":
    server.run(transport="stdio")
