defmodule Bonfire.Gatherings.RSVP.Migration do
  @moduledoc false
  import Ecto.Migration
  import Needle.Migration
  import Bonfire.Data.Edges.Edge.Migration
  import Bonfire.Data.Edges.EdgeTotal.Migration
  alias Bonfire.Gatherings.RSVPs
  alias Bonfire.Gatherings.RSVP.{Going, Interested}

  @unique_index_name "gatherings_rsvp"

  def migrate_rsvp_views() do
    for answer <- RSVPs.possible_answers(), do: migrate_virtual(answer)
  end

  def migrate_rsvp_unique_index(),
    do: migrate_one_of_types_unique_index(@unique_index_name, RSVPs.possible_answers())

  # only the answers shown as a count to everyone
  def migrate_rsvp_total_views() do
    migrate_edge_total_view(Going)
    migrate_edge_total_view(Interested)
  end

  def migrate_rsvp(dir \\ direction())

  def migrate_rsvp(:up) do
    migrate_rsvp_views()
    migrate_rsvp_unique_index()
    migrate_rsvp_total_views()
  end

  def migrate_rsvp(:down) do
    migrate_rsvp_total_views()
    migrate_rsvp_unique_index()
    migrate_rsvp_views()
  end
end
