defmodule Bonfire.Gatherings.Repo.Migrations.RSVP do
  @moduledoc false
  use Ecto.Migration

  # the virtuals, the unique index and the total views are created on the way up and dropped on the way down, by their `direction()`
  def up, do: Bonfire.Gatherings.RSVP.Migration.migrate_rsvp(:up)
  def down, do: Bonfire.Gatherings.RSVP.Migration.migrate_rsvp(:down)
end
