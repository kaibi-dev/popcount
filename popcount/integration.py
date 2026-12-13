"""Optional, offline source inspection of a local btd6-mcp checkout."""

import ast
from pathlib import Path

from .contract import MICRO, digest


def tool_root(root=None):
    if root is not None:
        return Path(root).resolve()
    parent = Path(__file__).resolve().parents[2]
    found = [parent / name for name in ("btd6-mcp", "btd6-tool")
             if (parent / name / "agent_mcp.py").is_file()]
    if len(found) != 1:
        raise ValueError("Use --tool PATH to select a trusted btd6-mcp checkout")
    return found[0]


def audit(root=None):
    """Inventory MCP without importing the server or connecting to a game."""
    source = (tool_root(root) / "agent_mcp.py").read_text(encoding="utf-8-sig")
    tree = ast.parse(source)
    tools = {}
    micro = set()
    for node in tree.body:
        if isinstance(node, ast.FunctionDef) and any(
            ast.unparse(d) == "mcp.tool()" for d in node.decorator_list
        ):
            tools[node.name] = ast.unparse(node.args)
        if isinstance(node, ast.ClassDef) and node.name == "MicroStep":
            for field in node.body:
                if isinstance(field, ast.AnnAssign) and ast.unparse(field.target) == "op":
                    micro.update(ast.literal_eval(field.annotation.slice))
    return dict(tool_count=len(tools), tools=tools, interface_hash=digest(tools),
                micro=sorted(micro), added=sorted(micro - MICRO), missing=sorted(MICRO - micro))
