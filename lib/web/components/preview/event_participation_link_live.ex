defmodule Bonfire.Gatherings.Web.EventParticipationLinkLive do
  @moduledoc "The link to where the event's organiser takes bookings: in the answer block, or on its own for an event that has no block (one made from a link in a post)."
  use Bonfire.UI.Common.Web, :stateless_component

  # not imported: `EventLive` renders this component, so a compile-time dependency would be circular
  alias Bonfire.Gatherings.Web.Preview.EventLive

  prop id, :string, required: true
  prop url, :string, required: true
  prop class, :css_class, default: nil
end
