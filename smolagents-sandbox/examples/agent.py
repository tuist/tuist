"""A CodeAgent whose code runs in a Tuist sandbox.

TUIST_TOKEN=... TUIST_ACCOUNT_HANDLE=... OPENAI_API_KEY=... uv run examples/agent.py [linux|darwin]
"""

import sys

from smolagents import CodeAgent, OpenAIModel

from tuist_smolagents import TuistExecutor


platform = sys.argv[1] if len(sys.argv) > 1 else "linux"
task = (
    "Compute the 100th Fibonacci number (F(1) = F(2) = 1) and keep it in a variable named fib. "
    "In a separate step, run `uname -sm` with subprocess and answer '<fib> on <uname output>'."
)
if platform == "darwin":
    task += " Also include the first line of `xcrun swift --version`."

executor = TuistExecutor(additional_imports=["subprocess"], platform=platform)
with CodeAgent(
    tools=[], model=OpenAIModel(model_id="gpt-5.1"), executor=executor, additional_authorized_imports=["subprocess"]
) as agent:
    print(agent.run(task))
