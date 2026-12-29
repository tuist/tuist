defmodule Tuist.Marketing.Content do
  @moduledoc """
  Aggregates marketing content across sources (blog posts, case studies).
  """
  alias Tuist.Marketing.Blog
  alias Tuist.Marketing.Customers
  alias Tuist.Marketing.Customers.CaseStudy

  def get_entries(locale \\ "en") do
    posts = Enum.map(Blog.current_posts(), &{:post, &1})
    case_studies = Enum.map(Customers.get_case_studies(locale), &{:case_study, &1})

    Enum.sort_by(posts ++ case_studies, &get_entry_date/1, {:desc, DateTime})
  end

  def get_entry_categories do
    get_entries()
    |> Enum.map(&get_entry_category/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  def get_entry_title(entry), do: entry_data(entry).title
  def get_entry_excerpt(entry), do: entry_data(entry).excerpt
  def get_entry_body(entry), do: entry_data(entry).body
  def get_entry_href(entry), do: entry_data(entry).href
  def get_entry_slug(entry), do: entry_data(entry).slug

  def get_entry_image_url({:post, post}, post_image_url) when is_function(post_image_url, 1) do
    post_image_url.(post)
  end

  # Case studies only carry a path when their front matter names one; the
  # web layer derives the generated card otherwise.
  def get_entry_image_url({:case_study, %{og_image_path: nil}}, _post_image_url), do: nil

  def get_entry_image_url({:case_study, case_study}, _post_image_url) do
    Tuist.Environment.app_url(path: case_study.og_image_path, marketing: true)
  end

  def get_entry_date(entry), do: entry_data(entry).date
  def get_entry_category(entry), do: entry_data(entry).category
  def get_entry_author_name(entry), do: entry_data(entry).author_name
  def get_entry_url(entry), do: entry_data(entry).url
  def external_link?(entry), do: entry_data(entry).external_link

  defp entry_data({:post, post}) do
    %{
      title: post.title,
      excerpt: post.excerpt,
      body: post.body,
      href: post.slug,
      slug: post.slug,
      date: post.date,
      category: post.category,
      author_name: Blog.get_post_author_name(post),
      url: Tuist.Environment.app_url(path: post.slug),
      external_link: false
    }
  end

  defp entry_data({:case_study, case_study}) do
    %{
      title: case_study.title,
      excerpt: case_study.excerpt,
      body: case_study.body,
      href: CaseStudy.href(case_study),
      slug: case_study.slug,
      date: DateTime.new!(case_study.date, ~T[00:00:00], "Etc/UTC"),
      category: "case-studies",
      author_name: case_study.company,
      url: case_study_url(case_study),
      external_link: CaseStudy.external?(case_study)
    }
  end

  defp case_study_url(case_study) do
    if CaseStudy.external?(case_study) do
      CaseStudy.href(case_study)
    else
      Tuist.Environment.app_url(path: case_study.slug)
    end
  end
end
