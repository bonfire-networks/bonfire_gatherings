defmodule Bonfire.Gatherings.Web.EventRSVPLive do
  @moduledoc "The answer block on an event's own page: going, interested and not going buttons (for a signed-in viewer, on a local event or a remote one whose host takes answers), the counts of going and interested (for everyone), and for the organiser the list of who answered what. Loaded for all the blocks of a page at once by `Bonfire.Gatherings.LiveHandler.update_many/2`, as a like's state is."
  use Bonfire.UI.Common.Web, :stateful_component

  prop object, :any, required: true
  prop viewing_main_object, :boolean, default: false

  # the event sends people to its organiser's site to go (see `buttons/1`)
  prop participation_link, :boolean, default: false

  # what the viewer may do with the event, as loaded with the page: whether they may join a remote one is read from it
  prop object_boundary, :any, default: nil

  # the viewer's answer: `:going`, `:interested`, `:not_going` or nil
  prop my_answer, :any, default: nil

  # whether the viewer boosted the event: set by the boost handler (`Bonfire.Social.Boosts.LiveHandler`) when the Boost entry is clicked, whose event this component receives
  prop my_boost, :any, default: nil
  # `%{going: n, interested: n}`, nil until loaded
  prop counts, :any, default: nil
  # `[%{answer:, person:}]`, only for the organiser
  prop answers_list, :any, default: nil

  # nil until loaded; whether the viewer may join the event (its membership grants that, and for a remote one only when its host takes answers over ActivityPub)
  prop rsvp_enabled, :any, default: nil

  # the viewer may not join the event but may ask to attend it, so going is a request
  prop ask_to_attend, :any, default: nil
  # the event has ended, so there is nothing left to answer
  prop ended, :any, default: nil
  # `:requested` while the viewer has asked to attend, and the organiser has not decided yet
  prop my_request, :any, default: nil
  # `[%{request:, person:}]`, only for the organiser
  prop requests_list, :any, default: nil

  # set by `Bonfire.UI.Social.Activity.JoinRequestActionsLive` once the organiser decides a listed request: `%{request_id:, status:}`
  prop request_decided, :any, default: nil

  def update_many(assigns_sockets) do
    # a decision, or an answer to the viewer's request, is only that message, without the assigns the batch preload reads
    {_messages, others} =
      Enum.split_with(assigns_sockets, fn {assigns, _} ->
        assigns[:request_decided] || assigns[:request_answered]
      end)

    loaded =
      if others == [],
        do: %{},
        else:
          others
          |> Bonfire.Gatherings.LiveHandler.update_many(caller_module: __MODULE__)
          |> Enum.zip(others)
          |> Map.new(fn {socket, {assigns, _}} -> {assigns.id, socket} end)

    assigns_sockets
    |> Enum.map(fn {assigns, socket} ->
      cond do
        assigns[:request_decided] ->
          after_decision(socket, assigns.request_decided)

        assigns[:request_answered] ->
          Bonfire.Gatherings.LiveHandler.refresh_answered(socket)

        true ->
          socket = Map.fetch!(loaded, assigns.id)

          # so an answer from the event's host finds this block by its event
          if object_id = id(e(assigns(socket), :object, nil)),
            do: Bonfire.UI.Common.ComponentID.register_alias(__MODULE__, object_id, assigns.id)

          socket
      end
    end)
    |> Bonfire.UI.Common.listen_for_request_answers(:my_request)
  end

  # an approved request makes the person going, so the counts and lists change; a declined one stays listed as declined, and nothing else changes
  defp after_decision(socket, %{status: :approved}),
    do: Bonfire.Gatherings.LiveHandler.refresh_lists(socket)

  defp after_decision(socket, _decision), do: socket

  @doc """
  The buttons: the answer and its label. Each is the trigger of a dropdown: Boost for going and interested, Hide for not going.

  For an event with a participation link (`participation_link?`), people go on the organiser's site, so there is no going button, and not going reads "Not interested", with its Hide option. Limitation: an answer of going given before the event had a link stays stored and listed (see `answers/1`), only it can't be given any more here.
  """
  def buttons(participation_link? \\ false)

  def buttons(true), do: [{:interested, l("Interested")}, {:not_going, l("Not interested")}]

  def buttons(false) do
    [
      {:going, l("Going")},
      {:interested, l("Interested")},
      {:not_going, l("Not going")}
    ]
  end

  @doc "The answers the organiser's list shows: every answer given, so a going given before the event had a participation link is still listed."
  def answers(true), do: [{:going, l("Going")} | buttons(true)]
  def answers(false), do: buttons(false)

  @doc "Where a visitor who is not signed in goes to answer: the remote interaction page, to join from their own instance, which looks the event up by its id."
  def remote_interaction_url(object, context) do
    Bonfire.UI.Common.remote_interaction_url(
      "join",
      e(object, :post_content, :name, nil) || e(object, :name, nil),
      id(object),
      context
    )
  end

  @doc "What a button says: going is \"Ask to attend\" where the viewer may only ask (and is not going yet, which the caller says), and \"Requested\" (`my_request: :requested`) once they have."
  def button_label(:going, _text, _ask_to_attend, :requested), do: l("Requested")
  def button_label(:going, _text, true, _my_request), do: l("Ask to attend")
  def button_label(_answer, text, _ask_to_attend, _my_request), do: text

  @doc "What the viewer of an ended event is told of the answer they gave, in place of the buttons; nil when they gave none (an invitation is not one)."
  def past_answer_text(:going), do: l("You said you were going")
  def past_answer_text(:interested), do: l("You were interested")
  def past_answer_text(:not_going), do: l("You couldn't go")
  def past_answer_text(_), do: nil

  def count_text(%{going: n}, :going), do: l("%{count} going", count: n)
  def count_text(%{interested: n}, :interested), do: l("%{count} interested", count: n)
end
