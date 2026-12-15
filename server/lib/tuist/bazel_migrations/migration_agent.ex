defmodule Tuist.BazelMigrations.MigrationAgent do
  @moduledoc """
  The Condukt agent that migrates a repository. `Workers.RunMigration` starts
  one per run with the user's model and key, gives it Pi's tools (read, bash,
  edit, write) in an `AgentSandbox`, and streams the run. Condukt's streaming
  loop sends model requests by Finch pool name; the non-streaming one passes
  Finch options that the server's Req version rejects.
  """
  use Condukt
end
