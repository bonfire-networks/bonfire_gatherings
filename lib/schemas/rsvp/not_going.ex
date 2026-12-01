defmodule Bonfire.Gatherings.RSVP.NotGoing do
  @moduledoc "The answer \"not going\" to an event: a `Needle.Virtual` with an `Edge` (the person as subject, the event as object), as `Bonfire.Data.Social.Like` is. It has no public count, so no total view is made for it."
  use Needle.Virtual,
    otp_app: :bonfire_gatherings,
    table_id: "5ATTENDANCEN0TG01NG0000000",
    source: "bonfire_gatherings_rsvp_not_going"

  alias Bonfire.Data.Edges.Edge
  alias Bonfire.Gatherings.RSVP.NotGoing
  alias Needle.Changesets

  virtual_schema do
    has_one(:edge, Edge, foreign_key: :id)
  end

  def changeset(not_going \\ %NotGoing{}, params),
    do: Changesets.cast(not_going, params, [])
end
