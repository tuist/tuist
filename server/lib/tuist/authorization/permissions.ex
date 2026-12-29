defmodule Tuist.Authorization.Permissions do
  @moduledoc """
  The catalog of permissions an organization role can hold, and what each of
  the three preset roles (`admin`, `user`, `viewer`) holds by default.

  Keys reuse the account token scope format (`entity:object:access`), so roles
  and tokens share one vocabulary. The policy in `Tuist.Authorization` checks
  keys through the `permits:` condition; it never checks role names.

  The defaults reproduce what each role could do before roles held
  permissions. Admin always holds every key.
  """

  @all [:admin, :user, :viewer]
  @members [:admin, :user]
  @admin [:admin]

  # {key, area, presets}
  @catalog [
    {"account:organization:read", :organization, @all},
    {"account:organization:write", :organization, @admin},
    {"account:organization:delete", :organization, @admin},
    {"account:images:write", :organization, @admin},
    {"account:luft:write", :organization, @admin},
    {"account:invitations:read", :members, @admin},
    {"account:invitations:write", :members, @admin},
    {"account:members:write", :members, @admin},
    {"account:billing:read", :billing, @admin},
    {"account:billing:write", :billing, @admin},
    {"account:usage:read", :billing, @all},
    {"account:tokens:read", :access, @members},
    {"account:tokens:write", :access, @admin},
    {"account:secrets:read", :access, @admin},
    {"account:secrets:write", :access, @admin},
    {"account:audit_log:read", :access, @admin},
    {"account:authentication:write", :access, @admin},
    {"account:workload_identities:write", :access, @admin},
    {"account:integrations:write", :integrations, @admin},
    {"account:agent_integrations:write", :integrations, @admin},
    {"account:webhooks:write", :integrations, @admin},
    {"account:ai:write", :integrations, @admin},
    {"account:projects:create", :projects, @members},
    {"project:admin:read", :projects, @all},
    {"project:admin:write", :projects, @admin},
    {"project:delete", :projects, @admin},
    {"project:dashboard:read", :insights, @all},
    {"project:builds:read", :insights, @all},
    {"project:builds:write", :insights, @members},
    {"project:tests:read", :insights, @all},
    {"project:tests:write", :insights, @members},
    {"project:runs:read", :insights, @all},
    {"project:runs:read_session", :insights, @members},
    {"project:runs:write", :insights, @members},
    {"project:bundles:read", :insights, @all},
    {"project:bundles:write", :insights, @members},
    {"project:bundles:delete", :insights, @members},
    {"project:previews:read", :insights, @all},
    {"project:previews:write", :insights, @members},
    {"project:previews:delete", :insights, @members},
    {"project:alerts:read", :insights, @all},
    {"project:alerts:write", :insights, @admin},
    {"project:notifications:subscribe", :insights, @all},
    {"account:cache:read", :cache, @all},
    {"account:cache:write", :cache, @members},
    {"project:cache:read", :cache, @all},
    {"project:cache:write", :cache, @members},
    {"account:cache_settings:write", :cache, @admin},
    {"account:runners:read", :runners, @all},
    {"account:runners:write", :runners, @admin},
    {"account:remote_builds:read", :runners, @all},
    {"account:remote_builds:write", :runners, @admin},
    {"account:runners:interactive", :runners, @members},
    {"account:sandboxes:read", :sandboxes, @all},
    {"account:sandboxes:write", :sandboxes, @members},
    {"account:sandboxes:manage", :sandboxes, @members},
    {"account:sandbox_settings:write", :sandboxes, @admin}
  ]

  @keys Enum.map(@catalog, &elem(&1, 0))

  @preset_permissions Map.new(@all, fn preset ->
                        {preset,
                         @catalog
                         |> Enum.filter(fn {_key, _area, presets} -> preset in presets end)
                         |> MapSet.new(&elem(&1, 0))}
                      end)

  @doc "Every permission key in the catalog."
  def keys, do: @keys

  @doc "The catalog entries as `{key, area, presets}`."
  def catalog, do: @catalog

  @doc "The permissions a preset role holds by default."
  def for_preset(preset) when preset in @all, do: Map.fetch!(@preset_permissions, preset)

  @doc "Whether `key` is in the catalog. The policy only uses catalog keys."
  def key?(key), do: key in @keys
end
