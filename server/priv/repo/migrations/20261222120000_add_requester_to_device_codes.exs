defmodule Tuist.Repo.Migrations.AddRequesterToDeviceCodes do
  @moduledoc """
  Records who started a standard device flow (`POST /api/auth/device_codes`):
  the IP address and user agent of that request. The approval page offers the
  one-click confirmation of a prefilled link only to a browser on the same IP
  address, and shows the address and the code's age; approvals log both
  addresses. Link-based codes record the approving browser's IP address
  instead. Nullable: codes created before this have no requester.
  """
  use Ecto.Migration

  def change do
    alter table(:device_codes) do
      add :requester_ip, :string
      add :requester_user_agent, :string
    end
  end
end
