defmodule Atlas.DashboardSearch do
  @moduledoc """
  Finds the records behind every dashboard section by name for the search palette.

  Each type lists the scope its dashboard page requires, so a result is only
  returned to someone who can open it. Types without a scope belong to pages any
  signed-in user can open. Orbit threads use Orbit's own readable query, and
  workflows and their triggers also need the scopes of the domains they read.

  Matching covers names and short metadata such as domains, emails and statuses,
  never note, document, email or chat bodies: `Atlas.Search` is the index for
  prose. Free-text terms are literal, case-insensitive and ANDed. A pasted record
  ID matches that record, and `is:<type>` limits the search to one type.

  Every type is one bounded query. `search/2` stops starting queries once its
  deadline passes and names the types it could not search in `:unavailable`.
  """

  import Ecto.Query

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.AccountHandle
  alias Atlas.Accounts.Contact
  alias Atlas.Accounts.FeatureInterest
  alias Atlas.Accounts.POCs.POC
  alias Atlas.Agents.Sessions.Session
  alias Atlas.Assets.Asset
  alias Atlas.Assets.DataCenter
  alias Atlas.Authorization.Role
  alias Atlas.Automations.Behavior
  alias Atlas.Automations.DomainAccess
  alias Atlas.Automations.Trigger
  alias Atlas.Automations.Workflow
  alias Atlas.Documents.Document
  alias Atlas.DomainSecurity.Monitor
  alias Atlas.Engineering.Domains.Domain
  alias Atlas.Engineering.Errors.Issue
  alias Atlas.Engineering.Postmortems.Postmortem
  alias Atlas.Engineering.Projects.Project
  alias Atlas.Engineering.Specs.Spec
  alias Atlas.Finance.Financing
  alias Atlas.Finance.Transaction
  alias Atlas.GTM.Audience
  alias Atlas.GTM.BlogPostIdea
  alias Atlas.GTM.SocialChannelIdea
  alias Atlas.GTM.SocialPublication
  alias Atlas.Inference.ModelBinding
  alias Atlas.Insurance.Policy
  alias Atlas.Letters.Letter
  alias Atlas.Licenses.License
  alias Atlas.Memory.Node
  alias Atlas.Moodboard.Resource
  alias Atlas.Notes.Note
  alias Atlas.Orbit
  alias Atlas.Repo
  alias Atlas.Support.Thread
  alias Atlas.Tasks.Task
  alias Atlas.Users
  alias Atlas.Users.User

  require Logger

  @limit 5
  @type_limit 20
  @max_query_length 160
  @deadline_ms 2_000
  @query_timeout_ms 1_000

  # Results with the same relevance keep this order.
  @types [
    {"account", nil},
    {"contact", nil},
    {"task", nil},
    {"thread", nil},
    {"poc", nil},
    {"feature-interest", nil},
    {"license", "licenses:read"},
    {"transaction", "finance:read"},
    {"support", nil},
    {"content", nil},
    {"social", nil},
    {"publication", nil},
    {"audience", nil},
    {"letter", "letters:read"},
    {"project", nil},
    {"domain", nil},
    {"error", nil},
    {"postmortem", nil},
    {"spec", nil},
    {"person", nil},
    {"hardware", "assets:read"},
    {"data-center", "assets:read"},
    {"financing", "assets:read"},
    {"insurance", "insurance:read"},
    {"document", "documents:read"},
    {"note", nil},
    {"moodboard", nil},
    {"workflow", "automation:read"},
    {"behavior", "automation:read"},
    {"schedule", "automation:read"},
    {"webhook", "automation:read"},
    {"domain-security", "admin:read"},
    {"role", "admin:read"},
    {"session", "admin:read"},
    {"memory", "admin:read"},
    {"inference-profile", "admin:read"}
  ]

  @doc "The types someone holding `scopes` can search."
  def types(scopes), do: for({type, scope} <- @types, is_nil(scope) or scope in scopes, do: type)

  @doc """
  Returns `{:ok, %{results: results, unavailable: types}}` or `{:error, :invalid_query}`.
  """
  def search(%User{} = user, query) when is_binary(query) do
    scopes = Users.scopes_for(user)

    with true <- String.valid?(query) and not String.contains?(query, <<0>>),
         true <- String.length(query) <= @max_query_length,
         {:ok, terms, type} <- parse(query, types(scopes)) do
      {:ok, search_types(user, scopes, terms, type)}
    else
      _invalid -> {:error, :invalid_query}
    end
  end

  def search(_user, _query), do: {:error, :invalid_query}

  defp parse(query, types) do
    {filters, terms} =
      ~r/"[^"]*"|\S+/u
      |> Regex.scan(query)
      |> List.flatten()
      |> Enum.split_with(&(&1 =~ ~r/\Ais:/i))

    terms = terms |> Enum.map(&String.trim(&1, "\"")) |> Enum.reject(&(&1 == ""))

    case filters do
      [] ->
        {:ok, terms, nil}

      [filter] ->
        type = filter |> String.slice(3..-1//1) |> String.downcase()
        if type == "page" or type in types, do: {:ok, terms, type}, else: {:error, :invalid_query}

      _several ->
        {:error, :invalid_query}
    end
  end

  # Pages are matched in the browser, from the navigation it already has.
  defp search_types(_user, _scopes, _terms, "page"), do: %{results: [], unavailable: []}
  defp search_types(_user, _scopes, [], nil), do: %{results: [], unavailable: []}

  defp search_types(user, scopes, terms, type) do
    limit = if type, do: @type_limit, else: @limit
    deadline = System.monotonic_time(:millisecond) + @deadline_ms

    {rows, unavailable} =
      scopes
      |> types()
      |> Enum.filter(&(is_nil(type) or &1 == type))
      |> Enum.reduce({[], []}, fn type, {rows, unavailable} ->
        with true <- System.monotonic_time(:millisecond) < deadline,
             {:ok, matches} <- run(type, user, scopes, terms, limit) do
          {rows ++ matches, unavailable}
        else
          _unavailable -> {rows, unavailable ++ [type]}
        end
      end)

    # A stable sort, so ties keep the order of @types and then of each query.
    %{results: rows |> Enum.sort_by(& &1.rank) |> Enum.map(&Map.delete(&1, :rank)), unavailable: unavailable}
  end

  defp run(type, user, scopes, terms, limit) do
    rows =
      type
      |> records(user, scopes)
      |> matching(terms, limit)
      |> Repo.all(timeout: @query_timeout_ms)

    {:ok,
     Enum.map(rows, fn row ->
       %{type: type, id: row.id, title: row.title, subtitle: row.subtitle, path: path(type, row), rank: row.rank}
     end)}
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] ->
      # The query text is what someone typed, so only name the type and failure.
      Logger.error("Dashboard search could not search #{type}: #{inspect(error.__struct__)}")
      {:error, :unavailable}
  end

  defp matching(records, terms, limit) do
    phrase = Enum.join(terms, " ")

    query =
      from record in subquery(records),
        where: record.title != "",
        order_by: [asc: selected_as(:rank), desc_nulls_last: record.at, asc: record.title],
        limit: ^limit,
        select: %{
          id: type(record.id, :string),
          title: record.title,
          subtitle: record.subtitle,
          key: type(record.key, :string),
          rank:
            selected_as(
              fragment(
                "CASE WHEN lower(?) = lower(?::text) THEN 0 WHEN starts_with(lower(?), lower(?::text)) THEN 1 WHEN strpos(lower(?), lower(?::text)) > 0 THEN 2 ELSE 3 END",
                record.title,
                ^phrase,
                record.title,
                ^phrase,
                record.title,
                ^phrase
              ),
              :rank
            )
        }

    # strpos treats %, _ and backslashes literally.
    Enum.reduce(terms, query, fn term, query ->
      where(
        query,
        [record],
        fragment(
          "strpos(lower(concat_ws(' ', ?, ?, ?)), lower(?::text)) > 0",
          record.title,
          record.subtitle,
          record.keywords,
          ^term
        ) or type(record.id, :string) == ^String.downcase(term)
      )
    end)
  end

  # Subqueries do not accept a plain `nil` column.
  defmacrop none, do: quote(do: fragment("NULL::text"))

  # Every query selects the same columns: what the palette shows (`title`,
  # `subtitle`), extra text to match (`keywords`), what the path needs besides the
  # ID (`key`), and the time that breaks relevance ties (`at`).
  defp records("account", _user, _scopes) do
    from account in Account,
      left_join: handle in AccountHandle,
      on: handle.account_id == account.id,
      where: is_nil(account.not_an_account_at),
      group_by: account.id,
      select: %{
        id: account.id,
        title: account.name,
        subtitle: account.primary_domain,
        keywords: fragment("string_agg(?, ' ')", handle.handle),
        key: none(),
        at: account.updated_at
      }
  end

  defp records("contact", _user, _scopes) do
    from contact in Contact,
      join: account in assoc(contact, :account),
      where: is_nil(account.not_an_account_at),
      select: %{
        id: contact.id,
        title: fragment("coalesce(nullif(?, ''), ?)", contact.full_name, contact.email),
        subtitle: account.name,
        keywords: fragment("concat_ws(' ', ?, ?)", contact.email, contact.title),
        # Only enrolled contacts have an outreach page.
        key: fragment("CASE WHEN ? IS NULL THEN ?::text END", contact.outreach_enrolled_at, account.id),
        at: contact.updated_at
      }
  end

  defp records("task", _user, _scopes) do
    from task in Task,
      left_join: assignee in assoc(task, :assignee),
      left_join: account in assoc(task, :account),
      select: %{
        id: task.id,
        title: task.title,
        subtitle: fragment("concat_ws(' · ', ?, ?)", assignee.name, account.name),
        keywords: task.status,
        key: none(),
        at: task.updated_at
      }
  end

  defp records("thread", user, scopes) do
    from thread in Orbit.readable_query(user, scopes),
      select: %{
        id: thread.id,
        title: thread.title,
        subtitle: thread.kind,
        keywords: thread.domain,
        key: none(),
        at: thread.updated_at
      }
  end

  defp records("poc", _user, _scopes) do
    from poc in POC,
      left_join: account in assoc(poc, :account),
      select: %{
        id: poc.id,
        title: poc.title,
        subtitle: account.name,
        keywords: poc.status,
        key: none(),
        at: poc.updated_at
      }
  end

  defp records("feature-interest", _user, _scopes) do
    from interest in FeatureInterest,
      select: %{
        id: interest.id,
        title: interest.title,
        subtitle: interest.status,
        keywords: none(),
        key: none(),
        at: interest.updated_at
      }
  end

  defp records("license", _user, _scopes) do
    from license in License,
      join: account in assoc(license, :account),
      select: %{
        id: license.id,
        title: account.name,
        subtitle: fragment("?::text", license.expires_on),
        keywords: account.primary_domain,
        key: none(),
        at: license.updated_at
      }
  end

  # The finance page lists transactions, so each counterparty opens that list filtered.
  defp records("transaction", _user, _scopes) do
    from transaction in Transaction,
      where: transaction.counterparty_name != "",
      group_by: transaction.counterparty_name,
      select: %{
        id: transaction.counterparty_name,
        title: transaction.counterparty_name,
        subtitle: none(),
        keywords: none(),
        key: none(),
        at: max(transaction.inserted_at)
      }
  end

  defp records("support", _user, _scopes) do
    from thread in Thread,
      left_join: account in assoc(thread, :account),
      select: %{
        id: thread.id,
        title: thread.subject,
        subtitle: fragment("coalesce(nullif(?, ''), ?)", thread.customer_name, thread.customer_email),
        keywords: fragment("concat_ws(' ', ?, ?, ?)", thread.customer_email, account.name, thread.status),
        key: none(),
        at: thread.last_message_at
      }
  end

  defp records("content", _user, _scopes), do: idea_records(BlogPostIdea)
  defp records("social", _user, _scopes), do: idea_records(SocialChannelIdea)

  defp records("publication", _user, _scopes) do
    from publication in SocialPublication,
      left_join: account in assoc(publication, :social_account),
      select: %{
        id: publication.id,
        title: fragment("left(?->0->>'text', 120)", publication.items),
        subtitle: publication.status,
        keywords: account.platform,
        key: none(),
        at: publication.updated_at
      }
  end

  defp records("audience", _user, _scopes) do
    from audience in Audience,
      select: %{
        id: audience.id,
        title: audience.name,
        subtitle: audience.description,
        keywords: audience.slug,
        key: none(),
        at: audience.updated_at
      }
  end

  defp records("letter", _user, _scopes) do
    from letter in Letter,
      select: %{
        id: letter.id,
        title: letter.subject,
        subtitle: letter.recipient_name,
        keywords: letter.recipient_city,
        key: none(),
        at: letter.updated_at
      }
  end

  defp records("project", _user, _scopes), do: described_records(Project)
  defp records("domain", _user, _scopes), do: described_records(Domain)

  defp records("error", _user, _scopes) do
    from issue in Issue,
      left_join: project in assoc(issue, :project),
      select: %{
        id: issue.id,
        title: issue.title,
        subtitle: issue.culprit,
        keywords: fragment("concat_ws(' ', ?, ?)", project.name, issue.status),
        key: none(),
        at: issue.last_seen
      }
  end

  # A postmortem has no title column: its first Markdown heading is the title.
  defp records("postmortem", _user, _scopes) do
    from postmortem in Postmortem,
      select: %{
        id: postmortem.id,
        title: fragment("coalesce(substring(? from '(\\?n)^\\s*#\\s+(\\S.*)'), 'Postmortem')", postmortem.body),
        subtitle: fragment("'#' || ?", postmortem.number),
        keywords: none(),
        key: fragment("?::text", postmortem.number),
        at: postmortem.updated_at
      }
  end

  defp records("spec", _user, _scopes) do
    from spec in Spec,
      select: %{
        id: spec.id,
        title: fragment("coalesce(substring(? from '(\\?n)^\\s*#\\s+(\\S.*)'), ?)", spec.body, spec.title),
        subtitle: fragment("'#' || ?", spec.number),
        keywords: fragment("?::text", spec.status),
        key: fragment("?::text", spec.number),
        at: spec.updated_at
      }
  end

  defp records("person", _user, _scopes) do
    from user in User,
      select: %{
        id: user.id,
        title: fragment("coalesce(nullif(?, ''), ?)", user.name, user.email),
        subtitle: user.email,
        keywords: none(),
        key: none(),
        at: user.inserted_at
      }
  end

  defp records("hardware", _user, _scopes) do
    from asset in Asset,
      select: %{
        id: asset.id,
        title:
          fragment(
            "coalesce(nullif(?, ''), nullif(concat_ws(' ', ?, ?), ''), ?)",
            asset.name,
            asset.manufacturer,
            asset.model,
            asset.asset_tag
          ),
        subtitle: fragment("concat_ws(' · ', ?, ?)", asset.asset_tag, asset.serial_number),
        keywords: fragment("concat_ws(' ', ?, ?, ?)", asset.manufacturer, asset.model, asset.category),
        key: none(),
        at: asset.updated_at
      }
  end

  defp records("data-center", _user, _scopes) do
    from data_center in DataCenter,
      select: %{
        id: data_center.id,
        title: data_center.name,
        subtitle: fragment("concat_ws(', ', ?, ?)", data_center.city, data_center.country),
        keywords: data_center.provider,
        key: none(),
        at: data_center.updated_at
      }
  end

  defp records("financing", _user, _scopes) do
    from financing in Financing,
      select: %{
        id: financing.id,
        title: financing.provider,
        subtitle: financing.reference,
        keywords: financing.supplier,
        key: none(),
        at: financing.updated_at
      }
  end

  defp records("insurance", _user, _scopes) do
    from policy in Policy,
      select: %{
        id: policy.id,
        title: fragment("concat_ws(' ', ?, ?)", policy.provider, policy.product),
        subtitle: policy.reference,
        keywords: policy.status,
        key: none(),
        at: policy.updated_at
      }
  end

  defp records("document", _user, _scopes) do
    from document in Document,
      left_join: account in assoc(document, :account),
      select: %{
        id: document.id,
        title: fragment("coalesce(nullif(?, ''), ?)", document.title, document.original_filename),
        subtitle: account.name,
        keywords: document.original_filename,
        key: none(),
        at: document.updated_at
      }
  end

  defp records("note", _user, _scopes) do
    from note in Note,
      left_join: author in assoc(note, :created_by),
      select: %{
        id: note.id,
        title: note.title,
        subtitle: author.name,
        keywords: none(),
        key: none(),
        at: note.updated_at
      }
  end

  defp records("moodboard", _user, _scopes) do
    from resource in Resource,
      select: %{
        id: resource.id,
        title: resource.title,
        subtitle: resource.url,
        keywords: fragment("array_to_string(?, ' ')", resource.tags),
        key: none(),
        at: resource.updated_at
      }
  end

  defp records("workflow", user, _scopes), do: Workflow |> described_records() |> DomainAccess.scope(user)
  defp records("behavior", _user, _scopes), do: described_records(Behavior)

  defp records(kind, user, _scopes) when kind in ["schedule", "webhook"] do
    query =
      from trigger in Trigger,
        join: revision in assoc(trigger, :revision),
        join: workflow in assoc(revision, :workflow),
        where: trigger.kind == ^kind,
        select: %{
          id: trigger.id,
          title: trigger.name,
          subtitle: workflow.name,
          keywords: trigger.cron,
          key: none(),
          at: trigger.updated_at
        }

    DomainAccess.scope(query, user)
  end

  defp records("domain-security", _user, _scopes) do
    from monitor in Monitor,
      select: %{
        id: monitor.id,
        title: monitor.name,
        subtitle: monitor.profile,
        keywords: none(),
        key: none(),
        at: monitor.updated_at
      }
  end

  defp records("role", _user, _scopes), do: described_records(Role)

  defp records("session", _user, _scopes) do
    from session in Session,
      select: %{
        id: session.id,
        title: session.agent,
        subtitle: fragment("left(?, 120)", session.prompt),
        keywords: session.status,
        key: none(),
        at: session.started_at
      }
  end

  # The same memories the admin page lists: memories scoped to a Slack channel or
  # person, forgotten ones and unconfirmed proposals stay out.
  defp records("memory", _user, _scopes) do
    from node in Node,
      where: node.scope == :global and not node.forgotten and node.confirmation == :confirmed,
      select: %{
        id: node.id,
        title: fragment("left(?, 120)", node.body),
        subtitle: fragment("?::text", node.kind),
        keywords: none(),
        key: none(),
        at: node.updated_at
      }
  end

  defp records("inference-profile", _user, _scopes) do
    from profile in ModelBinding,
      select: %{
        id: profile.id,
        title: profile.name,
        subtitle: profile.upstream_model,
        keywords: profile.upstream_provider,
        key: none(),
        at: profile.updated_at
      }
  end

  defp described_records(schema) do
    from record in schema,
      select: %{
        id: record.id,
        title: record.name,
        subtitle: record.description,
        keywords: none(),
        key: none(),
        at: record.updated_at
      }
  end

  defp idea_records(schema) do
    from idea in schema,
      select: %{
        id: idea.id,
        title: idea.title,
        subtitle: idea.status,
        keywords: none(),
        key: none(),
        at: idea.updated_at
      }
  end

  defp path("account", row), do: "/commercial/sales/accounts/#{row.id}"
  defp path("contact", %{key: nil} = row), do: "/commercial/gtm/outreach/#{row.id}"
  defp path("contact", row), do: "/commercial/sales/accounts/#{row.key}"
  defp path("task", row), do: filtered("/tasks", "q", row.title)
  defp path("thread", row), do: "/orbit/#{row.id}"
  defp path("poc", row), do: "/commercial/sales/pocs/#{row.id}"
  defp path("feature-interest", row), do: "/commercial/sales/feature-interests/#{row.id}"
  defp path("license", row), do: filtered("/commercial/sales/licenses", "q", row.title)
  defp path("transaction", row), do: filtered("/commercial/finance", "search", row.title)
  defp path("support", row), do: "/commercial/support/#{row.id}"
  defp path("content", row), do: "/commercial/gtm/content/#{row.id}"
  defp path("social", row), do: "/commercial/gtm/social/#{row.id}"
  defp path("publication", row), do: "/commercial/gtm/social/publishing/#{row.id}"
  defp path("audience", row), do: "/outbound/email/audiences/#{row.id}"
  defp path("letter", row), do: filtered("/outbound/postal", "q", row.title)
  defp path("project", row), do: "/engineering/projects/#{row.id}"
  defp path("domain", row), do: "/engineering/domains/#{row.id}"
  defp path("error", row), do: "/engineering/errors/#{row.id}"
  defp path("postmortem", row), do: "/engineering/postmortems/#{row.key}"
  defp path("spec", row), do: "/engineering/specs/#{row.key}"
  defp path("person", _row), do: "/people"
  defp path("hardware", row), do: "/operations/hardware/#{row.id}"
  defp path("data-center", row), do: "/operations/hardware/data-centers/#{row.id}"
  defp path("financing", row), do: "/operations/hardware/financings/#{row.id}"
  defp path("insurance", row), do: "/operations/hardware/insurance/#{row.id}"
  defp path("document", row), do: "/library/documents/#{row.id}"
  defp path("note", row), do: "/library/notes/#{row.id}"
  defp path("moodboard", row), do: "/library/moodboard/#{row.id}"
  defp path("workflow", row), do: "/automation/workflows/#{row.id}"
  defp path("behavior", row), do: filtered("/automation/behaviors", "config_q", row.title)
  defp path("schedule", row), do: filtered("/automation/schedules", "q", row.title)
  defp path("webhook", row), do: filtered("/automation/webhooks", "q", row.title)
  defp path("domain-security", row), do: "/admin/domain-security/#{row.id}"
  defp path("role", row), do: "/admin/roles/#{row.id}"
  defp path("session", row), do: "/admin/sessions/#{row.id}"
  defp path("memory", row), do: "/admin/memory/#{row.id}"
  defp path("inference-profile", row), do: "/admin/inference/profiles/#{row.id}"

  # These records have no page of their own, so open their list filtered to them.
  defp filtered(path, param, title), do: path <> "?" <> URI.encode_query(%{param => title})
end
