defmodule Atlas.GTM.LinkedInTest do
  use Atlas.DataCase, async: true
  use Mimic

  alias Atlas.GTM.SocialAccount
  alias Atlas.GTM.SocialPost
  alias Atlas.GTM.SocialPosts

  setup do
    n = System.unique_integer([:positive])

    account =
      %SocialAccount{platform: "linkedin", external_id: "#{n}"}
      |> SocialAccount.changeset(%{
        handle: "Page #{n}",
        kind: "brand",
        access_token: "li-access",
        expires_at: DateTime.add(DateTime.utc_now(), 3600, :second)
      })
      |> Repo.insert!()

    %{account: account, n: n}
  end

  defp ms(days_ago), do: DateTime.utc_now() |> DateTime.add(-days_ago, :day) |> DateTime.to_unix(:millisecond)

  test "syncs the page's recent posts with their lifetime statistics", %{account: account, n: n} do
    share = "urn:li:share:#{n}1"
    ugc = "urn:li:ugcPost:#{n}2"
    test = self()

    stub(Req, :request, fn opts ->
      assert opts[:auth] == {:bearer, "li-access"}
      assert {"x-restli-protocol-version", "2.0.0"} in opts[:headers]
      url = opts[:url]

      body =
        cond do
          url =~ "/rest/posts?" ->
            assert url =~ "author=urn%3Ali%3Aorganization%3A#{n}"

            %{
              "elements" => [
                %{
                  "id" => share,
                  "commentary" => "Runners are here",
                  "publishedAt" => ms(1),
                  "lifecycleState" => "PUBLISHED",
                  "content" => %{"media" => %{"id" => "urn:li:video:abc"}}
                },
                %{
                  "id" => ugc,
                  "commentary" => "Read the post",
                  "publishedAt" => ms(3),
                  "lifecycleState" => "PUBLISHED",
                  "content" => %{"article" => %{"source" => "https://tuist.dev"}}
                },
                # Older than the sync window: not stored.
                %{"id" => "urn:li:share:#{n}3", "publishedAt" => ms(30), "lifecycleState" => "PUBLISHED"}
              ]
            }

          url =~ "/rest/organizationalEntityShareStatistics?" ->
            send(test, {:stats_url, url})

            # LinkedIn leaves out posts with no impressions or actions.
            %{
              "elements" => [
                %{
                  "share" => share,
                  "totalShareStatistics" => %{
                    "impressionCount" => 900,
                    "likeCount" => 20,
                    "commentCount" => 3,
                    "shareCount" => 2,
                    "clickCount" => 15
                  }
                }
              ]
            }
        end

      {:ok, %Req.Response{status: 200, body: body}}
    end)

    assert {:ok, 2} = SocialPosts.sync_account(account)

    assert_received {:stats_url, stats_url}
    assert stats_url =~ "shares=List(urn%3Ali%3Ashare%3A#{n}1)"
    assert stats_url =~ "ugcPosts=List(urn%3Ali%3AugcPost%3A#{n}2)"

    video = Repo.get_by!(SocialPost, platform: "linkedin", external_id: share)

    assert %{format: "video", impressions: 900, likes: 20, replies: 3, reposts: 2, url_clicks: 15} = video
    assert video.account_handle == account.handle
    assert video.url == "https://www.linkedin.com/feed/update/#{share}/"
    assert SocialPost.engagements(video) == 25

    assert %{format: "link", impressions: 0} = Repo.get_by!(SocialPost, platform: "linkedin", external_id: ugc)

    assert [%{kind: "brand"}, %{kind: "brand"}] = SocialPosts.list_posts(account: account.handle)
  end

  test "stores a personal account's daily totals across its posts, updating days it already has", %{n: n} do
    personal =
      %SocialAccount{platform: "linkedin", external_id: "atlas-user:#{n}"}
      |> SocialAccount.changeset(%{
        handle: "Founder #{n} (LinkedIn)",
        kind: "personal",
        access_token: "li-member",
        expires_at: DateTime.add(DateTime.utc_now(), 3600, :second)
      })
      |> Repo.insert!()

    today = Date.utc_today()
    yesterday = Date.add(today, -1)
    week_ago = Date.add(today, -7)
    day = fn date -> %{"year" => date.year, "month" => date.month, "day" => date.day} end
    element = fn date, count -> %{"count" => count, "dateRange" => %{"start" => day.(date)}} end
    impressions = :counters.new(1, [])

    stub(Req, :request, fn opts ->
      url = opts[:url]
      assert url =~ "/rest/memberCreatorPostAnalytics?q=me&"
      assert url =~ "aggregation=DAILY"

      first = Date.add(today, -14)
      assert url =~ "dateRange=(start:(day:#{first.day},month:#{first.month},year:#{first.year})"
      [_, type] = Regex.run(~r/queryType=([A-Z]+)/, url)

      elements =
        case type do
          "IMPRESSION" ->
            :counters.add(impressions, 1, 1)
            # The second sync sees more impressions for yesterday.
            [element.(yesterday, 300 * :counters.get(impressions, 1)), element.(week_ago, 40)]

          "REACTION" ->
            [element.(yesterday, 7)]

          "COMMENT" ->
            [element.(week_ago, 2)]

          # A day outside the window is ignored.
          "RESHARE" ->
            [element.(Date.add(today, -30), 99)]
        end

      {:ok, %Req.Response{status: 200, body: %{"elements" => elements}}}
    end)

    assert {:ok, 14} = SocialPosts.sync_account(personal)
    assert {:ok, 14} = SocialPosts.sync_account(personal)

    assert [totals] = SocialPosts.list_daily_totals(days: 30, account: personal.handle)

    assert %{days: 14, impressions: 640, reactions: 7, comments: 2, reposts: 0, engagements: 9} = totals
    assert_in_delta totals.engagement_rate, 9 / 640, 1.0e-9

    # Only the last two days; today is not complete, so it is never stored.
    assert [%{impressions: 600, days: 2}] =
             SocialPosts.list_daily_totals(days: 2, account: personal.handle)
  end

  test "keeps LinkedIn post text for six months and its numbers for a year; X posts are untouched", %{n: n} do
    insert = fn platform, days_ago ->
      %SocialPost{
        platform: platform,
        external_id: "#{platform}-#{n}-#{days_ago}",
        account_id: "acct",
        account_handle: "Page",
        url: "https://example.com",
        text: "Post text",
        format: "text",
        posted_at: DateTime.utc_now() |> DateTime.add(-days_ago, :day) |> DateTime.truncate(:second),
        metrics_updated_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()
    end

    recent = insert.("linkedin", 100)
    half_year = insert.("linkedin", 200)
    old = insert.("linkedin", 400)
    old_x = insert.("x", 400)

    SocialPosts.prune_linkedin()

    assert Repo.reload!(recent).text == "Post text"
    assert Repo.reload!(half_year).text == ""
    refute Repo.reload(old)
    assert Repo.reload!(old_x).text == "Post text"
  end
end
