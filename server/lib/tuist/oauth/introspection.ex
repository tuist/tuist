defmodule Tuist.OAuth.Introspection do
  @moduledoc false

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authentication
  alias Tuist.Cache
  alias Tuist.CacheGuardian
  alias Tuist.Projects.Project

  @cache_token_type "cache"

  @doc """
  Unconstrained introspection for the Tuist-operated control-plane client.

  Every managed cache node authenticates as that client, so the response is not
  narrowed to one tenant: it serves them all.
  """
  def token_response(token) do
    case subject(token) do
      nil -> cache_token_response(token)
      subject -> active_response(subject, Cache.cache_grants(subject), nil)
    end
  end

  @doc """
  Tenant-scoped introspection for self-hosted Kura nodes.

  The response is constrained to `account`: only grants for that account's own
  handle and its projects survive. A token with no grant touching the account
  is reported as inactive, so a customer's node cannot learn anything about, or
  serve, another tenant's tokens.
  """
  def token_response(token, %Account{} = account) do
    case subject(token) do
      nil ->
        cache_token_response(token, account)

      subject ->
        grants = scope_grants_to_account(Cache.cache_grants(subject), account)

        if grants_present?(grants) do
          active_response(subject, grants, account)
        else
          %{active: false}
        end
    end
  end

  # A cache token cannot resolve to a subject. Guardian refuses it on purpose, so
  # that a token minted to reach the cache can never act as an API credential.
  # It carries the grants it was minted with, though, so it can be answered from
  # itself. Verifying it here keeps that refusal intact: nothing about this makes
  # a cache token resolvable anywhere else.
  #
  # How a node is told what one of these tokens may reach whenever it cannot
  # read the token itself: it was given no key, or the key it holds is not the
  # one this was signed with. A node is never given the key that signs API
  # credentials, only the public half of the dedicated cache-token pair, so
  # there is always a token shape that arrives here. Without an answer, a node
  # reports every exchanged token inactive and denies the request.
  defp cache_token_response(token) do
    case verified_cache_token(token) do
      {:ok, claims, grants} -> cache_token_active(claims, grants, nil)
      :error -> %{active: false}
    end
  end

  defp cache_token_response(token, %Account{} = account) do
    case verified_cache_token(token) do
      {:ok, claims, grants} ->
        case scoped_or_empty(grants, account) do
          :empty -> payment_required_or_inactive(claims, account)
          scoped -> cache_token_active(claims, scoped, account)
        end

      :error ->
        %{active: false}
    end
  end

  # A token whose grants went empty because the account exhausted its plan still
  # has something to say. Reporting it inactive would have the node answer 401,
  # losing the only thing that tells the caller what to do about it.
  defp payment_required_or_inactive(claims, %Account{name: name} = account) do
    handles = Map.get(claims, "cache_payment_required", [])
    handle = String.downcase(name)

    if Enum.any?(handles, &(String.downcase(&1) == handle)) do
      cache_token_active(claims, empty_grants(), account)
    else
      %{active: false}
    end
  end

  defp empty_grants do
    bucket = %{"read" => [], "write" => [], "clean" => false}
    %{"account" => bucket, "project" => bucket}
  end

  # A token claiming to be a cache token never resolves to a subject: Guardian
  # refuses its type and no stored credential is a JWT. Skipping those lookups
  # leaves only its signature to verify, so the answer is unchanged.
  defp subject(token) do
    if cache_token_type?(token), do: nil, else: Authentication.authenticated_subject(token)
  end

  defp cache_token_type?(token) do
    match?(%JOSE.JWT{fields: %{"typ" => @cache_token_type}}, JOSE.JWT.peek_payload(token))
  rescue
    _ -> false
  end

  defp verified_cache_token(token) do
    Enum.find_value(cache_token_verifiers(), :error, fn verifier ->
      case verifier.decode_and_verify(token, %{"typ" => @cache_token_type}) do
        {:ok, %{"cache_grants" => grants} = claims} -> {:ok, claims, grants}
        _ -> nil
      end
    end)
  end

  # Both keys answer while a deployment is moving between them. A cache token
  # outlives the deploy that minted it, so the key it was signed with has to
  # keep answering for its whole lifetime or every build holding one is cut off
  # mid-flight.
  defp cache_token_verifiers do
    if CacheGuardian.configured?() do
      [CacheGuardian, Tuist.Guardian]
    else
      [Tuist.Guardian]
    end
  end

  # `principal_kind` is omitted: the claims do not record what the token was
  # minted for, and a node treats its absence as an unnamed subject.
  defp cache_token_active(claims, grants, tenant) do
    %{
      active: true,
      iss: issuer(),
      sub: claims["sub"],
      cache_origin: claims["cache_origin"],
      cache_grants: grants,
      cache_payment_required: claims |> Map.get("cache_payment_required", []) |> scope_handles(tenant),
      cache_payment_failed: claims |> Map.get("cache_payment_failed", []) |> scope_handles(tenant)
    }
  end

  defp scoped_or_empty(grants, account) do
    scoped = scope_grants_to_account(grants, account)
    if grants_present?(scoped), do: scoped, else: :empty
  end

  defp active_response(subject, grants, tenant) do
    refusals = Cache.billing_refusals(subject)

    %{
      active: true,
      iss: issuer(),
      sub: subject_id(subject),
      principal_kind: principal_kind(subject),
      cache_grants: grants,
      cache_payment_required: scope_handles(refusals.payment_required, tenant),
      cache_payment_failed: scope_handles(refusals.payment_failed, tenant)
    }
    |> maybe_put(:scope, scope_string(subject))
    |> maybe_put(:username, username(subject))
  end

  defp scope_grants_to_account(%{"account" => account_bucket, "project" => project_bucket}, %Account{name: name}) do
    handle = String.downcase(name)
    project_prefix = handle <> "/"

    %{
      "account" => keep_matching_bucket(account_bucket, &(String.downcase(&1) == handle)),
      "project" => keep_matching_bucket(project_bucket, &String.starts_with?(String.downcase(&1), project_prefix))
    }
  end

  # `clean` is copied only when present: cache tokens minted before it existed
  # don't carry it, and a node reads a null the same as its absence.
  defp keep_matching_bucket(bucket, predicate) do
    bucket
    |> Map.take(["clean"])
    |> Map.merge(%{
      "read" => keep_matching(bucket["read"], predicate),
      "write" => keep_matching(bucket["write"], predicate)
    })
  end

  defp keep_matching(handles, predicate) when is_list(handles), do: Enum.filter(handles, predicate)
  defp keep_matching(_handles, _predicate), do: []

  # The accounts refused for billing are the subject's across every tenant it
  # reaches. A tenant's node is told only about its own account, the same as
  # the grants, or it would learn the billing status of every other tenant the
  # subject belongs to.
  defp scope_handles(handles, nil), do: handles

  defp scope_handles(handles, %Account{name: name}) do
    handle = String.downcase(name)
    keep_matching(handles, &(String.downcase(&1) == handle))
  end

  defp grants_present?(%{"account" => account_bucket, "project" => project_bucket}) do
    account_bucket["read"] != [] or account_bucket["write"] != [] or
      project_bucket["read"] != [] or project_bucket["write"] != []
  end

  defp subject_id(%User{id: id}), do: to_string(id)
  defp subject_id(%AuthenticatedAccount{personal: true, issued_by: %User{id: id}}), do: to_string(id)
  defp subject_id(%AuthenticatedAccount{account: %Account{id: id}}), do: to_string(id)
  defp subject_id(%Account{id: id}), do: to_string(id)
  defp subject_id(%Project{id: id}), do: to_string(id)

  defp principal_kind(%User{}), do: "user"
  defp principal_kind(%AuthenticatedAccount{personal: true}), do: "user"
  defp principal_kind(%AuthenticatedAccount{}), do: "account"
  defp principal_kind(%Account{}), do: "account"
  defp principal_kind(%Project{}), do: "project"

  defp username(%User{email: email}), do: email
  defp username(%AuthenticatedAccount{personal: true}), do: nil
  defp username(%AuthenticatedAccount{account: %Account{name: name}}), do: name
  defp username(%Account{name: name}), do: name

  defp username(%Project{account: %Account{name: account_name}, name: project_name}),
    do: "#{account_name}/#{project_name}"

  defp scope_string(%AuthenticatedAccount{scopes: scopes}) when is_list(scopes) do
    scope_string(scopes)
  end

  defp scope_string(scopes) when is_list(scopes) do
    scopes
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
    |> case do
      "" -> nil
      value -> value
    end
  end

  defp scope_string(%Project{}), do: "project:cache:read project:cache:write"
  defp scope_string(_), do: nil

  defp issuer do
    :tuist
    |> Application.fetch_env!(Tuist.Guardian)
    |> Keyword.fetch!(:issuer)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
