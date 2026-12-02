defmodule Bonfire.Gatherings.Repo.Migrations.EventMembership do
  @moduledoc false
  use Ecto.Migration

  # Gives the events made here before attendance had its own option the `open` membership, which answering them now needs.
  def up, do: Bonfire.Gatherings.EventMembershipDataMigration.up()
  def down, do: :ok
end
