# Pace local MCP

This stdio connection answers questions about Pace's bundled automations and
planner actions using the versioned catalogues in the app source. It includes
spoken invocation examples for built-in automations and risk classifications
for actions. Execution and owner-authorized actions run through Pace itself.

With Python 3.12 and uv, configure the client command as `uv` and use:

```text
run --locked --python 3.12 --project /absolute/path/to/pace/mcp python -B /absolute/path/to/pace/mcp/server.py
```

From the repository root, test the stdio connection with
`uv run --locked --python 3.12 --project mcp python -B -m unittest discover -s mcp -v`.
