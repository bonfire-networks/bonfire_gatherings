defmodule Bonfire.Gatherings.RSVP.Invited do
  @moduledoc "The invitation to an event: a `Needle.Virtual` with an `Edge` (the invited person as subject, the event as object), as `Going` is. The activity's subject is the person who invited, not the edge's. It is not an answer, so it has no count and no total view; the person's answer replaces it."
  use Needle.Virtual,
    otp_app: :bonfire_gatherings,
    table_id: "5ATTENDANCE1NV1TED00000000",
    source: "bonfire_gatherings_rsvp_invited"

  alias Bonfire.Data.Edges.Edge
  alias Bonfire.Gatherings.RSVP.Invited
  alias Needle.Changesets

  virtual_schema do
    has_one(:edge, Edge, foreign_key: :id)
  end

  def changeset(invited \\ %Invited{}, params), do: Changesets.cast(invited, params, [])
end
