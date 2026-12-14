"""One Tuist sandbox per LangGraph thread, kept across turns and pauses.

The graph factory resolves the thread's sandbox (`connect` resumes a paused or
archived one) or creates it. Tuist sandboxes have no names or labels yet, so
the thread-to-sandbox mapping lives with the application: here a dict standing
in for LangGraph thread metadata or your own store.

    TUIST_TOKEN=... TUIST_ACCOUNT_HANDLE=... OPENAI_API_KEY=... python examples/langgraph_thread.py

Set TUIST_SANDBOX_ID to seed the thread with an existing sandbox.
"""

import asyncio
import os

from deepagents import create_deep_agent
from langchain_core.runnables import RunnableConfig
from langgraph.checkpoint.memory import MemorySaver

from langchain_tuist import TuistSandbox

sandbox_by_thread: dict[str, str] = {}
checkpointer = MemorySaver()


async def agent(config: RunnableConfig):
    thread_id = config["configurable"]["thread_id"]
    sandbox_id = sandbox_by_thread.get(thread_id)
    if sandbox_id:
        backend = await asyncio.to_thread(TuistSandbox.connect, sandbox_id)
    else:
        backend = await asyncio.to_thread(TuistSandbox.create, lifetime_seconds=3600)
        sandbox_by_thread[thread_id] = backend.id
    return create_deep_agent(
        model="openai:gpt-5.4-mini",
        system_prompt="You are a coding assistant working in a sandbox.",
        backend=backend,
        checkpointer=checkpointer,
    )


async def turn(thread_id: str, text: str) -> str:
    config: RunnableConfig = {"configurable": {"thread_id": thread_id}}
    graph = await agent(config)
    result = await graph.ainvoke({"messages": [{"role": "user", "content": text}]}, config)
    return result["messages"][-1].text


async def main() -> None:
    thread_id = "demo-thread"
    if os.environ.get("TUIST_SANDBOX_ID"):
        sandbox_by_thread[thread_id] = os.environ["TUIST_SANDBOX_ID"]
    print(await turn(thread_id, "Write a random 8-letter word to /workspace/secret.txt and tell me what it is."))
    sandbox_id = sandbox_by_thread[thread_id]
    print("pausing", sandbox_id, await asyncio.to_thread(lambda: TuistSandbox(sandbox_id=sandbox_id).pause()["state"]))
    print(await turn(thread_id, "What word did you write earlier? Read the file to check, and say whether it matches."))
    if not os.environ.get("TUIST_SANDBOX_ID"):
        await asyncio.to_thread(TuistSandbox(sandbox_id=sandbox_id).kill)


asyncio.run(main())
