# Pace local MCP

This stdio connection answers questions about Pace's bundled automations and
planner actions using the versioned catalogues in the app source. It includes
spoken invocation examples for built-in automations and risk classifications
for actions. Execution and owner-authorized actions run through Pace itself.

Pass `include_plan: true` to `pace_get_builtin_automation` to inspect the
ordered tool names, their declared risks, and the manifest and registry
versions. Pace evaluates preferences and approvals in the app when it runs
the automation.

With Python 3.12 and uv, configure the client command as `uv` and use:

```text
run --locked --python 3.12 --project /absolute/path/to/pace/mcp python -B /absolute/path/to/pace/mcp/server.py
```

From the repository root, test the stdio connection with
`uv run --locked --python 3.12 --project mcp python -B -m unittest discover -s mcp -v`.
