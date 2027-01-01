defmodule Bonfire.Gatherings.Web.EventRSVPLive do
  @moduledoc "The answer block on an event's own page: the buttons, the viewer's answer, or why they can't answer; the counts; and for the organiser, who answered what. Loaded in one batch for all the blocks of a page by `Bonfire.Gatherings.LiveHandler.update_many/2`."
  use Bonfire.UI.Common.Web, :stateful_component

  alias Bonfire.Gatherings.Web.EventStatusLive
  alias Bonfire.Gatherings.Web.Preview.EventLive

  prop object, :any, required: true
  prop viewing_main_object, :boolean, default: false

  # where the event's organiser takes bookings: people go there (see `buttons/1`)
  prop participation_url, :string, default: nil

  # what the viewer may do with the event, as loaded with the page: whether they may join a remote one is read from it
  prop object_boundary, :any, default: nil

  # the viewer's answer: `:going`, `:interested`, `:not_going` or nil
  prop my_answer, :any, default: nil

  # `%{going: n, interested: n}`, nil until loaded
  prop counts, :any, default: nil
  # `[%{answer:, person:}]`, only for the organiser
  prop answers_list, :any, default: nil

  # why the viewer may not answer (see `blocked_text/1`), nil when they may or the reason isn't known
  prop blocked, :any, default: nil

  # the viewer clicked Change, so the buttons are back until they answer
  data editing, :boolean, default: false

  # a click here replaces the button clicked, so its replacement takes the focus; opening the page must not
  data acted, :boolean, default: false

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
  # the people invited who haven't answered, only for the organiser
  prop invited_list, :any, default: nil

  # set by `Bonfire.UI.Social.Activity.JoinRequestActionsLive` once the organiser decides a listed request: `%{request_id:, status:}`
  prop request_decided, :any, default: nil

  @doc "Whether people can only attend once invited or accepted, read from the membership the page loaded with the event's boundary (false when it didn't). A remote event stored as invite only may just be on a host that takes no answers from here, so of those only the ones to ask at count."
  def closed?(object, object_boundary) do
    with %MapSet{} = acl_ids <- e(object_boundary, :membership_acl_ids, nil),
         slug = Bonfire.Boundaries.Presets.membership_slug_from_acl_ids(acl_ids) do
      case Bonfire.Boundaries.Presets.dimension_slug_meta(:membership, slug)[:join_mode] do
        "request" -> true
        "invite" -> Bonfire.Social.is_local?(object)
        _ -> false
      end
    else
      _ -> false
    end
  end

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
  The buttons: the answer and its label. A click only answers; the answer then takes the place of the buttons (`Bonfire.Gatherings.Web.EventStatusLive`).

  For an event with a participation link (`participation_link?`), people go on the organiser's site, so there is no going button, and not going reads "Not interested". Limitation: an answer of going given before the event had a link stays stored and listed (see `answers/1`), only it can't be given any more here.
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

  @doc "What a button says: going is \"Ask to attend\" where the viewer may only ask (and is not going yet, which the caller says), and \"Requested\" (`my_request: :requested`) while the organiser has not decided."
  def button_label(:going, _text, _ask_to_attend, :requested), do: l("Requested")
  def button_label(:going, _text, true, _my_request), do: l("Ask to attend")
  def button_label(_answer, text, _ask_to_attend, _my_request), do: text

  # a pending request comes before an earlier answer, which stays recorded until the organiser decides
  defp standing(:requested, _my_answer), do: :requested
  defp standing(_, my_answer) when my_answer in [:going, :interested, :not_going], do: my_answer
  defp standing(_, _), do: nil

  # shown even to someone who may not answer: that right can be lost after answering, and the answer still stands
  defp shown_answer(%{ended: ended, rsvp_enabled: enabled, editing: editing} = assigns) do
    if !ended && !(enabled && editing), do: standing(assigns.my_request, assigns.my_answer)
  end

  defp chosen(my_request, my_answer) do
    case standing(my_request, my_answer) do
      :requested -> :going
      answer -> answer
    end
  end

  defp focused?(nil, _answer, index), do: index == 0
  defp focused?(chosen, answer, _index), do: chosen == answer

  defp answer_text(:requested, _), do: l("You asked to attend")
  defp answer_text(:going, _), do: l("You're going")
  defp answer_text(:interested, _), do: l("You're interested")
  defp answer_text(:not_going, true), do: l("You're not interested")
  defp answer_text(:not_going, _), do: l("You're not going")

  defp answer_icon(:requested), do: "ph:clock-duotone"
  defp answer_icon(:going), do: "ph:check-circle-duotone"
  defp answer_icon(:interested), do: "ph:star-duotone"
  defp answer_icon(:not_going), do: "ph:x-circle-duotone"

  # the icon, title and line for why the viewer may not answer. Remote events have one reason, as we store the same membership for invite only and for hosts that take no answers
  defp blocked_text(:invite_only),
    do: {"ph:lock-duotone", l("Invite only"), l("Only people the organiser invites can attend.")}

  defp blocked_text(:local_members),
    do:
      {"ph:users-three-duotone", l("Local members only"),
       l("Only people with an account on this instance can attend.")}

  defp blocked_text(:hosted_elsewhere),
    do:
      {"ph:globe-duotone", l("You can't answer from here"),
       l("See the event on its own site for how to attend.")}

  defp blocked_text(_), do: nil

  defp show_box?(assigns) do
    !!(assigns.participation_url || assigns.ended || blocked_text(assigns.blocked) ||
         shown_answer(assigns) ||
         (assigns.rsvp_enabled && assigns.counts))
  end

  # nil for a link to the event's own page elsewhere, where there may be nothing to book
  defp booking_host(url) when is_binary(url) do
    if !EventLive.event_page_link?(url), do: Bonfire.Common.URIs.base_domain(url)
  end

  defp booking_host(_), do: nil

  # with a booking link above them there are only two buttons, side by side at any width
  defp buttons_class(nil), do: "grid grid-cols-2 gap-2 @md:grid-cols-3"
  defp buttons_class(_url), do: "grid grid-cols-2 gap-2"

  # in a narrow box the first button has its own row, as three labels don't fit in one
  defp button_class(answer, my_answer, index, url) do
    filled? = if my_answer, do: answer == my_answer, else: index == 0 and is_nil(url)

    [
      "btn h-auto min-h-10 py-2",
      if(index == 0 and is_nil(url), do: "col-span-2 @md:col-span-1"),
      if(filled?,
        do: "border-base-content bg-base-content text-base-100 hover:opacity-90",
        else: "btn-outline border-divider"
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp past_answer_text(:going), do: l("You said you were going")
  defp past_answer_text(:interested), do: l("You were interested")
  defp past_answer_text(:not_going), do: l("You couldn't go")
  defp past_answer_text(_), do: nil

  defp names(people), do: Enum.map_join(people, ", ", &person_name(&1.person))

  defp person_name(person),
    do: e(person, :profile, :name, nil) || e(person, :character, :username, nil)

  def count_text(%{going: n}, :going), do: l("%{count} going", count: n)
  def count_text(%{interested: n}, :interested), do: l("%{count} interested", count: n)
end
