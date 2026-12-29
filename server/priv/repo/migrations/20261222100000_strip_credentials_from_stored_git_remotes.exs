defmodule Tuist.Repo.Migrations.StripCredentialsFromStoredGitRemotes do
  use Ecto.Migration

  # CI checkouts often authenticate through the remote itself
  # (`https://user:token@host/org/repo.git`). Ingestion strips that userinfo
  # now (`Tuist.VCS.RemoteURL`), but two places kept it before:
  #
  # - Snapshot builds stored the reported remote as it was.
  # - A remote behind a git remote helper (`https::https://user:token@host/…`)
  #   reached `GitHistory.repository_key/1` unstripped, which keys it by the
  #   whole string, so the token ended up in `git_repositories.key`.
  #
  # Both are rewritten without the userinfo. Several repositories can collapse
  # to one key (CI tokens change every job, and each token made its own
  # repository), and `(account_id, key)` is unique: the newest, whose refs and
  # commits are closest to what the next run reports, takes the clean key, and
  # the rest keep a key no remote produces. A repository created since the fix
  # already holds the clean key and keeps it. No commits are moved or deleted.
  #
  # The credentials can't be restored, so this has no `down`.

  # The userinfo of an http(s) or ftp(s) remote, also behind a remote helper,
  # as `RemoteURL.strip_credentials/1` and the Gradle plugin remove it.
  @remote_credentials ~S"^((?:[a-z][a-z0-9+.-]*::)?(?:https?|ftps?)://)[^/?#]*@"
  # The same in a repository key, where `repository_key/1` turned the helper's
  # `::` into `/:` and lowercased everything.
  @key_credentials ~S"^([a-z][a-z0-9+.-]*/:(?:https?|ftps?)://)[^/?#]*@"

  def up do
    strip_snapshot_build_remotes!(repo())
    strip_repository_keys!(repo())
  end

  def down, do: :ok

  def strip_snapshot_build_remotes!(repo) do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    repo.query!(
      """
      UPDATE snapshot_builds
      SET git_remote_url_origin = regexp_replace(git_remote_url_origin, $1, '\\1', 'i')
      WHERE git_remote_url_origin ~* $1
      """,
      [@remote_credentials]
    )
  end

  def strip_repository_keys!(repo) do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    repo.query!(
      """
      WITH dirty AS (
        SELECT id, account_id, regexp_replace(key, $1, '\\1') AS clean
        FROM git_repositories
        WHERE key ~ $1
      ),
      ranked AS (
        SELECT
          dirty.id,
          dirty.clean,
          ROW_NUMBER() OVER (PARTITION BY dirty.account_id, dirty.clean ORDER BY dirty.id DESC) AS position,
          EXISTS (
            SELECT 1 FROM git_repositories existing
            WHERE existing.account_id = dirty.account_id AND existing.key = dirty.clean
          ) AS taken
        FROM dirty
      )
      UPDATE git_repositories
      SET
        key = CASE
          WHEN ranked.position = 1 AND NOT ranked.taken THEN ranked.clean
          ELSE ranked.clean || '#redacted-' || git_repositories.id
        END,
        updated_at = NOW()
      FROM ranked
      WHERE git_repositories.id = ranked.id
      """,
      [@key_credentials]
    )
  end
end
