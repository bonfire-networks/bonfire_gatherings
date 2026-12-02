defmodule Bonfire.Gatherings.Web.EventRSVPLive do
  @moduledoc "The answer block on an event's own page: going, interested and not going buttons (for a signed-in viewer, on a local event or a remote one whose host takes answers), the counts of going and interested (for everyone), and for the organiser the list of who answered what. Loaded for all the blocks of a page at once by `Bonfire.Gatherings.LiveHandler.update_many/2`, as a like's state is."
  use Bonfire.UI.Common.Web, :stateful_component

  prop object, :any, required: true
  prop viewing_main_object, :boolean, default: false

  # what the viewer may do with the event, as loaded with the page: whether they may join a remote one is read from it
  prop object_boundary, :any, default: nil

  # the viewer's answer: `:going`, `:interested`, `:not_going` or nil
  prop my_answer, :any, default: nil
  # `%{going: n, interested: n}`, nil until loaded
  prop counts, :any, default: nil
  # `[%{answer:, person:}]`, only for the organiser
  prop answers_list, :any, default: nil

  # nil until loaded; a local event can be answered, and so can a remote one whose host takes answers over ActivityPub
  prop rsvp_enabled, :any, default: nil

  def update_many(assigns_sockets),
    do: Bonfire.Gatherings.LiveHandler.update_many(assigns_sockets, caller_module: __MODULE__)

  @doc "The buttons: the answer and its label. Each is the trigger of a dropdown: Boost for going and interested, Hide for not going."
  def buttons do
    [
      {:going, l("Going")},
      {:interested, l("Interested")},
      {:not_going, l("Not going")}
    ]
  end

  def count_text(%{going: n}, :going), do: l("%{count} going", count: n)
  def count_text(%{interested: n}, :interested), do: l("%{count} interested", count: n)
end
