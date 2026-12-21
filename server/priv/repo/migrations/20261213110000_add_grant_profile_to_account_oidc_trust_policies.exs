defmodule Tuist.Repo.Migrations.AddGrantProfileToAccountOidcTrustPolicies do
  use Ecto.Migration

  # `wag` policies trust a Workload Identity Provider whose agents exchange
  # Workload Authorization Grants at the token endpoint. Their keys can be
  # discovered from the issuer, so the JWKS URL becomes optional. Existing rows
  # keep the `ci` profile and their JWKS URLs.
  def change do
    alter table(:account_oidc_trust_policies) do
      # A constant default is a metadata-only change on PostgreSQL 11 and later.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :grant_profile, :string, null: false, default: "ci"
      # Only drops NOT NULL: the type stays text, so the table isn't rewritten.
      # excellent_migrations:safety-assured-for-next-line column_type_changed
      modify :jwks_url, :text, null: true, from: {:text, null: false}
    end
  end
end
