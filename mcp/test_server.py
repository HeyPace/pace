import sys
import tempfile
import unittest
from pathlib import Path

from mcp import Client, StdioServerParameters


class PaceCatalogueTests(unittest.IsolatedAsyncioTestCase):
    async def test_catalogues_are_readable_through_stdio(self):
        server_path = Path(__file__).resolve().with_name("server.py")
        with tempfile.TemporaryDirectory() as cwd:
            transport = StdioServerParameters(
                command=sys.executable, args=["-B", str(server_path)], cwd=cwd,
            )
            async with Client(transport) as client:
                tools = (await client.list_tools()).tools
                self.assertEqual(
                    {tool.name for tool in tools},
                    {
                        "pace_list_builtin_automations",
                        "pace_get_builtin_automation",
                        "pace_list_builtin_actions",
                    },
                )
                self.assertTrue(all(tool.annotations.read_only_hint for tool in tools))

                listed = await client.call_tool("pace_list_builtin_automations", {"category": " calendar "})
                self.assertFalse(listed.is_error, listed.content)
                entries = listed.structured_content["automations"]
                self.assertEqual({entry["identifier"] for entry in entries}, {
                    "today-schedule", "tomorrow-schedule", "week-schedule",
                })
                self.assertTrue(all("steps" not in entry for entry in entries))

                detail = await client.call_tool(
                    "pace_get_builtin_automation", {"identifier": "today-schedule"},
                )
                self.assertFalse(detail.is_error, detail.content)
                automation = detail.structured_content["automation"]
                self.assertIn("show today's schedule", automation["invocationPhrases"])
                self.assertNotIn("steps", automation)
                self.assertNotIn("actionPlan", automation)

                actions = await client.call_tool("pace_list_builtin_actions", {"risk": "readonly"})
                self.assertFalse(actions.is_error, actions.content)
                entries = actions.structured_content["actions"]
                self.assertTrue(any(entry["tool"] == "calendar" for entry in entries))
                self.assertTrue(all(entry["risk"] == "readOnly" for entry in entries))
                self.assertTrue(all("schemaExample" not in entry for entry in entries))

                planned = await client.call_tool("pace_get_builtin_automation", {
                    "identifier": "today-schedule", "include_plan": True,
                })
                self.assertFalse(planned.is_error, planned.content)
                self.assertEqual(planned.structured_content["automation"]["actionPlan"], {
                    "executionMode": "deterministicLocal",
                    "schemaVersion": 1,
                    "actionRegistryVersion": 1,
                    "steps": [[{"tool": "calendar", "declaredRisk": "readOnly"}]],
                })

                sequence = await client.call_tool("pace_get_builtin_automation", {
                    "identifier": "pause-music-and-lower-volume", "include_plan": True,
                })
                self.assertFalse(sequence.is_error, sequence.content)
                plan = sequence.structured_content["automation"]["actionPlan"]
                self.assertEqual(
                    [action["tool"] for step in plan["steps"] for action in step],
                    ["music", "volume"],
                )
                self.assertTrue(all(
                    set(action) == {"tool", "declaredRisk"}
                    for step in plan["steps"] for action in step
                ))

                invalid = await client.call_tool(
                    "pace_get_builtin_automation", {"identifier": "../../private"},
                )
                self.assertTrue(invalid.is_error)
                self.assertIn("No bundled automation", invalid.content[0].text)
