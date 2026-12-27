## არასტაბილური და კარანტინში მოთავსებული ტესტების სტატუსის მოძიება {#querying}

### CLI {#querying-cli}

`tuist test case` ბრძანებების ხე გაძლევთ სრულ ინფორმაციას ყველაფერზე, რასაც Tuist აკვირდება სატესტო შემთხვევის შესახებ:

```sh
tuist test case list --flaky                       # only flaky test cases
tuist test case list --quarantined                 # only muted or skipped test cases
tuist test case show <test_case_id>                # detail: flakiness rate, last status, run counts
tuist test case events <test_case_id>              # audit log: marked_flaky, muted, skipped, ...
tuist test case run list <test_case_id>            # run history with status and duration
tuist test case run show <test_case_run_id>        # single run, including failure breakdown
```

ყველა მათგანი იღებს `--json` პარამეტრს სკრიპტებისთვის.

### REST API {#querying-rest-api}

იგივე მონაცემები ხელმისაწვდომია HTTP-ით. იხილეთ [სატესტო შემთხვევების ენდპოინტები](https://tuist.dev/api/docs#tag/test-cases) API-ის ცნობარში მარშრუტების, ფილტრებისა და პასუხის ველების სრული სიისთვის. სატესტო შემთხვევის სტატუსის შესაცვლელად (არასტაბილურად მონიშვნა ან მონიშვნის მოხსნა, დადუმება, გამოტოვება), გააგზავნეთ `PATCH /api/projects/{account_handle}/{project_handle}/tests/test-cases/{test_case_id}` `is_flaky` ან `state` მნიშვნელობებით. იგივე ცვლილების განხორციელება შესაძლებელია `tuist test case update` ბრძანებითა და `update_test_case` MCP ინსტრუმენტით.
