defmodule Bonfire.Gatherings.RSVP.Interested do
  @moduledoc "The answer \"interested\" to an event: a `Needle.Virtual` with an `Edge` (the person as subject, the event as object), as `Bonfire.Data.Social.Like` is. Its count per event comes from the edge total view."
  use Needle.Virtual,
    otp_app: :bonfire_gatherings,
    table_id: "5ATTENDANCE1NTERESTED00000",
    source: "bonfire_gatherings_rsvp_interested"

  alias Bonfire.Data.Edges.Edge
  alias Bonfire.Gatherings.RSVP.Interested
  alias Needle.Changesets

  virtual_schema do
    has_one(:edge, Edge, foreign_key: :id)
  end

  def changeset(interested \\ %Interested{}, params),
    do: Changesets.cast(interested, params, [])
end
