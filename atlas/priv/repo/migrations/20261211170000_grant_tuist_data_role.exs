defmodule Atlas.Repo.Migrations.GrantTuistDataRole do
  use Ecto.Migration

  # The Tuist database and analytics MCP tools moved from `engineering:read`,
  # which every Member holds, to `tuist_data:read`, which no seeded role but
  # Executive holds. This role carries that scope and goes to the three people
  # who used those tools on Tuist's own Atlas, so the deploy that ships the new
  # scope also keeps their access. Executive roles stored before the scope
  # existed do not get it. On any other deployment these users do not exist and
  # only the role is created, for an administrator to assign.
  @grantees ~w(pedro@tuist.dev marek@tuist.dev eduardo.ext@tuist.dev)

  def up do
    %{rows: [[role_id]]} =
      repo().query!(
        """
        INSERT INTO roles (id, name, slug, description, scopes, builtin, inserted_at, updated_at)
        VALUES (gen_random_uuid(), 'Tuist data', 'tuist-data',
                'Read-only SQL and analytics on the production Tuist databases, credentials included.',
                ARRAY['tuist_data:read']::varchar[], false, now(), now())
        ON CONFLICT (slug) DO UPDATE SET updated_at = roles.updated_at
        RETURNING id
        """,
        []
      )

    # Each grant is audited like a role change made from the dashboard.
    repo().query!(
      """
      WITH granted AS (
        INSERT INTO user_roles (user_id, role_id, inserted_at)
        SELECT id, $1, now() FROM users WHERE lower(email) = ANY($2)
        ON CONFLICT DO NOTHING
        RETURNING user_id
      )
      INSERT INTO audit_activities
        (id, action, interface, occurred_at, target_type, target_id, target_label, metadata, inserted_at, updated_at)
      SELECT gen_random_uuid(), 'user.role_granted', 'system', date_trunc('second', now() AT TIME ZONE 'UTC'),
             'user', u.id::text, u.email,
             jsonb_build_object('role', 'tuist-data', 'scopes', jsonb_build_array('tuist_data:read'),
                                'reason', 'Tuist database tools moved to tuist_data:read (TUIST-X11-01)'),
             date_trunc('second', now() AT TIME ZONE 'UTC'), date_trunc('second', now() AT TIME ZONE 'UTC')
      FROM granted g JOIN users u ON u.id = g.user_id
      """,
      [role_id, @grantees]
    )
  end

  def down do
    repo().query!("DELETE FROM roles WHERE slug = 'tuist-data'", [])
  end
end
