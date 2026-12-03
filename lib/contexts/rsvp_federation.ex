defmodule Bonfire.Gatherings.RSVPs.Federation do
  @moduledoc """
  Sends a local person's answer to an event hosted elsewhere, as the activity its host reads, to the event's organiser alone.

  `Bonfire.Gatherings.RSVPs.answer/4` calls it with `federation_module: #{inspect(__MODULE__)}`, for the answer's edge, the `:event` and the `:answer` (`:going`, `:interested` or `:not_going`). What goes out depends on how the event's host takes answers (its dialect, read from the event's own document and the host's cached software when the answer is sent):

  - `join`: going is a `Join` of the event. Interested is a `TentativeAccept`, only to a host whose software is known to read one, and nothing to any other. Not going withdraws the earlier answer, and sends nothing when there is none.
  - `accept`: going is an `Accept`, interested a `TentativeAccept`, not going a `Reject`, each of the event. A change first withdraws the earlier answer.
  - `none`: nothing.

  An earlier answer is withdrawn by a `Leave` when it was a `Join` and the host's software is known to read one, and by an `Undo` embedding it otherwise. The activity withdrawn is then deleted here, so each person has at most one live answer activity per event.

  The software of a host is only read from what is already cached: nothing is fetched.

  `Bonfire.Gatherings.RSVPs.invite/4` calls it with `federation_module: #{inspect(__MODULE__)}` for a new invitation of a person elsewhere (also a nudge), with the `:event` and the `:invitee`. An `Invite` of the event goes from the inviter to the invitee alone, never to the inviter's followers.

  It also receives the answers of people elsewhere to events hosted here (`ap_receive_activity/3`).
  """
  use Bonfire.Common.Utils
  use Bonfire.Common.Repo
  import Untangle
  import Ecto.Query

  alias ActivityPub.Actor
  alias ActivityPub.Object
  alias ActivityPub.Queries
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.RSVPs

  @behaviour Bonfire.Federate.ActivityPub.FederationModules
  # what we send is asked for by name (the `federation_module` option); what is claimed here is only what arrives. Each is paired with the type of its object, so the same activities of a group (`Join`, `Leave`, an `Accept` of a `Join`) and of a follow or like stay with their own modules. An `Undo` is paired with the type of the activity it undoes (and, for a `Join`, with the type of what it joined, as a group's `Join` is undone by its own module)
  def federation_module,
    do: [
      {"Join", "Event"},
      {"Leave", "Event"},
      {"Accept", "Event"},
      {"TentativeAccept", "Event"},
      {"Reject", "Event"},
      {"Undo", {"Join", "Event"}},
      {"Undo", "Accept"},
      {"Undo", "TentativeAccept"},
      {"Undo", "Reject"}
    ]

  # what a remote person's activity says their answer is
  @received_answers %{
    "Join" => :going,
    "Accept" => :going,
    "TentativeAccept" => :interested,
    "Reject" => :not_going
  }

  # the software (nodeinfo name) known to read a `TentativeAccept` of an event as "interested"
  @tentative_software ["bonfire", "catodon"]
  # the software known to read a `Leave` of an event; any other is sent an `Undo` of the `Join`
  @leave_software ["mobilizon", "catodon"]
  # the software whose hosts take an `Accept`, `TentativeAccept` or `Reject` of the event rather than a `Join`
  @accept_software ["friendica", "hubzilla", "streams", "forte"]
  # what our answers are, and so what a later answer withdraws
  @answer_types ["Join", "TentativeAccept", "Accept", "Reject"]

  @doc "Sends what the person did about the event. An answer: withdraws their earlier answer to the event if there is one, then sends the new one if the host reads it, and returns the last activity sent as `{:ok, activity}`, or `:ignore` when nothing went out. An invitation of a person elsewhere (`opts[:invitee]`): an `Invite` from the inviter to the invitee alone, with the event inside it (every invitee can see it)."
  # an invitation, which is what `opts[:invitee]` and the verb say
  def ap_publish_activity(subject, :invite, invited, opts) do
    invitee = opts[:invitee]
    event = opts[:event]

    with {:ok, actor} <- Actor.get_cached(pointer: subject),
         {:ok, invitee_actor} <- Actor.get_cached(pointer: invitee),
         {:ok, event_object} <- event_object(event) do
      ActivityPub.invite(%{
        actor: actor,
        object: event_object,
        to: [invitee_actor.ap_id],
        pointer: uid(invited)
      })
      |> checked()
    else
      _ -> :ignore
    end
  end

  def ap_publish_activity(subject, _verb, answer_edge, opts) do
    event = opts[:event]

    with {:ok, actor} <- Actor.get_cached(pointer: subject),
         {:ok, event_object} <- Object.get_cached(pointer: event),
         {:ok, organiser} <- organiser(event, event_object),
         software = software(event_object.data["id"]),
         dialect when dialect != "none" <- dialect(event_object.data, software) do
      ctx = %{
        actor: actor,
        event_object: event_object,
        to: [organiser],
        software: software,
        dialect: dialect,
        pointer: uid(answer_edge)
      }

      publish(ctx, opts[:answer])
    else
      _ -> :ignore
    end
  end

  @doc """
  Records a remote person's answer to an event hosted here, as theirs, through `Bonfire.Gatherings.RSVPs` (so the same checks, counts and notification to the organiser as a local answer, and nothing federated back):

  - `Join` and `Accept` are going, `TentativeAccept` interested, `Reject` not going, each replacing their earlier answer.
  - `Leave`, and an `Undo` of what was going, interested or not going, remove the answer, but only when it is still the one that was undone, so a late `Undo` of an earlier answer does not take back a newer one.
  - A `Join` of an event anyone may join is answered at once with an `Accept` from the organiser to the joiner alone. One of an event people ask to attend becomes a request to its organiser, and is answered with the `Accept` (`accept_requested_join/2`) when they accept it. One of an event that does not take the person's answers is ignored.

  An answer to an event hosted elsewhere is ignored, and so is an `Undo` of anything that is not an answer to an event, which is left to whatever else handles it.
  """
  def ap_receive_activity(person, %{data: %{"type" => "Undo"}} = _activity, %{data: undone}) do
    answer = @received_answers[undone["type"]]

    case local_event(undone["object"]) do
      {:ok, event} ->
        with {:ok, event} <- event_of_ours(event),
             true <- not is_nil(answer) and RSVPs.my_answer(person, event) == answer,
             {:ok, _} <- RSVPs.remove(person, event) do
          {:ok, event}
        else
          {:error, _} = error -> error
          _ -> {:ok, :skipped}
        end

      _ ->
        {:no_federation_module_match, "an Undo of something that is no answer to an event"}
    end
  end

  def ap_receive_activity(person, %{data: %{"type" => type}} = activity, object)
      when type in ["Join", "Leave", "Accept", "TentativeAccept", "Reject"] do
    with {:ok, event} <- local_event(object),
         {:ok, event} <- event_of_ours(event) do
      if type == "Leave", do: leave(person, event), else: answer(person, event, type, activity)
    else
      _ -> {:ok, :skipped}
    end
  end

  defp answer(person, event, type, activity) do
    case RSVPs.answer(person, event, @received_answers[type], skip_federation: true) do
      # a `Join` of an event people ask to attend: the organiser answers it once they decide on the request
      {:ok, :requested} ->
        {:ok, :requested}

      {:ok, answer} ->
        if type == "Join", do: accept_join(event, activity)
        {:ok, answer}

      # not an error of the activity: the event does not take answers from this person, so there is nothing to retry
      {:error, reason} ->
        debug(reason, "Ignoring an answer the event does not take")
        {:ok, :skipped}
    end
  end

  @doc "The organiser of the event accepting the `Join` of a person elsewhere, whose request to attend they accepted: the `Accept` of the `Join` they sent, to the person alone. Nothing for one of ours, or one who never sent a `Join`."
  def accept_requested_join(event, person) do
    with false <- Bonfire.Social.is_local?(person),
         {:ok, %{ap_id: person_ap_id}} <- Actor.get_cached(pointer: person),
         {:ok, %{data: %{"id" => event_ap_id}}} <- Object.get_cached(pointer: event),
         %{} = join <- Object.fetch_latest_activity(person_ap_id, event_ap_id, "Join") do
      accept_join(event, join)
    else
      _ -> :ok
    end
  end

  defp leave(person, event) do
    if RSVPs.my_answer(person, event) in [:going, :interested],
      do: with({:ok, _} <- RSVPs.remove(person, event), do: {:ok, event}),
      else: {:ok, :skipped}
  end

  # the organiser accepting a `Join` they were sent, addressed to the joiner alone. Not for one of our own people's (which arrives only through a client of theirs), and not fatal: the answer is recorded already
  defp accept_join(event, %{local: true}), do: {:ok, event}

  defp accept_join(event, join) do
    with outgoing when not is_nil(outgoing) <- maybe_module(Bonfire.Federate.ActivityPub.Outgoing),
         %{} = organiser <- e(event, :created, :creator, nil) do
      outgoing.send_accept(organiser, join)
    end
  end

  # the event the activity names, found by the id of its object (an `ActivityPub.Object`, or an id, or the object inline)
  defp local_event(ref) do
    with ap_id when is_binary(ap_id) <- ActivityPub.Object.get_ap_id(ref),
         {:ok, %{data: %{"type" => "Event"}, pointer_id: pointer_id}} when is_binary(pointer_id) <-
           ActivityPub.Object.get_cached(ap_id: ap_id),
         %Event{} = event <- repo().get(Event, pointer_id) do
      {:ok, event}
    else
      _ -> :error
    end
  end

  # only an event hosted here takes answers from elsewhere: any other is ignored
  defp event_of_ours(event) do
    event = repo().maybe_preload(event, created: [creator: [character: :peered]])

    if Bonfire.Social.is_local?(event), do: {:ok, event}, else: :error
  end

  @doc "How the host of the event takes answers, from the event's document and its host's software: `none` (not over ActivityPub), `join` (a `Join`) or `accept` (an `Accept` of the event)."
  def dialect(%{} = event_data, software) do
    join_mode = event_data["joinMode"]

    cond do
      join_mode in ["none", "external"] ->
        "none"

      is_binary(join_mode) and join_mode != "" ->
        "join"

      is_map(event_data["interactionPolicy"]) and
          event_data["interactionPolicy"]["canAttend"] != nil ->
        "join"

      software in @accept_software ->
        "accept"

      true ->
        "join"
    end
  end

  defp publish(ctx, answer) do
    new = new_activity(ctx.dialect, answer, ctx.software)

    # the activity that goes last carries the answer's own id
    withdrawn =
      case earlier_answer(ctx) do
        nil -> nil
        earlier -> withdraw(ctx, earlier, if(new, do: nil, else: ctx.pointer))
      end

    cond do
      new -> send_new(ctx, new)
      withdrawn -> withdrawn
      true -> :ignore
    end
  end

  defp new_activity("join", :going, _software), do: :join

  defp new_activity("join", :interested, software) when software in @tentative_software,
    do: :tentative_accept

  defp new_activity("accept", :going, _software), do: :accept
  defp new_activity("accept", :interested, _software), do: :tentative_accept
  defp new_activity("accept", :not_going, _software), do: :reject
  defp new_activity(_dialect, _answer, _software), do: nil

  defp send_new(ctx, :join), do: ActivityPub.join(params(ctx)) |> checked()

  defp send_new(ctx, :tentative_accept),
    do: ActivityPub.tentative_accept(params(ctx)) |> checked()

  defp send_new(ctx, :accept), do: ActivityPub.accept(params(ctx)) |> checked()

  defp send_new(ctx, :reject),
    do: ActivityPub.reject(params(ctx, ctx.event_object.data["id"])) |> checked()

  defp params(ctx, object \\ nil),
    do: %{actor: ctx.actor, object: object || ctx.event_object, to: ctx.to, pointer: ctx.pointer}

  defp checked({:ok, _} = ok), do: ok
  defp checked(other), do: error(other, "Could not send the answer to the event")

  defp withdraw(ctx, earlier, pointer) do
    params = %{actor: ctx.actor, to: ctx.to, pointer: pointer}

    result =
      if earlier.data["type"] == "Join" and ctx.software in @leave_software,
        do: ActivityPub.leave(Map.put(params, :object, ctx.event_object)),
        else: ActivityPub.undo(Map.put(params, :object, earlier))

    case checked(result) do
      {:ok, _} = ok ->
        Object.hard_delete(earlier)
        ok

      other ->
        other
    end
  end

  # the person's live answer to the event: what we sent about it and did not withdraw
  defp earlier_answer(ctx) do
    Object
    |> Queries.by_type(@answer_types)
    |> Queries.by_actor(ctx.actor.ap_id)
    |> Queries.by_object_id(ctx.event_object.data["id"])
    |> where([o], o.local == true)
    |> Queries.ordered()
    |> limit(1)
    |> repo().one()
  end

  # the event's creator is the organiser, else whoever the event says it is attributed to
  defp organiser(event, event_object) do
    with creator_id when is_binary(creator_id) <- e(event, :created, :creator_id, nil),
         {:ok, %{ap_id: ap_id}} <- Actor.get_cached(pointer: creator_id) do
      {:ok, ap_id}
    else
      _ ->
        case List.wrap(event_object.data["attributedTo"]) do
          [ap_id | _] when is_binary(ap_id) -> {:ok, ap_id}
          _ -> :error
        end
    end
  end

  # An event never sent anywhere (a private one) has no AP object yet. Its `Create` is made by its creator and kept, without sending it to anyone, so the `Invite` can hold the event, and a later `Update` or delivery reuses the same object.
  defp event_object(event) do
    case Object.get_cached(pointer: event) do
      {:ok, _} = found ->
        found

      _ ->
        event = repo().maybe_preload(event, created: [creator: [character: :peered]])

        maybe_apply(
          Bonfire.Federate.ActivityPub.Outgoing,
          :maybe_federate,
          [e(event, :created, :creator, nil), :create, event, [skip_delivery: true]],
          fallback_return: nil
        )

        Object.get_cached(pointer: event)
    end
  end

  # what is already known of the host's software, without fetching: its lowercased nodeinfo name
  defp software(ap_id) do
    case ActivityPub.Instances.get_host_cache(ap_id, :software) do
      %{name: name} -> name
      _ -> nil
    end
  end
end
