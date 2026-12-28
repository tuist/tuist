defmodule Tuist.Repo.Migrations.PinTenantOnClaimlessWagPolicies do
  @moduledoc """
  `wag` trust policies now need at least one platform-signed claim. Policies
  saved without one on a hosted platform that gives each customer its own
  issuer (Claude Managed Agents, camelRun) get `tenant` pinned to that issuer's
  ID, which the platform signs on every grant as the last path segment of
  `iss`, so they admit exactly the agents they admitted before. Any other
  claim-less policy admits nothing until an administrator adds a claim.
  Forward-only: the down migration leaves the pins in place.
  """
  use Ecto.Migration

  def up do
    # A bounded data fix on a small table (at most 20 policies per account).
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    UPDATE account_oidc_trust_policies
    SET claims = jsonb_build_object('tenant', substring(issuer from '/(iss_[A-Za-z0-9]+)$')),
        updated_at = now()
    WHERE grant_profile = 'wag'
      AND (claims IS NULL OR claims = '{}'::jsonb)
      AND (issuer ~ '^https://identity\\.anthropic\\.com/issuers/iss_[A-Za-z0-9]+$'
           OR issuer ~ '^https://run\\.camelai\\.com/v2/issuers/iss_[A-Za-z0-9]+$')
    """)
  end

  def down, do: :ok
end
