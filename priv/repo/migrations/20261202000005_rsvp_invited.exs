defmodule Bonfire.Gatherings.Repo.Migrations.RSVPInvited do
  @moduledoc false
  use Ecto.Migration

  # the invitation's virtual, and the unique index made again over the four types (it has no total view)
  def up, do: Bonfire.Gatherings.RSVP.Migration.migrate_rsvp_invited(:up)
  def down, do: Bonfire.Gatherings.RSVP.Migration.migrate_rsvp_invited(:down)
end
