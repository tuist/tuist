# smolagents - Tuist Sandbox

A [smolagents](https://github.com/huggingface/smolagents) code executor backed by
[Tuist sandboxes](https://tuist.dev/en/docs/guides/features/sandboxes): Linux microVMs and macOS VMs
with Xcode. A `CodeAgent` keeps calling its model from your machine, and the code it writes runs in
the sandbox. It is the Tuist counterpart of smolagents' E2B, Modal and Blaxel executors, and the only
one that runs an agent's code on macOS.

## Installation

```bash
pip install tuist-smolagents
```

Requires Python 3.10 or newer and smolagents 1.25.0 or newer.

## Usage

Create an account token with the `account:sandboxes:write` scope and set it with your account's handle:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=...
export TUIST_ACCOUNT_HANDLE=my-account
```

Then pass a `TuistExecutor` to the agent:

```python
from smolagents import CodeAgent, InferenceClientModel
from tuist_smolagents import TuistExecutor

executor = TuistExecutor(platform="darwin")  # or "linux", the default
with CodeAgent(model=InferenceClientModel(), tools=[], executor=executor) as agent:
    agent.run("Which Swift version is installed?")
```

Using the agent as a context manager deletes the sandbox when the agent finishes. Otherwise call
`agent.cleanup()` or `executor.cleanup()`.

The executor keeps one Python process in the sandbox, so variables and imports persist between steps,
and the logs of each step include the output of processes it starts, such as `xcodebuild` or
`swift test`.

## Options

| Argument | Default | Meaning |
| --- | --- | --- |
| `platform` | `"linux"` | `"linux"` (Ubuntu) or `"darwin"` (macOS with Xcode) |
| `additional_imports` | `[]` | Packages to `pip install` in the sandbox. Pass the agent's `additional_authorized_imports` here; standard-library modules are skipped |
| `token`, `account_handle`, `url` | `TUIST_TOKEN`, `TUIST_ACCOUNT_HANDLE`, `TUIST_URL` or `https://tuist.dev` | Credentials and server |
| `create_kwargs` | `{}` | More fields for the sandbox, such as `{"lifetime_seconds": 3600}` |
| `capacity_wait_seconds` | `300` | How long to keep asking while every sandbox host is busy |
| `allow_pickle` | `False` | Fall back to pickle for values JSON cannot represent. Only enable it if you trust the sandbox |

Like smolagents' other remote executors, it doesn't support managed agents.
