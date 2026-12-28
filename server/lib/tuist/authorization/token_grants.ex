defmodule Tuist.Authorization.TokenGrants do
  @moduledoc """
  What a user may put in a token they create.

  Account and project tokens have no user behind them, so nothing checks a role
  when they are used. A member allowed to create tokens may therefore only hand
  out what their own role holds when they create one. Tokens keep what they were
  given: a later change to the role or the creator's membership doesn't alter
  them.

  What a token can do is read from the policy in `Tuist.Authorization`, so a new
  rule for tokens limits their creation too.
  """
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Authorization.Access

  @doc "The scopes in `scopes` that the user may give an account token of `account`. Presets such as `ci` need all of theirs."
  def grantable_scopes(%User{} = user, %Account{} = account, scopes) do
    access = Access.for(user, account)
    requirements = scope_requirements()

    Enum.filter(scopes, fn scope ->
      [scope] |> AccountToken.expand_scopes() |> Enum.all?(&holds?(access, Map.get(requirements, &1, [])))
    end)
  end

  @doc "Whether the user holds everything a project token can do in the project's account."
  def project_token_grantable?(%User{} = user, %Account{} = account) do
    holds?(Access.for(user, account), project_token_requirements())
  end

  defp holds?(access, requirements) do
    Enum.all?(requirements, fn
      :admin -> Access.admin?(access)
      permission -> Access.permits?(access, permission)
    end)
  end

  # Every permission a scope is accepted for. Rules that ask whether the token's
  # issuer is an admin accept any token without an issuer, so creating one takes
  # an admin.
  defp scope_requirements do
    for_result =
      for rule <- Authorization.list_rules(),
          checks <- rule.allow,
          {check, required} when check in [:scopes_permit, :scopes_granted] <- List.wrap(checks) do
        {scope, permission} = if is_binary(required), do: {required, required}, else: required
        {scope, if(:issuer_administers in checks, do: :admin, else: permission)}
      end

    for_result
    |> Enum.uniq()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # A project token has no scopes: it can do each action that accepts one, which
  # takes the permission a user needs for the same action.
  defp project_token_requirements do
    for rule <- Authorization.list_rules(),
        Enum.any?(rule.allow, &(:authenticated_as_project in List.wrap(&1))),
        checks <- rule.allow,
        {:permits, permission} <- List.wrap(checks),
        uniq: true,
        do: permission
  end
end
