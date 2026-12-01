defmodule Bonfire.Gatherings.RSVP.Going do
  @moduledoc "The answer \"going\" to an event: a `Needle.Virtual` with an `Edge` (the person as subject, the event as object), as `Bonfire.Data.Social.Like` is. Its count per event comes from the edge total view."
  use Needle.Virtual,
    otp_app: :bonfire_gatherings,
    table_id: "5ATTENDANCEG01NG0000000000",
    source: "bonfire_gatherings_rsvp_going"

  alias Bonfire.Data.Edges.Edge
  alias Bonfire.Gatherings.RSVP.Going
  alias Needle.Changesets

  virtual_schema do
    has_one(:edge, Edge, foreign_key: :id)
  end

  def changeset(going \\ %Going{}, params), do: Changesets.cast(going, params, [])
end
