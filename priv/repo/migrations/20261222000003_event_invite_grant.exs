defmodule Bonfire.Gatherings.Repo.Migrations.EventInviteGrant do
  @moduledoc false
  use Ecto.Migration

  # Lets those who can see an event that hasn't ended, and isn't invite only, invite to it.
  def up, do: Bonfire.Gatherings.EventInviteGrantDataMigration.up()
  def down, do: :ok
end
