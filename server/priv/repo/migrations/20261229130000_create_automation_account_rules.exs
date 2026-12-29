defmodule Tuist.Repo.Migrations.CreateAutomationAccountRules do
  use Ecto.Migration

  def change do
    create table(:automation_account_rules, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :all_projects, :boolean, null: false
      add :name, :string, null: false
      add :enabled, :boolean, null: false
      add :monitor_type, :string, null: false
      add :trigger_config, :map, null: false
      add :cadence, :string, null: false
      add :trigger_actions, {:array, :map}, null: false
      add :recovery_enabled, :boolean, null: false
      add :recovery_config, :map, null: false
      add :recovery_actions, {:array, :map}, null: false
      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:automation_account_rules, [:account_id])

    alter table(:automation_alerts) do
      add :account_rule_id,
          references(:automation_account_rules,
            type: :uuid,
            on_delete: :delete_all,
            validate: false
          )
    end

    # Transfers aren't routed through Projects.update_project. Cover them and
    # both insert paths here, including old replicas during a rolling upgrade.
    # The account lock is also taken before enumerating projects in AccountRules.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      """
      CREATE FUNCTION bind_project_automations() RETURNS trigger LANGUAGE plpgsql AS $$
      DECLARE
        rule automation_account_rules;
        binding_id uuid;
      BEGIN
        IF TG_OP = 'UPDATE' THEN
          IF OLD.account_id = NEW.account_id THEN RETURN NEW; END IF;
          PERFORM id FROM accounts WHERE id IN (OLD.account_id, NEW.account_id) ORDER BY id FOR NO KEY UPDATE;
          DELETE FROM automation_alerts WHERE project_id = NEW.id AND account_rule_id IS NOT NULL;
        ELSE
          PERFORM id FROM accounts WHERE id = NEW.account_id FOR NO KEY UPDATE;
        END IF;

        FOR rule IN SELECT * FROM automation_account_rules WHERE account_id = NEW.account_id AND all_projects LOOP
          INSERT INTO automation_alerts (
            id, project_id, account_rule_id, name, enabled, monitor_type, trigger_config, cadence,
            trigger_actions, recovery_enabled, recovery_config, recovery_actions, inserted_at, updated_at
          ) VALUES (
            gen_random_uuid(), NEW.id, rule.id, rule.name, rule.enabled, rule.monitor_type, rule.trigger_config,
            rule.cadence, rule.trigger_actions, rule.recovery_enabled, rule.recovery_config, rule.recovery_actions, now(), now()
          ) RETURNING id INTO binding_id;

          INSERT INTO automation_alert_revisions (id, automation_alert_id, event, snapshot, inserted_at)
          VALUES (gen_random_uuid(), binding_id, 'created',
            (to_jsonb(rule) - ARRAY['id','account_id','all_projects','inserted_at','updated_at']) ||
            jsonb_build_object(
              'trigger_actions', ARRAY(SELECT a - 'webhook_url_encrypted' FROM unnest(rule.trigger_actions) a),
              'recovery_actions', ARRAY(SELECT a - 'webhook_url_encrypted' FROM unnest(rule.recovery_actions) a)
            ), now());
        END LOOP;
        RETURN NEW;
      END $$
      """,
      "DROP FUNCTION bind_project_automations()"
    )

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      """
      CREATE TRIGGER bind_project_automations AFTER INSERT OR UPDATE OF account_id ON projects
      FOR EACH ROW EXECUTE FUNCTION bind_project_automations()
      """,
      "DROP TRIGGER bind_project_automations ON projects"
    )
  end
end
