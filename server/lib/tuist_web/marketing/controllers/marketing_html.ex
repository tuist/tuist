defmodule TuistWeb.Marketing.MarketingHTML do
  use TuistWeb, :html
  use Noora

  import TuistWeb.Helpers.TranslatedHTML
  import TuistWeb.Marketing.MarketingFrameworkLogos
  import TuistWeb.Marketing.MarketingIllustrations
  import TuistWeb.Marketing.MarketingOrgLogos

  alias Tuist.Billing.UsagePricing
  alias TuistWeb.CldrHelpers

  embed_templates("marketing_html/*")
  embed_templates("marketing_html/blog/*")
  embed_templates("marketing_html/runners/*")

  # Delegate to Localization module
  defdelegate localized_href(href), to: TuistWeb.Marketing.Localization

  # Answers are trusted HTML. The allowances come from the billing code, so they
  # always match what we charge.
  def switch_develocity_faqs do
    egress = "#{div(UsagePricing.included_egress_bytes(), 1_000_000_000)} GB"
    requests = CldrHelpers.format_number(UsagePricing.included_requests())

    [
      {"Will my Build Cache Node stop working on December 31?",
       "We found no notice saying that running nodes will stop. Support ends that day, and Develocity 2027.1 will no longer include the node."},
      {"Can I try Tuist without giving up my node?",
       "Yes. Gradle uses one remote cache per build, and you choose which. Turn Tuist on for some developers, some CI jobs or both, and leave everyone else on the node while you compare."},
      {"What do I need to change?",
       ~s(Add our <a href="https://tuist.dev/en/docs/guides/install-gradle-plugin">Gradle plugin</a>, which needs Gradle 8.12.1 or later. The new cache starts empty and fills as your team and CI build.)},
      {"What does it cost?",
       ~s(The free plan includes #{egress} of cache downloads and #{requests} cache requests a month. See <a href="/pricing">pricing</a> for what comes after.)}
    ]
  end

  # The cache rates on the switch page, from the prices we bill.
  def switch_develocity_rates do
    prices = Map.new(UsagePricing.meter_prices(), &{&1.event_name, Money.to_string(Money.new(&1.cents, :USD))})

    [
      %{
        name: "Cache downloads",
        included: "#{div(UsagePricing.included_egress_bytes(), 1_000_000_000)} GB",
        price: "#{prices["cache_egress_megabytes"]} per GB"
      },
      %{
        name: "Cache requests",
        included: CldrHelpers.format_number(UsagePricing.included_requests()),
        price: "#{prices["cache_requests"]} per 1,000"
      }
    ]
  end

  # Published pricing is shared by the HTML table and the English Markdown
  # guide. These are public list prices, not an account's contracted rates.
  def pricing_metered_features do
    [
      %{
        name: dgettext("marketing", "Cache egress"),
        description:
          dgettext(
            "marketing",
            "Cache downloads. Egress from Tuist Runners counts at half. Uploads and storage are free."
          ),
        hint: dgettext("marketing", "How is egress measured?"),
        hint_text:
          dgettext(
            "marketing",
            "Egress is measured as the bytes we send over the network, so compressed downloads count at their compressed size. Every cache shares one allowance each billing period, and traffic from Tuist Runners counts at half."
          ),
        values: [
          "100 GB",
          %{value: "100 GB", description: "+ $0.10 " <> dgettext("marketing", "per additional GB")},
          dgettext("marketing", "Custom")
        ]
      },
      %{
        name: dgettext("marketing", "Cache requests"),
        description:
          dgettext(
            "marketing",
            "Cache downloads, with same-network access on Tuist Runners. Runner requests count at half."
          ),
        hint: dgettext("marketing", "How are requests counted?"),
        hint_text:
          dgettext(
            "marketing",
            "Each download from a cache is one request. Every cache shares one allowance each billing period, and requests from Tuist Runners count at half."
          ),
        values: [
          "1M",
          %{value: "1M", description: "+ $0.01 " <> dgettext("marketing", "per additional 1,000")},
          dgettext("marketing", "Custom")
        ]
      },
      %{
        name: dgettext("marketing", "Tuist Runners"),
        description:
          dgettext("marketing", "Managed macOS and Linux runners next to your cache, billed per minute of job time."),
        hint: nil,
        link: %{label: dgettext("marketing", "See every machine and rate"), href: "#compute"},
        values: [
          dgettext("marketing", "100 macOS or 2,500 Linux minutes"),
          %{
            value: dgettext("marketing", "100 macOS or 2,500 Linux minutes"),
            description:
              dgettext("marketing", "+ from %{macos}/min on macOS and %{linux}/min on Linux",
                macos: "$0.05",
                linux: "$0.001"
              )
          },
          dgettext("marketing", "Custom")
        ]
      },
      %{
        name: dgettext("marketing", "Remote execution"),
        description:
          dgettext(
            "marketing",
            "Run individual build and test actions in isolated Linux microVMs at the same rates as Linux runners."
          ),
        hint: nil,
        link: %{label: dgettext("marketing", "See shared compute rates"), href: "#compute"},
        values: [
          %{
            value: dgettext("marketing", "Included in free runner minutes"),
            description: dgettext("marketing", "Pauses when they run out, until next month or an upgrade")
          },
          dgettext("marketing", "Linux compute rates"),
          dgettext("marketing", "Custom")
        ]
      },
      %{
        name: dgettext("marketing", "Test Insights"),
        description:
          dgettext("marketing", "Track test results over time and catch flaky tests before they slow your team down."),
        hint: dgettext("marketing", "Which test cases are billed?"),
        hint_text:
          dgettext(
            "marketing",
            "Only passing test cases are billed. Failed and skipped test cases, and tests run on Tuist Runners, are free."
          ),
        values: [
          dgettext("marketing", "5M passing test cases"),
          %{
            value: dgettext("marketing", "5M passing test cases"),
            description: "+ $2 " <> dgettext("marketing", "per additional million")
          },
          dgettext("marketing", "Custom")
        ]
      },
      %{
        name: dgettext("marketing", "Selective Testing"),
        description:
          dgettext(
            "marketing",
            "Speed up test runs by skipping test suites (test targets) whose tests are not impacted by the changes."
          ),
        hint: nil,
        values: [
          dgettext("marketing", "Unlimited"),
          dgettext("marketing", "Unlimited"),
          dgettext("marketing", "Unlimited")
        ]
      }
    ]
  end

  def pricing_compute_platforms do
    [
      %{
        id: "macos",
        name: "macOS",
        description: "Apple M5 Pro",
        machines: [
          %{vcpus: 9, memory_gb: 24, price: "$0.05"},
          %{vcpus: 16, memory_gb: 48, price: "$0.10"}
        ]
      },
      %{
        id: "linux",
        name: "Linux",
        description: "x86-64",
        machines: [
          %{vcpus: 1, memory_gb: 2, price: "$0.001"},
          %{vcpus: 2, memory_gb: 4, price: "$0.002"},
          %{vcpus: 2, memory_gb: 8, price: "$0.0024"},
          %{vcpus: 4, memory_gb: 8, price: "$0.004"},
          %{vcpus: 4, memory_gb: 16, price: "$0.0048"},
          %{vcpus: 8, memory_gb: 16, price: "$0.008"},
          %{vcpus: 8, memory_gb: 32, price: "$0.0096"},
          %{vcpus: 16, memory_gb: 32, price: "$0.016"},
          %{vcpus: 16, memory_gb: 64, price: "$0.0192"}
        ]
      }
    ]
  end

  def pricing_runner_terms do
    [
      %{
        title: dgettext("marketing", "100 free macOS and 2,500 free Linux minutes every month"),
        description:
          dgettext(
            "marketing",
            "Included for runners on every plan, Air too. Linux minutes are counted on a 2 vCPU / 8 GB machine, so a smaller one runs longer."
          )
      },
      %{
        title: dgettext("marketing", "100 GB of cache volumes free"),
        description:
          dgettext(
            "marketing",
            "Keep dependencies and build outputs between jobs. Beyond 100 GB per account, storage is %{price} per GB-month.",
            price: "$0.10"
          )
      },
      %{
        title: dgettext("marketing", "Yearly and volume discounts"),
        description: dgettext("marketing", "Commit for a year or run at higher volume and we'll lower your rate.")
      }
    ]
  end

  # The line a CI job changes to run on Tuist Runners, per provider:
  # {ci, switch label, removed line, added line}.
  @runners_diffs %{
    "github" => {"GitHub", "runs-on: macos-latest", "runs-on: tuist-macos"},
    "gitlab" => {"GitLab", "tags: [macos]", "tags: [tuist-macos]"},
    "buildkite" => {"Buildkite", ~s(queue: "macos"), ~s(queue: "tuist-macos")},
    "bitrise" => {"Bitrise", "stack: osx-xcode-26.0.x", "stack: agent-pool-a0c641c0"}
  }

  def runners_diffs(providers) do
    Enum.map(providers, fn ci ->
      {label, removed, added} = Map.fetch!(@runners_diffs, ci)
      {ci, label, removed, added}
    end)
  end

  def static_asset_path(nil), do: nil

  def static_asset_path(source) do
    uri = URI.parse(source)
    app_uri = URI.parse(Tuist.Environment.app_url())

    if static_asset_uri?(uri, app_uri) do
      uri.path
      |> TuistWeb.Endpoint.static_path()
      |> append_query(uri.query)
      |> append_fragment(uri.fragment)
    else
      source
    end
  end

  @inline_space "ONCE_INLINE_SPACE_PLACEHOLDER"

  def content_html(nil), do: nil

  def content_html(html) do
    # Floki drops whitespace-only text nodes when it re-serializes, which
    # collapses the significant spacing inside highlighted <pre> code blocks
    # (indentation and the spaces the syntax highlighter puts between tokens).
    # Protect those blocks, run the image optimization on the rest, then
    # restore them verbatim. The same happens to the space between two inline
    # elements, like `<strong>Android:</strong> <a>`, so those spaces are
    # protected too.
    {protected, pre_blocks} = protect_pre_blocks(html)
    protected = Regex.replace(~r/(?<=>) +(?=<)/, protected, &String.replace(&1, " ", @inline_space))

    processed =
      case Floki.parse_fragment(protected) do
        {:ok, document} ->
          document
          |> Floki.traverse_and_update(fn
            {"img", attrs, children} ->
              {"img", optimize_image_attrs(attrs), children}

            node ->
              node
          end)
          |> Floki.raw_html()

        {:error, _reason} ->
          protected
      end

    processed
    |> String.replace(@inline_space, " ")
    |> restore_pre_blocks(pre_blocks)
  end

  defp protect_pre_blocks(html) do
    ~r/<pre\b.*?<\/pre>/s
    |> Regex.scan(html)
    |> Enum.map(fn [block] -> block end)
    |> Enum.with_index()
    |> Enum.reduce({html, []}, fn {block, index}, {acc, blocks} ->
      placeholder = "ONCE_PRE_PLACEHOLDER_#{index}_ENDONCE"
      {String.replace(acc, block, placeholder, global: false), [{placeholder, block} | blocks]}
    end)
  end

  defp restore_pre_blocks(html, blocks) do
    Enum.reduce(blocks, html, fn {placeholder, block}, acc ->
      String.replace(acc, placeholder, block)
    end)
  end

  defp static_asset_uri?(%URI{path: path} = uri, app_uri) when is_binary(path) do
    String.starts_with?(path, "/") and
      (is_nil(uri.host) or uri.host == app_uri.host) and
      (is_nil(uri.scheme) or uri.scheme == app_uri.scheme)
  end

  defp static_asset_uri?(_uri, _app_uri), do: false

  defp optimize_image_attrs(attrs) do
    attrs
    |> update_attr("src", &static_asset_path/1)
    |> put_new_attr("loading", "lazy")
    |> put_new_attr("decoding", "async")
  end

  defp update_attr(attrs, key, update) do
    Enum.map(attrs, fn
      {^key, value} -> {key, update.(value)}
      attr -> attr
    end)
  end

  defp put_new_attr(attrs, key, value) do
    if Enum.any?(attrs, fn {name, _value} -> name == key end) do
      attrs
    else
      attrs ++ [{key, value}]
    end
  end

  defp append_query(path, nil), do: path

  defp append_query(path, query) do
    separator = if String.contains?(path, "?"), do: "&", else: "?"
    path <> separator <> query
  end

  defp append_fragment(path, nil), do: path
  defp append_fragment(path, fragment), do: path <> "#" <> fragment

  def language(assigns) do
    ~H"""
    <svg width="20" height="20" viewBox="0 0 20 20" fill="none" xmlns="http://www.w3.org/2000/svg">
      <path
        d="M10 18.3333C14.6024 18.3333 18.3333 14.6024 18.3333 10C18.3333 5.39763 14.6024 1.66667 10 1.66667C5.39763 1.66667 1.66667 5.39763 1.66667 10C1.66667 14.6024 5.39763 18.3333 10 18.3333Z"
        stroke="currentColor"
        stroke-width="1.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
      <path
        d="M1.66667 10H18.3333"
        stroke="currentColor"
        stroke-width="1.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
      <path
        d="M10 1.66667C12.0844 3.94863 13.2698 6.91003 13.3333 10C13.2698 13.09 12.0844 16.0514 10 18.3333C7.91561 16.0514 6.73021 13.09 6.66667 10C6.73021 6.91003 7.91561 3.94863 10 1.66667Z"
        stroke="currentColor"
        stroke-width="1.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    """
  end
end
