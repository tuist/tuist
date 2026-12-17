defmodule TuistWeb.ZeroToBazel.LandingHTML do
  @moduledoc """
  The landing page. Its copy is what search engines index, so it describes
  only what a run does today: CMake C and C++ repositories, built and
  checked on Linux.
  """
  use TuistWeb, :html

  import TuistWeb.ZeroToBazel.Layouts, only: [journey: 1]

  def description,
    do:
      "Migrate a CMake C or C++ repository to Bazel. A coding agent writes the Bazel files, Tuist verifies the build, tests and remote cache hits, and you get a pull request ready to merge."

  def faqs do
    [
      {"Which repositories can Zero to Bazel migrate today?",
       "C and C++ repositories that build with CMake and have CTest tests, built on Linux. Other languages and build systems are not supported yet."},
      {"How do I know the migration works?",
       "Tuist checks it itself instead of trusting the agent: a clean Bazel build, the ported tests, the same compile and link actions as CMake, a control that breaks a source file and must break the build, and a second clean checkout that must get every action from the remote cache."},
      {"Does the agent change my source code?",
       "Only build files may change. A run that edits source files fails its checks, and nothing is offered."},
      {"Which coding agent runs, and who pays for it?",
       "Tuist's own coding agent, on your own model account: pick a provider such as Anthropic, OpenAI, Google Gemini or OpenRouter, then sign in where the provider offers it or paste an API key you create there. Model usage is billed to that account, only for your own runs, and Tuist pays for none of it."},
      {"What do I get at the end?",
       "A Tuist project with a remote cache, and a pull request that adds the Bazel files, the cache configuration and a GitHub Actions workflow that authenticates to that project without a stored secret. Nothing is written to the repository until you approve."},
      {"Is my code stored?",
       "Only the Bazel files the agent wrote, encrypted, until the pull request is open. The repository is checked out in isolated Linux sandboxes that belong to your Tuist account and are deleted as soon as the checks finish."},
      {"Does it work with Xcode or Apple platforms?",
       "Not yet. Runs build on Linux; Apple targets need macOS, which this first version does not use."}
    ]
  end

  def show(assigns) do
    ~H"""
    <.journey id="zero-to-bazel" step="intro" scene="intro">
      <h1>Zero to Bazel</h1>
      <p class="intro">
        Turn a CMake project into a tested Bazel pull request with remote caching on Tuist.
      </p>
      <Noora.Button.button
        id="zero-to-bazel-start"
        href={~p"/zero-to-bazel/start"}
        label="Start migration"
      />

      <details class="landing-details">
        <summary>How it works</summary>
        <h2>How it works</h2>
        <ol>
          <li>
            <h3>Sign in with GitHub</h3>
            <p>Your Tuist account, created on the spot if you don't have one.</p>
          </li>
          <li>
            <h3>Connect a model</h3>
            <p>
              Pick a provider and sign in, or paste an API key. Tuist's coding agent runs on
              your own account there.
            </p>
          </li>
          <li>
            <h3>Pick a repository and start</h3>
            <p>
              The agent works in an isolated Linux sandbox. You watch every check as it
              runs.
            </p>
          </li>
          <li>
            <h3>Approve and merge</h3>
            <p>
              Once every check passes, you approve, and Tuist opens the pull request and
              sets up your Tuist project.
            </p>
          </li>
        </ol>

        <h2>Checked by Tuist, not by the agent</h2>
        <p>
          A migration is only offered when Tuist's own checks pass, each from a clean
          checkout of the agent's diff:
        </p>
        <ul>
          <li>A clean Bazel build with no cache.</li>
          <li>The CTest tests, ported to Bazel and passing.</li>
          <li>The same compiler and linker actions, flags, sources and outputs as CMake.</li>
          <li>A control: breaking a library source file must break the build.</li>
          <li>
            A remote cache hit: a second clean checkout gets every action from your
            Tuist cache, and a changed file misses.
          </li>
        </ul>

        <h2>What the pull request contains</h2>
        <ul>
          <li>The Bazel files: <code>MODULE.bazel</code> and <code>BUILD.bazel</code> targets.</li>
          <li>
            A <code>tuist.toml</code>
            naming your Tuist project, and a <code>.bazelrc</code>
            that picks up its remote cache settings.
          </li>
          <li>
            A GitHub Actions workflow that signs in to your Tuist project with the
            workflow's own identity, so no secret is stored in the repository.
          </li>
        </ul>

        <h2>Frequently asked questions</h2>
        <dl>
          <%= for {question, answer} <- faqs() do %>
            <dt>{question}</dt>
            <dd>{answer}</dd>
          <% end %>
        </dl>

        <p><a href={~p"/zero-to-bazel/start"}>Start your migration</a></p>
      </details>
    </.journey>
    """
  end
end
