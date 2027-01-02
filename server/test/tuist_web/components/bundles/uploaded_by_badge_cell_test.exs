defmodule TuistWeb.Bundles.UploadedByBadgeCellTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias TuistWeb.Bundles.UploadedByBadgeCell

  test "distinguishes detached uploaders from CI and prefers a personal account name" do
    for {account, user_id, label} <- [
          {nil, 42, "user:42"},
          {nil, nil, "CI"},
          {%{user_id: nil, name: "organization"}, nil, "CI"},
          {%{user_id: nil, name: "renamed"}, 42, "user:42"},
          {%{user_id: 73, name: "other"}, 42, "user:42"},
          {%{user_id: 42, name: "person"}, 42, "person"}
        ] do
      bundle = %{uploaded_by_account: account, uploaded_by_user_id: user_id}
      assert render_component(&UploadedByBadgeCell.bundle_uploaded_by_badge_cell/1, bundle: bundle) =~ label
    end
  end
end
