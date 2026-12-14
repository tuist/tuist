defmodule Tuist.BazelMigrations.Publisher do
  @moduledoc """
  Opens the migration's pull request. `files` are `{path, content}` pairs
  relative to the repository root. The publisher writes one commit on a new
  branch whose parent is the consented commit, so the user reviews exactly
  what Tuist validated plus the Tuist wiring.

  `Publisher.GitHub` creates the commit through GitHub's Git Data API with a
  short-lived installation token scoped to the one repository; the token stays
  on the server and never enters the executor where the agent ran.
  """

  @callback publish(migration :: term(), files :: [{String.t(), binary()}], pr :: map()) ::
              {:ok, %{branch: String.t(), url: String.t() | nil}} | {:error, term()}

  def branch(migration), do: "tuist/bazel-" <> String.slice(migration.id, -8, 8)
end
