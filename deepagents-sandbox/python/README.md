# langchain-tuist

[Tuist sandboxes](https://docs.tuist.dev) as a [LangChain Deep Agents](https://docs.langchain.com/oss/python/deepagents/sandboxes) backend: Linux microVMs, and macOS VMs on Apple silicon with Xcode and the iOS Simulator.

```bash
pip install langchain-tuist
```

Set `TUIST_TOKEN` to an account token with the `account:sandboxes:write` scope and `TUIST_ACCOUNT_HANDLE` to its account.

```python
from deepagents import create_deep_agent
from langchain_tuist import TuistSandbox

sandbox = TuistSandbox.create(platform="darwin")  # or "linux" (default)
try:
    agent = create_deep_agent(model="openai:gpt-5.4-mini", backend=sandbox)
    agent.invoke({"messages": [{"role": "user", "content": "Build a Swift package that prints hello and run it"}]})
finally:
    sandbox.kill()
```

`TuistSandbox.connect(sandbox_id)` reattaches a sandbox, resuming it when paused or restoring it when archived, so a LangGraph graph factory can keep one sandbox per thread ([example](examples/langgraph_thread.py)). Sandboxes pause and archive themselves when their lifetime (`lifetime_seconds`, two hours by default) ends; `extend()` starts it again, and files survive either way.

Seed and collect files with `upload_files()` and `download_files()`, which move raw bytes of any size.

## Deep Agents Code

The package registers a `tuist` sandbox provider:

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

For a Mac, declare the provider in `~/.deepagents/config.toml`. Deep Agents Code passes `params` only to providers declared there, and a declared provider needs its `class_path`:

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

Deep Agents Code 0.1.88 does not delete the sandbox it created when a non-interactive run (`dcode -n`) ends: its server process exits without running its cleanup. The sandbox pauses once idle and is archived when its lifetime ends; set `lifetime_seconds` in `params` to shorten that.

## Development

`tests/test_live.py` creates real Linux and macOS sandboxes and needs `TUIST_TOKEN` and `TUIST_ACCOUNT_HANDLE` (`TUIST_URL` for another server, `TUIST_SANDBOX_IDS=<linux>,<darwin>` to reuse running sandboxes):

```bash
uv run --group test pytest tests/test_live.py
```
