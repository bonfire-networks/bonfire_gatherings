defmodule Bonfire.Gatherings.Repo.Migrations.RemoteEventMembership do
  @moduledoc false
  use Ecto.Migration

  # Gives events hosted elsewhere the membership their host's document says, where ingest left them without one or still open to requests though invite only.
  def up, do: Bonfire.Gatherings.RemoteEventMembershipDataMigration.up()
  def down, do: :ok
end
