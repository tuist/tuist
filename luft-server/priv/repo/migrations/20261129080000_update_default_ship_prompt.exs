defmodule LuftServer.Repo.Migrations.UpdateDefaultShipPrompt do
  use Ecto.Migration

  @old "Prepare these changes for Ship. Inspect the diff, run the relevant checks and summarize what will be published and any remaining risks. Use Luft's reviewed Ship flow for publication; this prompt does not approve a commit, push, merge, pull request or deployment."
  @new "Ship this thread's changes to its configured destination. Inspect the changes for mistakes and secrets, run the full relevant test suite, and fix regressions. Ask before resolving substantive conflicts. Once the checks pass, use publish_changes to prepare publication, then report the checks and destination. Publication completes after this run; do not claim it has already pushed. Do not deploy or open a pull request unless separately requested."

  def up, do: replace(@old, @new)
  def down, do: replace(@new, @old)

  # Only the unchanged built-in text moves forward; organization edits survive.
  defp replace(old, new) do
    execute(fn ->
      repo().query!(
        "UPDATE organization_prompts SET body = $1 WHERE name = 'ship' AND body = $2",
        [new, old]
      )
    end)
  end
end
