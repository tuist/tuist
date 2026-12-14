"""Runs a Deep Agent in a Tuist sandbox.

    TUIST_TOKEN=... TUIST_ACCOUNT_HANDLE=... OPENAI_API_KEY=... python examples/agent.py [linux|darwin]

Set TUIST_SANDBOX_ID to run in an existing sandbox instead of a new one.
"""

import os
import sys

from deepagents import create_deep_agent

from langchain_tuist import TuistSandbox

platform = sys.argv[1] if len(sys.argv) > 1 else "linux"
task = (
    "Create a Swift package named Greeter with an executable target that prints 'Hello from Tuist', "
    "build it with `swift build`, run it, and tell me the exact output and the Xcode version."
    if platform == "darwin"
    else "Create a small Python package with a function add(a, b) and a pytest test for it, "
    "install pytest if needed, run the tests, and tell me the result."
)

# TUIST_SANDBOX_ID reattaches a sandbox (resuming it when paused) and keeps it.
existing = os.environ.get("TUIST_SANDBOX_ID")
sandbox = TuistSandbox.connect(existing) if existing else TuistSandbox.create(platform=platform)
try:
    agent = create_deep_agent(
        model="openai:gpt-5.4-mini",
        system_prompt="You are a coding assistant working in a sandbox.",
        backend=sandbox,
    )
    result = agent.invoke({"messages": [{"role": "user", "content": task}]})
    for message in result["messages"]:
        for call in getattr(message, "tool_calls", None) or []:
            print(f"tool {call['name']}: {str(call['args'])[:120]}")
    print(result["messages"][-1].content)
finally:
    if not existing:
        sandbox.kill()
