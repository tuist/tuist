defmodule Atlas.DomainSecurity.Monitor do
  use Atlas.Schema

  import Ecto.Changeset

  @host ~r/\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/
  @fields ~w(name profile selectors target expires auto_renew trademark dispute enabled)a
  schema "domain_monitors" do
    field :name, :string
    field :profile, :string
    field :selectors, {:array, :string}, default: []
    field :target, :string
    field :expires, :date
    field :auto_renew, :boolean
    field :trademark, :string
    field :dispute, :string
    field :enabled, :boolean, default: true
    field :result, :map, default: %{}
    field :checked_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  def serialize(monitor), do: Map.take(monitor, [:id, :checked_at, :result | @fields])

  def changeset(monitor, attrs) do
    monitor
    |> cast(attrs, @fields)
    |> validate_required([:name, :profile, :enabled, :selectors])
    |> validate_inclusion(:profile, ~w(mail web parked watch))
    |> validate_format(:name, @host, message: "must look like example.com")
    |> validate_length(:name, max: 253, count: :bytes)
    |> validate_format(:target, @host, message: "must look like example.com")
    |> validate_length(:target, max: 253, count: :bytes)
    |> validate_length(:trademark, max: 1000)
    |> validate_length(:dispute, max: 2000)
    |> validate_length(:selectors, max: 10)
    |> validate_change(:selectors, fn key, values ->
      if Enum.all?(values, &(is_binary(&1) and Regex.match?(~r/\A[a-zA-Z0-9_-]{1,63}\z/, &1))),
        do: [],
        else: [{key, "invalid DKIM selector"}]
    end)
    |> unique_constraint(:name, message: "is already monitored")
  end
end
