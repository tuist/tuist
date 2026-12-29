defmodule Tuist.Builds.BuildTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Builds.Build

  test "a parsed outcome beats processing errors and placeholders in every delivery order" do
    for outcome <- ["success", "failure"] do
      statuses = ["processing", "failed_processing", outcome]

      for first <- statuses, second <- statuses -- [first] do
        [last] = statuses -- [first, second]

        winner =
          [first, second, last]
          |> Enum.map(fn status -> Build.to_buffer_map(%Build{status: status, inserted_at: ~N[2026-01-01 00:00:00]}) end)
          |> Enum.max_by(& &1.updated_at, NaiveDateTime)

        assert winner.status == outcome
      end
    end
  end

  describe "create_changeset/2" do
    @valid_attrs %{
      id: "B12673DA-1345-4077-BB30-D7576FEACE09",
      duration: 120,
      macos_version: "11.2.3",
      xcode_version: "12.4",
      is_ci: true,
      model_identifier: "Mac15,6",
      scheme: "App",
      project_id: 1,
      account_id: 1,
      status: "success",
      inserted_at: ~U[2023-10-01 12:00:00Z]
    }

    test "is valid when contains all necessary attributes" do
      changeset = Build.create_changeset(%Build{}, @valid_attrs)
      assert changeset.valid?
    end

    test "normalizes optional build start timestamps without inferring them from upload time" do
      changeset = Build.create_changeset(%Build{}, @valid_attrs)
      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :started_at) == nil

      changeset = Build.create_changeset(%Build{}, Map.put(@valid_attrs, :started_at, ~U[2023-10-01 11:59:00.123456Z]))
      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :started_at) == ~N[2023-10-01 11:59:00.123456]
      assert Build.to_buffer_map(Ecto.Changeset.apply_changes(changeset)).started_at == ~N[2023-10-01 11:59:00.123456]
    end

    test "rejects invalid build start timestamps" do
      changeset = Build.create_changeset(%Build{}, Map.put(@valid_attrs, :started_at, "not-a-date"))
      assert "is invalid" in errors_on(changeset).started_at
    end

    test "ensures id is present" do
      changeset = Build.create_changeset(%Build{}, Map.delete(@valid_attrs, :id))
      assert "can't be blank" in errors_on(changeset).id
    end

    test "ensures id is a valid UUID" do
      changeset = Build.create_changeset(%Build{}, Map.put(@valid_attrs, :id, "invalid"))
      assert "is invalid" in errors_on(changeset).id
    end

    test "ensures duration is present" do
      changeset = Build.create_changeset(%Build{}, Map.delete(@valid_attrs, :duration))
      assert "can't be blank" in errors_on(changeset).duration
    end

    test "ensures is_ci is present" do
      changeset = Build.create_changeset(%Build{}, Map.delete(@valid_attrs, :is_ci))
      assert "can't be blank" in errors_on(changeset).is_ci
    end

    test "ensures project_id is present" do
      changeset = Build.create_changeset(%Build{}, Map.delete(@valid_attrs, :project_id))
      assert "can't be blank" in errors_on(changeset).project_id
    end

    test "ensures account_id is present" do
      changeset = Build.create_changeset(%Build{}, Map.delete(@valid_attrs, :account_id))
      assert "can't be blank" in errors_on(changeset).account_id
    end

    test "ensures status is present" do
      changeset = Build.create_changeset(%Build{}, Map.delete(@valid_attrs, :status))
      assert "can't be blank" in errors_on(changeset).status
    end

    test "ensures status is a valid value" do
      invalid_attrs = Map.put(@valid_attrs, :status, :invalid_status)
      changeset = Build.create_changeset(%Build{}, invalid_attrs)
      assert "is invalid" in errors_on(changeset).status
    end

    test "is valid when status is :failure" do
      attrs = Map.put(@valid_attrs, :status, :failure)
      changeset = Build.create_changeset(%Build{}, attrs)
      assert changeset.valid?
    end

    test "is valid when ci_provider is a valid value" do
      attrs = Map.put(@valid_attrs, :ci_provider, :github)
      changeset = Build.create_changeset(%Build{}, attrs)
      assert changeset.valid?
    end

    test "ensures ci_provider is a valid value" do
      invalid_attrs = Map.put(@valid_attrs, :ci_provider, :invalid_provider)
      changeset = Build.create_changeset(%Build{}, invalid_attrs)
      assert "is invalid" in errors_on(changeset).ci_provider
    end

    test "is valid with optional CI metadata fields" do
      attrs =
        Map.merge(@valid_attrs, %{
          ci_run_id: "run-123",
          ci_project_handle: "org/repo",
          ci_host: "github.com",
          ci_provider: "github"
        })

      changeset = Build.create_changeset(%Build{}, attrs)
      assert changeset.valid?
    end

    test "is valid with custom_tags" do
      attrs = Map.put(@valid_attrs, :custom_tags, ["nightly", "release", "staging"])
      changeset = Build.create_changeset(%Build{}, attrs)
      assert changeset.valid?
    end

    test "is valid with custom_values" do
      attrs = Map.put(@valid_attrs, :custom_values, %{"ticket" => "PROJ-1234", "runner" => "macos-14"})
      changeset = Build.create_changeset(%Build{}, attrs)
      assert changeset.valid?
    end

    test "rejects more than 50 custom_tags" do
      tags = Enum.map(1..51, fn i -> "tag#{i}" end)
      attrs = Map.put(@valid_attrs, :custom_tags, tags)
      changeset = Build.create_changeset(%Build{}, attrs)
      assert "cannot have more than 50 tags" in errors_on(changeset).custom_tags
    end

    test "rejects custom_tags longer than 50 characters" do
      long_tag = String.duplicate("a", 51)
      attrs = Map.put(@valid_attrs, :custom_tags, [long_tag])
      changeset = Build.create_changeset(%Build{}, attrs)
      assert "tag exceeds maximum length of 50 characters" in errors_on(changeset).custom_tags
    end

    test "rejects custom_tags with invalid characters" do
      attrs = Map.put(@valid_attrs, :custom_tags, ["invalid tag!"])
      changeset = Build.create_changeset(%Build{}, attrs)

      assert "tag contains invalid characters (only alphanumeric, hyphens, and underscores allowed)" in errors_on(
               changeset
             ).custom_tags
    end

    test "accepts custom_tags with alphanumeric, hyphens, and underscores" do
      attrs = Map.put(@valid_attrs, :custom_tags, ["valid-tag", "valid_tag", "validTag123"])
      changeset = Build.create_changeset(%Build{}, attrs)
      assert changeset.valid?
    end

    test "rejects more than 64 custom_values" do
      values = Map.new(1..65, fn i -> {"key#{i}", "value#{i}"} end)
      attrs = Map.put(@valid_attrs, :custom_values, values)
      changeset = Build.create_changeset(%Build{}, attrs)
      assert "cannot have more than 64 key-value pairs" in errors_on(changeset).custom_values
    end

    test "rejects custom_values with keys longer than 50 characters" do
      long_key = String.duplicate("a", 51)
      attrs = Map.put(@valid_attrs, :custom_values, %{long_key => "value"})
      changeset = Build.create_changeset(%Build{}, attrs)
      errors = errors_on(changeset).custom_values
      assert Enum.any?(errors, &String.contains?(&1, "exceeds maximum length of 50 characters"))
    end

    test "rejects custom_values with values longer than 500 characters" do
      long_value = String.duplicate("a", 501)
      attrs = Map.put(@valid_attrs, :custom_values, %{"key" => long_value})
      changeset = Build.create_changeset(%Build{}, attrs)
      errors = errors_on(changeset).custom_values
      assert Enum.any?(errors, &String.contains?(&1, "exceeds maximum length of 500 characters"))
    end
  end

  describe "to_buffer_map/1" do
    defp build_with(attrs) do
      struct!(
        %Build{
          id: "B12673DA-1345-4077-BB30-D7576FEACE09",
          duration: 120,
          is_ci: true,
          project_id: 1,
          account_id: 1,
          status: "success"
        },
        attrs
      )
    end

    test "virtual failure categories never enter the ingestion map" do
      buffer_map = Build.to_buffer_map(build_with(failure_category: "verification"))
      refute Map.has_key?(buffer_map, :failure_category)
    end

    test "versions a first write with its own inserted_at" do
      inserted_at = ~N[2023-10-01 12:00:00.000000]

      buffer_map = Build.to_buffer_map(build_with(inserted_at: inserted_at))

      assert buffer_map.updated_at == inserted_at
    end

    test "treats a supplied updated_at as a floor, not as the version to store" do
      buffer_map =
        Build.to_buffer_map(
          build_with(
            inserted_at: ~N[2023-10-01 12:00:00.000000],
            updated_at: ~N[2023-10-01 12:00:00.000001]
          )
        )

      assert NaiveDateTime.after?(buffer_map.updated_at, ~N[2023-10-01 12:00:00.000001])
    end

    test "keeps a floor that is ahead of the clock" do
      floor = NaiveDateTime.add(NaiveDateTime.utc_now(), 1, :hour)

      buffer_map =
        Build.to_buffer_map(build_with(inserted_at: ~N[2023-10-01 12:00:00.000000], updated_at: floor))

      assert buffer_map.updated_at == %{floor | microsecond: {elem(floor.microsecond, 0), 6}}
    end
  end
end
