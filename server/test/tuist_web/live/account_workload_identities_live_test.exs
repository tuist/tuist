defmodule TuistWeb.AccountWorkloadIdentitiesLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Phoenix.LiveViewTest,
    except: [has_element?: 2, has_element?: 3, form: 2, form: 3, render_change: 1, render_submit: 1]

  alias Phoenix.LiveView.Socket
  alias Tuist.Accounts
  alias Tuist.Authorization
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.AuthenticationSettingsLive
  alias TuistWeb.Components.WorkloadIdentities
  alias TuistWeb.Errors.UnauthorizedError

  @params %{
    "name" => "Production workload",
    "issuer" => "https://oidc.fly.io/example-org",
    "jwks_url" => "https://oidc.fly.io/example-org/.well-known/jwks",
    "audience" => "tuist",
    "claims" => ~s({"org_id":"123","app_id":"456"})
  }

  setup %{organization: organization} do
    %{account: organization.account, params: @params}
  end

  defp path(account), do: ~p"/#{account.name}/settings/authentication"

  # Noora portals render inside templates, outside LiveViewTest's element queries.
  defp has_element?(lv, selector, text \\ nil) do
    elements = lv |> render() |> LazyHTML.from_document() |> LazyHTML.to_tree() |> Floki.find(selector)
    Enum.any?(elements, &(is_nil(text) or String.contains?(Floki.text(&1), text)))
  end

  defp form(lv, "#oidc-trust-policy-form", overrides \\ %{}) do
    params =
      lv
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.to_tree()
      |> Floki.find("#oidc-trust-policy-form input[name], #oidc-trust-policy-form textarea[name]")
      |> Map.new(fn {tag, attrs, _} = input ->
        {attrs |> List.keyfind("name", 0) |> elem(1),
         if(tag == "textarea",
           do: Floki.text(input),
           else: attrs |> List.keyfind("value", 0, {"value", ""}) |> elem(1)
         )}
      end)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(overrides, fn _key, current, changed -> Map.merge(current, changed) end)

    {lv, params}
  end

  defp render_change({lv, params}), do: render_change(lv, "change_oidc_trust_policy", params)
  defp render_submit({lv, params}), do: render_submit(lv, "create_oidc_trust_policy", params)

  defp open(%{conn: conn, account: account}) do
    {:ok, lv, _} = live(conn, path(account))
    lv
  end

  defp submit(lv, params), do: lv |> form("#oidc-trust-policy-form", %{"oidc_trust_policy" => params}) |> render_submit()
  defp select_template(lv, template), do: render_hook(lv, "select_oidc_template", %{"value" => [template]})

  defp fill_fly(lv, overrides \\ %{}) do
    values =
      Map.merge(%{"organization_slug" => "example-org", "organization_id" => "123", "application_id" => "456"}, overrides)

    lv |> form("#oidc-trust-policy-form", %{"fly_template" => values}) |> render_change()
  end

  test "offers creation in a Noora modal instead of an inline configuration switch", context do
    {:ok, lv, _} = live(context.conn, path(context.account))

    assert has_element?(lv, "#oidc-trust-policy-modal[phx-hook=NooraModal]")
    assert has_element?(lv, "#oidc-add-trust-policy[data-part=trigger]", "Add trust policy")
    refute has_element?(lv, "#oidc-configuration-toggle")
    refute has_element?(lv, "#oidc-trust-policies > [data-part=content]")

    html = lv |> render() |> Floki.parse_document!()

    assert [_] =
             Floki.find(
               html,
               "#oidc-trust-policy-modal-portal form#oidc-trust-policy-form[phx-change=change_oidc_trust_policy][phx-submit=create_oidc_trust_policy]"
             )

    assert [] = Accounts.list_oidc_trust_policies(context.account)
  end

  test "places the workload section below SCIM", context do
    lv = open(context)
    assert has_element?(lv, "#sso-form + [data-part=scim-card] + #account-workload-identities")

    assert has_element?(
             lv,
             "[data-part=heading] > #oidc-workload-title",
             "Workload identities"
           )
  end

  test "SSO changes retain malformed policy drafts and helper overrides", context do
    lv = open(context)
    select_template(lv, "fly")
    fill_fly(lv)
    params = Map.put(context.params, "claims", "{unfinished-workload-draft")
    lv |> form("#oidc-trust-policy-form", %{"oidc_trust_policy" => params}) |> render_change()
    render_hook(lv, "toggle_sso", %{})
    render_hook(lv, "select_provider", %{"value" => ["okta"]})

    assert has_element?(lv, "#oidc-trust-policy-claims", params["claims"])
    assert has_element?(lv, "#oidc-fly-organization-slug[value='example-org']")
    assert has_element?(lv, "#oidc-template-overrides")
    assert has_element?(lv, "[data-part=advanced][open]")
    assert has_element?(lv, "#sso-provider-select", "Okta")

    submit(lv, params)
    refute_push_event(lv, "close-modal", %{id: "oidc-trust-policy-modal"})
    assert has_element?(lv, "#oidc-trust-policy-form", "Claims must be valid JSON.")

    render_hook(lv, "dismiss_oidc_trust_policy", %{})
    assert_push_event(lv, "close-modal", %{id: "oidc-trust-policy-modal"})
    assert has_element?(lv, "#oidc-trust-policy-claims", params["claims"])
    assert has_element?(lv, "#oidc-trust-policy-form", "Claims must be valid JSON.")
  end

  test "saving closes creation while saved identities, grants, setup and removal remain available", context do
    lv = open(context)
    submit(lv, context.params)
    assert [policy] = Accounts.list_oidc_trust_policies(context.account)
    assert_push_event(lv, "close-modal", %{id: "oidc-trust-policy-modal"})
    assert has_element?(lv, "#oidc-add-trust-policy", "Add trust policy")
    assert has_element?(lv, "#oidc-template-select-custom", "Custom provider")
    {_, %{"oidc_trust_policy" => %{"name" => "", "claims" => ""}}} = form(lv, "#oidc-trust-policy-form")
    assert has_element?(lv, "#oidc-trust-policy-cards #oidc-trust-policy-#{policy.id}", policy.name)

    assert has_element?(
             lv,
             "#oidc-trust-policy-#{policy.id} [data-scope=account]",
             "all current and future projects"
           )

    assert has_element?(lv, "#oidc-workload-guide", "Set up workload authentication")
    refute has_element?(lv, "#oidc-workload-setup")
    assert [^policy] = Accounts.list_oidc_trust_policies(context.account)

    {:ok, reloaded, _} = live(context.conn, path(context.account))
    refute_push_event(reloaded, "open-modal", %{id: "oidc-trust-policy-modal"})
    assert has_element?(reloaded, "#oidc-trust-policy-#{policy.id}")
    assert has_element?(reloaded, "#oidc-workload-guide")
    reloaded |> element("#oidc-trust-policy-#{policy.id} [phx-click=delete_oidc_trust_policy]") |> render_click()
    assert [] = Accounts.list_oidc_trust_policies(context.account)
    assert has_element?(reloaded, "#oidc-add-trust-policy")

    {:ok, empty, _} = live(context.conn, path(context.account))
    assert has_element?(empty, "#oidc-add-trust-policy")
    refute_push_event(empty, "open-modal", %{id: "oidc-trust-policy-modal"})
  end

  test "lives under account Authentication and defaults to manual account-wide configuration", context do
    lv = open(context)
    assert has_element?(lv, "#account-workload-identities")
    assert has_element?(lv, ".noora-tab-menu-horizontal-item[data-selected]", "Authentication")
    assert has_element?(lv, "[data-part=sso-card]")
    assert has_element?(lv, "[data-part=scim-card]")
    assert has_element?(lv, "#oidc-trust-policies", "Workload identities")
    refute has_element?(lv, ".noora-tab-menu-horizontal-item", "Workload identities")
    refute has_element?(lv, ".noora-tab-menu-horizontal-item", "Single Sign-On")
    assert has_element?(lv, "#oidc-template-select-custom", "Custom provider")
    assert has_element?(lv, "#oidc-trust-policy-claims-container[phx-hook=JSONInput]")
    assert has_element?(lv, "#oidc-trust-policy-claims[maxlength='8192']")
    refute has_element?(lv, "#oidc-projects")
    assert has_element?(lv, "[data-part=subtitle]", "all current and future projects in this account")
    refute has_element?(lv, "#oidc-trust-policy-cards")

    assert has_element?(
             lv,
             "#oidc-workload-guide[href='/en/docs/guides/server/authentication#workload-identity-trust-policies']"
           )

    assert page_title(lv) == "Authentication · #{context.account.name} · Tuist"
  end

  test "is part of account Authentication and absent from project settings", %{
    conn: conn,
    account: account,
    project: project
  } do
    {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/authentication")
    assert has_element?(lv, "#oidc-trust-policy-form")

    for tab <- ["", "/notifications", "/bundles"] do
      {:ok, settings, _} = live(conn, "/#{account.name}/#{project.name}/settings#{tab}")
      refute has_element?(settings, "#oidc-trust-policy-form")
      refute has_element?(settings, "a[href='/#{account.name}/#{project.name}/settings/authentication']")
    end
  end

  test "old workload links redirect to the section on the single Authentication page", %{conn: conn, account: account} do
    assert {:error, {:live_redirect, %{to: destination}}} =
             live(conn, ~p"/#{account.name}/settings/authentication/workload-identities")

    assert destination == ~p"/#{account.name}/settings/authentication#oidc-trust-policies"
  end

  test "preserves independent SSO and workload drafts on the same page", context do
    lv = open(context)
    render_hook(lv, "toggle_sso", %{})
    render_hook(lv, "select_provider", %{"value" => ["okta"]})

    lv
    |> form("#oidc-trust-policy-form", %{
      "oidc_trust_policy" => Map.put(context.params, "claims", "{unfinished-workload-draft")
    })
    |> render_change()

    assert has_element?(lv, "#sso-provider-select", "Okta")
    render_hook(lv, "toggle_sso", %{})
    assert has_element?(lv, "#oidc-trust-policy-claims", "{unfinished-workload-draft")
    assert has_element?(lv, "input[name='oidc_trust_policy[name]'][value='Production workload']")
  end

  test "personal accounts can manage workload identities before creating projects and without SSO", %{conn: conn} do
    user = AccountsFixtures.personal_user_fixture()
    conn = conn |> log_in_user(user) |> assign(:selected_account, user.account)
    {:ok, lv, _} = live(conn, path(user.account))
    assert has_element?(lv, "#oidc-add-trust-policy", "Add trust policy")
    refute has_element?(lv, "#oidc-projects")
    refute has_element?(lv, "#sso-form")
    submit(lv, @params)
    assert [%{account_id: id}] = Accounts.list_oidc_trust_policies(user.account)
    assert id == user.account.id
  end

  test "one account identity displays its account-wide scope and points to setup documentation", context do
    lv = open(context)
    submit(lv, context.params)
    assert [policy] = Accounts.list_oidc_trust_policies(context.account)
    assert policy.account_id == context.account.id

    assert has_element?(
             lv,
             "#oidc-trust-policy-#{policy.id} [data-scope=account]",
             "all current and future projects"
           )

    assert has_element?(lv, "#oidc-workload-guide", "Set up workload authentication")
    refute has_element?(lv, "#oidc-workload-setup")
    lv |> element("#oidc-trust-policy-#{policy.id} [phx-click=delete_oidc_trust_policy]") |> render_click()
    assert [] = Accounts.list_oidc_trust_policies(context.account)
  end

  test "lists multiple identities as named cards with visible details and individual removal", context do
    lv = open(context)
    submit(lv, Map.put(context.params, "name", "First identity"))
    submit(lv, Map.put(context.params, "name", "Second identity"))
    assert [first, second] = Accounts.list_oidc_trust_policies(context.account)
    refute has_element?(lv, "#oidc-trust-policies-table")
    refute has_element?(lv, "#oidc-trust-policy-cards [data-part=expand-toggle]")

    for policy <- [first, second] do
      assert has_element?(
               lv,
               "article#oidc-trust-policy-#{policy.id}[aria-labelledby='oidc-trust-policy-#{policy.id}-title']"
             )

      assert has_element?(lv, "#oidc-trust-policy-#{policy.id}-title", policy.name)
      assert has_element?(lv, "#oidc-trust-policy-#{policy.id} [data-part=policy-title] .noora-badge", "OIDC")

      refute has_element?(lv, "#oidc-trust-policy-#{policy.id} .tuist-resource-card-background")

      assert has_element?(lv, "#oidc-trust-policy-#{policy.id} [data-field=issuer] dd", policy.issuer)
      assert has_element?(lv, "#oidc-trust-policy-#{policy.id} [data-field=jwks] dd", policy.jwks_url)
      assert has_element?(lv, "#oidc-trust-policy-#{policy.id} [data-field=audience] dd", policy.audience)

      assert has_element?(
               lv,
               "#oidc-trust-policy-#{policy.id} time[datetime='#{DateTime.to_iso8601(policy.inserted_at)}']",
               "Created"
             )

      claims =
        lv
        |> element("#oidc-trust-policy-#{policy.id} pre")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.text()
        |> JSON.decode!()

      assert claims == policy.claims

      assert has_element?(
               lv,
               "#oidc-trust-policy-#{policy.id} [phx-click=delete_oidc_trust_policy][aria-label='Remove #{policy.name}']"
             )
    end

    lv
    |> form("#oidc-trust-policy-form", %{"oidc_trust_policy" => Map.put(context.params, "claims", "{unfinished")})
    |> render_change()

    lv |> element("#oidc-trust-policy-#{first.id} [phx-click=delete_oidc_trust_policy]") |> render_click()
    refute has_element?(lv, "#oidc-trust-policy-#{first.id}")
    assert has_element?(lv, "#oidc-trust-policy-#{second.id}")
    assert has_element?(lv, "#oidc-trust-policy-claims", "{unfinished")
    assert [%{id: remaining_id}] = Accounts.list_oidc_trust_policies(context.account)
    assert remaining_id == second.id
  end

  test "card claims preserve JSON types and escape workload-controlled text", context do
    lv = open(context)
    claims = %{"sub" => "<script>not executable</script>", "app_id" => 42, "protected" => true}
    submit(lv, %{context.params | "name" => "Production & staging", "claims" => JSON.encode!(claims)})
    assert [policy] = Accounts.list_oidc_trust_policies(context.account)
    assert has_element?(lv, "#oidc-trust-policy-#{policy.id}-title", "Production & staging")
    refute has_element?(lv, "#oidc-trust-policy-cards script")

    displayed =
      lv
      |> element("#oidc-trust-policy-#{policy.id} pre")
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.text()
      |> JSON.decode!()

    assert displayed == claims
  end

  test "obsolete project and forged account parameters cannot change the owning account", context do
    foreign = ProjectsFixtures.project_fixture(preload: [:account])
    lv = open(context)
    attrs = Map.merge(context.params, %{"project_ids" => [to_string(foreign.id)], "account_id" => foreign.account_id})
    render_submit(lv, "create_oidc_trust_policy", %{"oidc_trust_policy" => attrs})
    assert [policy] = Accounts.list_oidc_trust_policies(context.account)
    assert policy.account_id == context.account.id
    assert [] = Accounts.list_oidc_trust_policies(foreign.account)
  end

  test "Fly template creates an account-wide identity with editable string-valued claims", context do
    lv = open(context)
    select_template(lv, "fly")
    fill_fly(lv)
    assert has_element?(lv, "[data-part=advanced]:not([open])")
    assert has_element?(lv, "#oidc_trust_policy_issuer[value='https://oidc.fly.io/example-org']")
    lv |> form("#oidc-trust-policy-form") |> render_submit()
    assert [policy] = Accounts.list_oidc_trust_policies(context.account)
    assert policy.claims === %{"org_id" => "123", "app_id" => "456"}
    assert policy.account_id == context.account.id
    assert has_element?(lv, "#oidc-template-select-custom", "Custom provider")
    refute has_element?(lv, "#oidc-projects")
  end

  test "agent platform template creates a read-only workload authorization grant identity", context do
    {:ok, lv, _} = live(context.conn, path(context.account))
    select_template(lv, "wag")

    assert has_element?(lv, "#oidc-wag-fields")
    refute has_element?(lv, "#oidc-trust-policy-form input[name='oidc_trust_policy[jwks_url]']")
    refute has_element?(lv, "#oidc-trust-policy-form input[name='oidc_trust_policy[audience]']")

    # A blank claims field no longer trusts every agent of the issuer.
    submit(lv, %{
      "name" => "Claude Managed Agents",
      "issuer" => "https://identity.anthropic.com/issuers/iss_abc",
      "claims" => ""
    })

    assert Accounts.list_oidc_trust_policies(context.account) == []
    assert render(lv) =~ "Add at least one claim the agent platform signs"

    submit(lv, %{
      "name" => "Claude Managed Agents",
      "issuer" => "https://identity.anthropic.com/issuers/iss_abc",
      "claims" => ~s({"tenant": "iss_abc"})
    })

    assert [policy] = Accounts.list_oidc_trust_policies(context.account)
    assert policy.grant_profile == :wag
    assert policy.claims == %{"tenant" => "iss_abc"}
    assert policy.jwks_url == nil
    assert has_element?(lv, "#oidc-trust-policy-#{policy.id}", "WAG")
    assert has_element?(lv, "#oidc-trust-policy-#{policy.id}", "read-only, through the MCP server")
    refute has_element?(lv, "#oidc-trust-policy-#{policy.id} [data-field=jwks]")
  end

  test "helper edits and queued stale events never restore obsolete generated identity values", context do
    lv = open(context)
    select_template(lv, "fly")
    fill_fly(lv)
    fill_fly(lv, %{"organization_slug" => "another-org", "application_id" => "789"})
    assert has_element?(lv, "#oidc-trust-policy-claims", ~s("app_id":"789"))

    render_change(lv, "change_oidc_trust_policy", %{
      "_target" => ["fly_template", "organization_slug"],
      "oidc_trust_policy" => Map.put(context.params, "name", "Fly.io Machines"),
      "fly_template" => %{"organization_slug" => "latest-org", "organization_id" => "123", "application_id" => "456"}
    })

    assert has_element?(lv, "#oidc_trust_policy_issuer[value='https://oidc.fly.io/latest-org']")

    render_change(lv, "change_oidc_trust_policy", %{
      "_target" => ["oidc_trust_policy", "name"],
      "oidc_trust_policy" => Map.put(context.params, "name", "My deployment"),
      "fly_template" => %{"organization_slug" => "latest-org", "organization_id" => "123", "application_id" => "456"}
    })

    assert has_element?(lv, "#oidc_trust_policy_name[value='My deployment']")
    assert has_element?(lv, "#oidc_trust_policy_issuer[value='https://oidc.fly.io/latest-org']")
    fill_fly(lv, %{"organization_slug" => "", "application_id" => ""})
    lv |> form("#oidc-trust-policy-form") |> render_submit()
    assert [] = Accounts.list_oidc_trust_policies(context.account)
  end

  test "manual drafts survive template switches with visible overrides", context do
    lv = open(context)

    params = %{
      context.params
      | "issuer" => "https://custom.example",
        "jwks_url" => "https://custom.example/keys",
        "claims" => ~s({"sub":"deployment"})
    }

    lv |> form("#oidc-trust-policy-form", %{"oidc_trust_policy" => params}) |> render_change()
    select_template(lv, "fly")
    fill_fly(lv)
    select_template(lv, "custom")
    select_template(lv, "fly")
    assert has_element?(lv, "#oidc-template-overrides", "Your manual changes override this template.")
    assert has_element?(lv, "[data-part=advanced][open] #oidc-trust-policy-claims", params["claims"])
    lv |> form("#oidc-trust-policy-form") |> render_submit()
    assert [policy] = Accounts.list_oidc_trust_policies(context.account)
    assert policy.issuer == params["issuer"]
    assert policy.claims == %{"sub" => "deployment"}
  end

  test "matching helpers clear override warnings and visible name/audience edits do not warn", context do
    lv = open(context)
    select_template(lv, "fly")
    fill_fly(lv)

    lv
    |> form("#oidc-trust-policy-form", %{"oidc_trust_policy" => %{"issuer" => "https://oidc.fly.io/another-org"}})
    |> render_change()

    assert has_element?(lv, "#oidc-template-overrides")
    fill_fly(lv, %{"organization_slug" => "another-org"})
    refute has_element?(lv, "#oidc-template-overrides")

    lv
    |> form("#oidc-trust-policy-form", %{"oidc_trust_policy" => %{"name" => "Deployment", "audience" => "custom"}})
    |> render_change()

    refute has_element?(lv, "#oidc-template-overrides")
  end

  test "invalid helpers and unknown templates never create identities", context do
    lv = open(context)
    select_template(lv, "unknown")
    refute has_element?(lv, "#oidc-fly-template")
    select_template(lv, "fly")

    for invalid <- [
          %{"organization_slug" => "../another"},
          %{"organization_slug" => "org?query"},
          %{"organization_id" => "name"},
          %{"application_id" => "1.2"},
          %{"application_id" => String.duplicate("1", 256)}
        ] do
      fill_fly(lv, invalid)
      lv |> form("#oidc-trust-policy-form") |> render_submit()
      assert has_element?(lv, "#oidc-trust-policy-form", "Enter a valid Fly.io organization slug")
      assert [] = Accounts.list_oidc_trust_policies(context.account)
    end
  end

  test "malformed JSON preserves the draft and expands Advanced", context do
    lv = open(context)
    select_template(lv, "fly")
    fill_fly(lv)
    submit(lv, Map.put(context.params, "claims", ~s({"sub":"unfinished",})))
    assert has_element?(lv, "[data-part=advanced][open]", "Claims must be valid JSON.")
    assert has_element?(lv, "#oidc-trust-policy-claims", ~s({"sub":"unfinished",}))
    assert [] = Accounts.list_oidc_trust_policies(context.account)
  end

  test "JSON editing preserves scalar types and safely highlights changes", context do
    lv = open(context)
    params = Map.put(context.params, "claims", ~s({"project_id":42,"protected":true}))
    lv |> form("#oidc-trust-policy-form", %{"oidc_trust_policy" => params}) |> render_change()
    assert has_element?(lv, ".json-input .number", "42")
    assert has_element?(lv, ".json-input .boolean", "true")
    submit(lv, params)
    assert [%{claims: %{"project_id" => 42, "protected" => true}}] = Accounts.list_oidc_trust_policies(context.account)
  end

  test "rejects oversized, non-object, nested and reserved claims", context do
    lv = open(context)

    for claims <- [
          String.duplicate(" ", 8193),
          ~s(["sub"]),
          "null",
          "{}",
          ~s({"sub":["x"]}),
          ~s({"iss":"https://example.com"})
        ] do
      render_submit(lv, "create_oidc_trust_policy", %{"oidc_trust_policy" => Map.put(context.params, "claims", claims)})
      assert has_element?(lv, ".noora-text-area[data-error]")
      assert [] = Accounts.list_oidc_trust_policies(context.account)
    end
  end

  test "renders the account policy limit inline", context do
    for i <- 1..20 do
      Accounts.create_oidc_trust_policy(context.account, %{
        name: "Policy #{i}",
        issuer: @params["issuer"],
        jwks_url: @params["jwks_url"],
        claims: %{"sub" => "#{i}"}
      })
    end

    lv = open(context)
    submit(lv, context.params)
    assert has_element?(lv, "#oidc-trust-policy-form", "cannot exceed 20 trust policies per account")
    assert length(Accounts.list_oidc_trust_policies(context.account)) == 20
  end

  test "deletion cannot cross account boundaries and malformed IDs are harmless", context do
    foreign = ProjectsFixtures.project_fixture(preload: [:account])

    {:ok, policy} =
      Accounts.create_oidc_trust_policy(foreign.account, %{
        name: "Foreign",
        issuer: @params["issuer"],
        jwks_url: @params["jwks_url"],
        claims: %{"sub" => "foreign"}
      })

    lv = open(context)

    for id <- [to_string(policy.id), "not-an-id"] do
      render_click(lv, "delete_oidc_trust_policy", %{"policy-id" => id})
      assert has_element?(lv, "#oidc-trust-policy-form")
    end

    assert [%{id: id}] = Accounts.list_oidc_trust_policies(foreign.account)
    assert id == policy.id
  end

  test "requires account-update permission on mount and both mutations against a fresh account", context do
    socket = %Socket{assigns: %{selected_account: %{context.account | name: "stale"}, current_user: context.user}}

    expect(Authorization, :authorize, 3, fn :account_workload_identities_update, user, account ->
      assert user.id == context.user.id
      assert account.name == context.account.name
      {:error, :forbidden}
    end)

    reject(&Accounts.create_oidc_trust_policy/2)
    reject(&Accounts.delete_oidc_trust_policy/2)
    assert_raise UnauthorizedError, fn -> WorkloadIdentities.initialize(socket) end

    for {event, params} <- [
          {"create_oidc_trust_policy", %{"oidc_trust_policy" => context.params}},
          {"delete_oidc_trust_policy", %{"policy-id" => "1"}}
        ] do
      assert_raise UnauthorizedError, fn -> AuthenticationSettingsLive.handle_event(event, params, socket) end
    end
  end

  test "an administrator demoted with the page open cannot create an identity", context do
    lv = open(context)

    {:ok, _} =
      Accounts.update_user_role_in_organization(context.user, context.organization, :viewer,
        enforce_last_admin: false,
        may_change_admins: true
      )

    Process.flag(:trap_exit, true)
    assert catch_exit(submit(lv, context.params))
    assert [] = Accounts.list_oidc_trust_policies(context.account)
  end
end
