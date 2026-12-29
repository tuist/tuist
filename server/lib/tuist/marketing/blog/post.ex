defmodule Tuist.Marketing.Blog.Post do
  @moduledoc ~S"""
  This module defines the Post struct used to represent blog posts in the Tuist marketing website.
  Posts are loaded from markdown files and parsed into this struct by NimblePublisher.
  """
  @enforce_keys [:categories, :date, :excerpt, :slug, :title, :body]
  defstruct [
    :categories,
    :date,
    :excerpt,
    :slug,
    :title,
    :live,
    :type,
    :interviewee_avatar,
    :interviewee_name,
    :interviewee_x_handle,
    :author,
    :body,
    :body_template,
    :interviewee_role,
    :image_url,
    :tags,
    :category,
    :archived,
    :highlighted,
    :og_image_path,
    :cta_title
  ]

  def build(_filename, attrs, body) do
    title = String.trim_trailing(attrs["title"], ".")

    struct!(__MODULE__,
      categories: attrs["categories"],
      date: attrs["date"],
      excerpt: attrs["excerpt"],
      slug: attrs["slug"],
      title: title,
      live: attrs["live"] || false,
      type: attrs["type"],
      interviewee_avatar: attrs["interviewee_avatar"],
      interviewee_name: attrs["interviewee_name"],
      interviewee_role: attrs["interviewee_role"],
      interviewee_x_handle: attrs["interviewee_x_handle"],
      body: body,
      body_template: attrs["body_template"],
      author: attrs["author"],
      image_url: attrs["image_url"],
      category: attrs["category"],
      tags: attrs["tags"] || [],
      archived: attrs["archived"] == true,
      highlighted: attrs["highlighted"] || false,
      og_image_path: attrs["og_image_path"],
      cta_title: attrs["cta_title"]
    )
  end
end
