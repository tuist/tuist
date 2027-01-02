defmodule Atlas.DashboardSearchTest do
  use Atlas.DataCase, async: true

  import Atlas.AssetsFixtures
  import Atlas.FinanceFixtures
  import Atlas.InsuranceFixtures
  import Atlas.MailboxFixtures
  import Atlas.OrbitFixtures

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.AccountHandle
  alias Atlas.Accounts.Contact
  alias Atlas.Accounts.FeatureInterest
  alias Atlas.Accounts.POCs.POC
  alias Atlas.Agents.Sessions.Session
  alias Atlas.Assets.DataCenter
  alias Atlas.Authorization
  alias Atlas.Automations.Behavior
  alias Atlas.Automations.Revision
  alias Atlas.Automations.Trigger
  alias Atlas.Automations.Workflow
  alias Atlas.DashboardSearch
  alias Atlas.Documents.Document
  alias Atlas.Engineering.Domains.Domain
  alias Atlas.Engineering.Postmortems
  alias Atlas.Engineering.Projects.Project
  alias Atlas.Engineering.Specs
  alias Atlas.GTM.Audience
  alias Atlas.GTM.BlogPostIdea
  alias Atlas.Memory.Node
  alias Atlas.Moodboard.Resource
  alias Atlas.Notes.Note
  alias Atlas.Orbit
  alias Atlas.Repo
  alias Atlas.Tasks.Task

  setup do
    # Unique per test, so nothing another test inserts can match it.
    %{name: "zephyr#{System.unique_integer([:positive])}", user: user_fixture(Authorization.all_scopes())}
  end

  test "finds the records of each section and links to where they open", %{name: name, user: user} do
    account = account!(name)
    day = ~D[2027-01-01]

    records = [
      {"account", account, "/commercial/sales/accounts/:id"},
      {"task", Repo.insert!(%Task{title: name, assignee_id: user.id}), "/tasks?q=#{name}"},
      {"poc", Repo.insert!(%POC{title: name, account_id: account.id, starts_on: day, ends_on: day}),
       "/commercial/sales/pocs/:id"},
      {"feature-interest", Repo.insert!(%FeatureInterest{title: name, canonical_title: name}),
       "/commercial/sales/feature-interests/:id"},
      {"support", insert_support_thread!(%{subject: name}), "/commercial/support/:id"},
      {"content", Repo.insert!(%BlogPostIdea{title: name, description: "An idea"}), "/commercial/gtm/content/:id"},
      {"audience", Repo.insert!(%Audience{name: name, slug: name}), "/outbound/email/audiences/:id"},
      {"project", Repo.insert!(%Project{name: name}), "/engineering/projects/:id"},
      {"domain", Repo.insert!(%Domain{name: name}), "/engineering/domains/:id"},
      {"hardware", insert_asset!(%{name: name}), "/operations/hardware/:id"},
      {"data-center", Repo.insert!(%DataCenter{name: name, provider: "Host"}), "/operations/hardware/data-centers/:id"},
      {"insurance", insert_policy!(%{provider: name}), "/operations/hardware/insurance/:id"},
      {"document", document!(name), "/library/documents/:id"},
      {"note", Repo.insert!(%Note{title: name, content: "Body", created_by_id: user.id}), "/library/notes/:id"},
      {"moodboard", Repo.insert!(%Resource{title: name, created_by_id: user.id}), "/library/moodboard/:id"},
      {"behavior", Repo.insert!(%Behavior{name: name, type: "http", created_by_id: user.id}),
       "/automation/behaviors?config_q=#{name}"},
      {"session", Repo.insert!(%Session{agent: name, prompt: "Prompt", started_at: DateTime.utc_now()}),
       "/admin/sessions/:id"}
    ]

    insert_finance_transaction!(insert_finance_account!(insert_finance_source!()), %{counterparty_name: name})
    {:ok, spec} = Specs.create_spec(%{title: "Stored title", body: "Intro\n# #{name} plan\n"}, user)
    {:ok, postmortem} = Postmortems.publish_postmortem(%{body: "# #{name} outage\n\nDetails"}, user)

    for {type, record, path} <- records do
      path = String.replace(path, ":id", record.id)
      assert [%{type: ^type, path: ^path}] = find(user, "is:#{type} #{name}")
    end

    assert [%{title: ^name, path: path}] = find(user, "is:transaction #{name}")
    assert path == "/commercial/finance?search=#{name}"

    assert [%{title: title, path: path}] = find(user, "is:spec #{name}")
    assert {title, path} == {"#{name} plan", "/engineering/specs/#{spec.number}"}

    assert [%{title: title, path: path}] = find(user, "is:postmortem #{name}")
    assert {title, path} == {"#{name} outage", "/engineering/postmortems/#{postmortem.number}"}

    found = user |> find(name) |> MapSet.new(& &1.type)
    assert MapSet.subset?(MapSet.new(records, &elem(&1, 0)), found)
  end

  test "every type can be searched, and only with the scope its page needs", %{name: name, user: user} do
    for type <- DashboardSearch.types(Authorization.all_scopes()) do
      assert {:ok, %{results: [], unavailable: []}} = DashboardSearch.search(user, "is:#{type} #{name}")
    end

    document!(name)
    insert_finance_transaction!(insert_finance_account!(insert_finance_source!()), %{counterparty_name: name})
    account!(name)
    signed_in = user_fixture()

    assert [%{type: "account"}] = find(signed_in, name)
    assert {:error, :invalid_query} = DashboardSearch.search(signed_in, "is:document #{name}")
    assert [%{type: "document"}] = find(user_fixture(["documents:read"]), "is:document #{name}")
  end

  test "leaves out what the section itself hides", %{name: name, user: user} do
    Repo.insert!(%{account_struct(name) | not_an_account_at: DateTime.truncate(DateTime.utc_now(), :second)})
    Repo.insert!(%Node{kind: :fact, body: "#{name} forgotten", forgotten: true})
    Repo.insert!(%Node{kind: :fact, body: "#{name} proposed", confirmation: :pending})
    {:ok, thread, :created} = Orbit.create_private(user, %{"request_id" => Ecto.UUID.generate()})
    thread |> Ecto.Changeset.change(title: name) |> Repo.update!()

    assert [%{type: "thread", path: path}] = find(user, name)
    assert path == "/orbit/#{thread.id}"
    # Administrators can't find other people's private threads either.
    assert [] = find(user_fixture(Authorization.all_scopes()), name)
  end

  test "workflows and their triggers need the scopes of the domains they read", %{name: name, user: user} do
    workflow = Repo.insert!(%Workflow{name: name, source: "{}", created_by_id: user.id})

    revision =
      Repo.insert!(%Revision{
        workflow_id: workflow.id,
        published_by_id: user.id,
        number: 1,
        plan: %{"read_permissions" => ["finance:read"]},
        source: "{}",
        language: "json",
        input_schema: %{}
      })

    workflow |> Ecto.Changeset.change(published_revision_id: revision.id) |> Repo.update!()

    for kind <- ["schedule", "webhook"] do
      Repo.insert!(%Trigger{name: name, kind: kind, revision_id: revision.id, execution_user_id: user.id})
    end

    assert find(user_fixture(["automation:read"]), name) == []
    reader = user_fixture(["automation:read", "finance:read"])
    assert reader |> find(name) |> Enum.map(& &1.type) |> Enum.sort() == ["schedule", "webhook", "workflow"]
  end

  test "contacts open their outreach page once enrolled, and their account before", %{name: name, user: user} do
    account = account!(name <> " company")
    contact = Repo.insert!(%Contact{full_name: "Ada #{name}", email: "#{name}@example.com", account_id: account.id})
    assert [%{path: path}] = find(user, "is:contact ada #{name}")
    assert path == "/commercial/sales/accounts/#{account.id}"

    contact
    |> Ecto.Changeset.change(outreach_enrolled_at: DateTime.truncate(DateTime.utc_now(), :second))
    |> Repo.update!()

    assert [%{path: path}] = find(user, "is:contact ada #{name}")
    assert path == "/commercial/gtm/outreach/#{contact.id}"
  end

  test "matches every term literally and ranks names that start with the query first", %{name: name, user: user} do
    later = account!("The #{name} Group")
    first = account!("#{name} 50% Off")
    Repo.insert!(%AccountHandle{account_id: later.id, handle: "handle-#{name}", source: "github"})

    assert Enum.map(find(user, "is:account #{String.upcase(name)}"), & &1.id) == [first.id, later.id]
    assert Enum.map(find(user, "is:account off #{name}"), & &1.id) == [first.id]
    assert Enum.map(find(user, "is:account #{name} 50%"), & &1.id) == [first.id]
    assert find(user, "is:account #{name} 5_%") == []
    assert Enum.map(find(user, "is:account handle-#{name}"), & &1.id) == [later.id]
    assert Enum.map(find(user, later.id), & &1.id) == [later.id]
  end

  test "shows five records per type, and more when the search is limited to one", %{name: name, user: user} do
    for index <- 1..7, do: account!("#{name} #{index}")

    assert length(find(user, name)) == 5
    assert length(find(user, "is:account #{name}")) == 7
  end

  test "rejects queries it cannot run", %{user: user} do
    for query <- ["is:unknown x", "is:task is:note", String.duplicate("a", 161), <<0>>, <<255>>, nil, %{}] do
      assert {:error, :invalid_query} = DashboardSearch.search(user, query)
    end

    assert find(user, "  ") == []
  end

  defp find(user, query) do
    assert {:ok, %{results: results, unavailable: []}} = DashboardSearch.search(user, query)
    results
  end

  defp account!(name), do: name |> account_struct() |> Repo.insert!()

  defp account_struct(name) do
    %Account{account_key: "search:#{System.unique_integer([:positive])}", name: name, segment: :lead}
  end

  defp document!(name) do
    Repo.insert!(%Document{
      title: name,
      original_filename: "file.pdf",
      content_type: "application/pdf",
      byte_size: 1,
      checksum_sha256: "#{System.unique_integer([:positive])}",
      storage_bucket: "documents",
      storage_key: "documents/#{System.unique_integer([:positive])}"
    })
  end
end
