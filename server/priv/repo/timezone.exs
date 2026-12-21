# Runs before migrations on a fresh database, so callers pass `--no-start`: Oban
# refuses to start until its tables are migrated. `with_repo/2` starts only the
# repo, and reuses it when the application is already running.
Ecto.Migrator.with_repo(Tuist.Repo, fn repo ->
  database = repo.config()[:database]
  Ecto.Adapters.SQL.query!(repo, "ALTER DATABASE #{database} SET TIMEZONE='UTC';", [])
end)
