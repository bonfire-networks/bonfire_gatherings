defmodule Bonfire.Gatherings.RSVPs.Federation do
  @moduledoc """
  Sends a local person's answer to an event hosted elsewhere, as the activity its host reads, to the event's organiser alone.

  `Bonfire.Gatherings.RSVPs.answer/4` calls it with `federation_module: #{inspect(__MODULE__)}`, for the answer's edge, the `:event` and the `:answer` (`:going`, `:interested` or `:not_going`). What goes out depends on how the event's host takes answers (its dialect, read from the event's own document and the host's cached software when the answer is sent):

  - `join`: going is a `Join` of the event. Interested is a `TentativeAccept`, only to a host whose software is known to read one, and nothing to any other. Not going withdraws the earlier answer, and sends nothing when there is none.
  - `accept`: going is an `Accept`, interested a `TentativeAccept`, not going a `Reject`, each of the event. A change first withdraws the earlier answer.
  - `none`: nothing.

  An earlier answer is withdrawn by a `Leave` when it was a `Join` and the host's software is known to read one, and by an `Undo` embedding it otherwise. The activity withdrawn is then deleted here, so each person has at most one live answer activity per event.

  The software of a host is what is cached of it, else its nodeinfo is fetched once (`ActivityPub.Instances.software/2`) while the answer is being sent. A host whose nodeinfo can't be read is taken to run nothing known, so it is sent a `Join` and an `Undo`.

  `Bonfire.Gatherings.RSVPs.invite/4` calls it with `federation_module: #{inspect(__MODULE__)}` for a new invitation of a person elsewhere (also a nudge), with the `:event` and the `:invitee`. An `Invite` of the event goes from the inviter to the invitee alone, never to the inviter's followers.

  It also receives the answers of people elsewhere to events hosted here, and invitations from elsewhere to our people (`ap_receive_activity/3`).
  """
  use Bonfire.Common.Utils
  use Bonfire.Common.Repo
  import Untangle
  import Ecto.Query

  alias ActivityPub.Actor
  alias ActivityPub.Object
  alias ActivityPub.Queries
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Events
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
      {"Invite", "Event"},
      # the answers to an `Invite` of ours, by those we invited
      {"Accept", "Invite"},
      {"TentativeAccept", "Invite"},
      {"Reject", "Invite"},
      # the host of an event elsewhere answering our request to attend it, claimed by what was joined (groups claim the answers to a `Join` of theirs)
      {"Accept", {"Join", "Event"}},
      {"Reject", {"Join", "Event"}},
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
  # the activities we may have sent for what our records hold, and so what a later answer withdraws
  @sent_types %{
    requested: ["Join", "Accept"],
    going: ["Join", "Accept"],
    interested: ["TentativeAccept"],
    not_going: ["Reject"]
  }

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
        # what an answer is about: the `Invite` the person was sent, else the event
        invite: invitation(actor, event_object, dialect, software),
        to: [organiser],
        software: software,
        dialect: dialect,
        previous: opts[:previous],
        # with no answer (a request to attend taken back), what is passed is the request, whose id the `Join` already has
        pointer: if(opts[:answer], do: uid(answer_edge))
      }

      publish(ctx, opts[:answer])
    else
      _ -> :ignore
    end
  end

  @doc """
  Records a remote person's answer to an event hosted here, as theirs, through `Bonfire.Gatherings.RSVPs` (so the same checks, counts and notification to the organiser as a local answer, and nothing federated back):

  - `Join` and `Accept` are going, `TentativeAccept` interested, `Reject` not going, each replacing their earlier answer.
  - An `Accept`, `TentativeAccept` or `Reject` (or an `Undo` of one) may name an `Invite` we sent instead of the event, and is taken only from someone it was addressed to.
  - `Leave`, and an `Undo` of what was going, interested or not going, remove the answer, but only when it is still the one that was undone, so a late `Undo` of an earlier answer does not take back a newer one. An `Undo` of a `Join` still waiting for the organiser takes the request back; a `Leave` does not.
  - A `Join` of an event anyone may join is answered at once with an `Accept` from the organiser to the joiner alone. One of an event people ask to attend becomes a request to its organiser, and is answered with the `Accept` (`accept_requested_join/2`) when they accept it. One of an event that does not take the person's answers is ignored.

  An answer to an event hosted elsewhere is ignored, and so is an `Undo` of anything that is not an answer to an event, which is left to whatever else handles it.

  Once our event has ended, nothing is recorded or taken back. A `Join`, or a `Leave` or `Undo` of one, is answered with a `Reject` of the `Join`, so the other server settles; the other answers, which have no `Join` to reject, are ignored.

  The exception is an `Accept` or `Reject` of a `Join` we sent: the host's answer to one of our people's request to attend (`Bonfire.Gatherings.RSVPs.settle_remote_request/3`). It is taken only from an organiser of the event (`Bonfire.Gatherings.Events.remote_organisers/1`), and anyone else's is cancelled. A `Join` that is not one we sent, or that was withdrawn since, is ignored.
  """
  def ap_receive_activity(person, %{data: %{"type" => "Undo"}} = activity, %{data: undone}) do
    case answered_event(undone["object"], person) do
      {:ok, event} ->
        case event_of_ours(event) do
          {:ok, event} ->
            if Events.ended?(event),
              # the undone activity as it came inside the `Undo`, from where the `Undo` came from
              do: refuse_ended(event, %{local: e(activity, :local, false), data: undone}),
              else: undo(person, event, undone["type"])

          _ ->
            {:ok, :skipped}
        end

      _ ->
        {:no_federation_module_match, "an Undo of something that is no answer to an event"}
    end
  end

  def ap_receive_activity(_answerer, %{data: %{"type" => type} = data}, %{
        data: %{"type" => "Join", "id" => join_id}
      })
      when type in ["Accept", "Reject"] do
    # the `Join` as we stored it, as the answer may hold its own copy of it
    with {:ok, %{local: true, data: %{"actor" => joiner, "object" => joined}}} <-
           Object.get_cached(ap_id: join_id),
         {:ok, event} <- local_event(joined),
         # anybody can learn the id of our `Join`, so an answer from anyone else is cancelled (a retry cannot change that)
         true <-
           Object.get_ap_id(data["actor"]) in Events.remote_organisers(event) || :not_organiser,
         {:ok, person} <-
           Bonfire.Federate.ActivityPub.AdapterUtils.get_or_fetch_character_by_ap_id(joiner) do
      RSVPs.settle_remote_request(person, event, type == "Accept")
    else
      :not_organiser ->
        reason = "The Join was not answered by an organiser of the event"
        error(data["actor"], reason)
        {:cancel, reason}

      _ ->
        {:ok, :skipped}
    end
  end

  # an invitation: the event is made if we do not hold it, and each of our people it is addressed to by name is recorded as invited (`Bonfire.Gatherings.RSVPs.record_invitation/3`). A followers or public address names no one
  def ap_receive_activity(inviter, %{data: %{"type" => "Invite"} = data} = activity, object) do
    case invited_event(activity, object) do
      {:ok, event} ->
        # what is returned is linked to the `Invite`: the invitation recorded (never an earlier answer, which has its own activity), else the event it holds
        data
        |> local_invitees()
        |> Enum.map(&RSVPs.record_invitation(inviter, &1, event))
        |> Enum.find_value({:ok, event}, fn
          {:ok, %Bonfire.Gatherings.RSVP.Invited{}} = invited -> invited
          _ -> nil
        end)

      _ ->
        {:ok, :skipped}
    end
  end

  def ap_receive_activity(person, %{data: %{"type" => type}} = activity, object)
      when type in ["Join", "Leave", "Accept", "TentativeAccept", "Reject"] do
    with {:ok, event} <- answered_event(object, person),
         {:ok, event} <- event_of_ours(event) do
      cond do
        Events.ended?(event) ->
          case type do
            "Join" -> refuse_ended(event, activity)
            "Leave" -> refuse_ended(event, latest_join(event, person))
            _ -> {:ok, :skipped}
          end

        type == "Leave" ->
          leave(person, event)

        true ->
          answer(person, event, type, activity)
      end
    else
      _ -> {:ok, :skipped}
    end
  end

  # a `Join` still waiting for the organiser is only a request, so undoing it takes the request back
  defp undo(person, event, "Join") do
    if RSVPs.requested?(person, event),
      do:
        with(
          {:ok, _} <- RSVPs.withdraw_request(person, event, skip_federation: true),
          do: {:ok, event}
        ),
      else: undo_answer(person, event, @received_answers["Join"])
  end

  defp undo(person, event, type), do: undo_answer(person, event, @received_answers[type])

  defp undo_answer(person, event, answer) do
    with true <- not is_nil(answer) and RSVPs.my_answer(person, event) == answer,
         {:ok, _} <- RSVPs.remove(person, event) do
      {:ok, event}
    else
      {:error, _} = error -> error
      _ -> {:ok, :skipped}
    end
  end

  # the organiser refusing a `Join` of an event that has ended, so the joiner's server does not keep it waiting. Only one from elsewhere is told (see `Outgoing.send_reject/2`)
  defp refuse_ended(event, %{data: %{"type" => "Join"}} = join) do
    reject_join(event, join)

    {:ok, :skipped}
  end

  defp refuse_ended(_event, _not_a_join), do: {:ok, :skipped}

  defp reject_join(event, join) do
    with outgoing when not is_nil(outgoing) <- maybe_module(Bonfire.Federate.ActivityPub.Outgoing),
         %{} = organiser <- e(event, :created, :creator, nil) do
      outgoing.send_reject(organiser, join)
    end
  end

  # the `Join` a person elsewhere sent for the event, else nil
  defp latest_join(event, person) do
    with {:ok, %{ap_id: person_ap_id}} <- Actor.get_cached(pointer: person),
         {:ok, %{data: %{"id" => event_ap_id}}} <- Object.get_cached(pointer: event) do
      Object.fetch_latest_activity(person_ap_id, event_ap_id, "Join")
    else
      _ -> nil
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
         %{} = join <- latest_join(event, person) do
      accept_join(event, join)
    else
      _ -> :ok
    end
  end

  @doc "Answers the `Join` a person elsewhere sent for the event with a `Reject` from the organiser to them alone, once their request to attend is declined, so their server stops showing it as waiting. Nothing for someone of ours, or without such a `Join`. Accepting the same request later sends an `Accept`, which a server that dropped the request may ignore."
  def reject_requested_join(event, person) do
    with false <- Bonfire.Social.is_local?(person),
         %{} = join <- latest_join(event, person) do
      reject_join(event, join)
    end

    :ok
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

  # the event an `Invite` holds. One we do not hold is made as its `Create` would make it, with the same checks of who may create it, and the same lock
  defp invited_event(activity, object) do
    with :error <- local_event(object) do
      Bonfire.Federate.ActivityPub.Incoming.receive_activity(
        %{activity | data: Map.put(activity.data, "type", "Create")},
        object
      )

      local_event(object)
    end
  end

  # our people an activity is addressed to by name
  defp local_invitees(data) do
    base_url = Bonfire.Common.URIs.base_url()

    ["to", "cc", "bto", "bcc", "audience"]
    |> Enum.flat_map(&List.wrap(data[&1]))
    |> Enum.filter(&(is_binary(&1) and String.starts_with?(&1, base_url)))
    |> Enum.uniq()
    |> Enum.flat_map(fn ap_id ->
      case Bonfire.Me.Users.by_ap_id(ap_id) do
        {:ok, user} -> [user]
        _ -> []
      end
    end)
  end

  # the event an answer is about: what it names is the event, or an `Invite` of it that we sent to the person answering
  defp answered_event(ref, person) do
    with :error <- local_event(ref),
         ap_id when is_binary(ap_id) <- Object.get_ap_id(ref),
         # the `Invite` as we stored it, as the answer may hold its own copy of it
         {:ok, %{local: true, data: %{"type" => "Invite", "object" => invited, "to" => to}}} <-
           Object.get_cached(ap_id: ap_id),
         {:ok, %{ap_id: person_ap_id}} <- Actor.get_cached(pointer: person),
         true <- person_ap_id in List.wrap(to) do
      local_event(invited)
    else
      {:ok, %Event{}} = found -> found
      _ -> :error
    end
  end

  # only an event hosted here takes answers from elsewhere: any other is ignored
  defp event_of_ours(event) do
    event = repo().maybe_preload(event, [:time_span, created: [creator: [character: :peered]]])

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
    # an invitation is answered as the accept dialect answers, but naming the `Invite`
    new = new_activity(if(ctx.invite, do: "accept", else: ctx.dialect), answer, ctx.software)

    # the activity that goes last carries the answer's own id
    withdrawn =
      case earlier_answer(ctx) do
        nil -> nil
        earlier -> take_back(ctx, earlier, new, if(new, do: nil, else: ctx.pointer))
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
    do: ActivityPub.reject(params(ctx, answered(ctx).data["id"])) |> checked()

  defp params(ctx, object \\ nil),
    do: %{actor: ctx.actor, object: object || answered(ctx), to: ctx.to, pointer: ctx.pointer}

  defp answered(ctx), do: ctx.invite || ctx.event_object

  defp checked({:ok, _} = ok), do: ok
  defp checked(other), do: error(other, "Could not send the answer to the event")

  # the earlier answer is withdrawn before the new one, so the host never holds both. Except before a `Reject` of an `Invite` we accepted, which is itself how that is left: the earlier one is only deleted here
  defp take_back(%{invite: %{data: %{"id" => invite_id}}} = ctx, earlier, :reject, pointer) do
    if Object.get_ap_id(earlier.data["object"]) == invite_id do
      Object.hard_delete(earlier)
      nil
    else
      # an answer about the event, from before they were invited
      withdraw(%{ctx | invite: nil}, earlier, pointer)
    end
  end

  defp take_back(ctx, earlier, _new, pointer), do: withdraw(ctx, earlier, pointer)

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

  # what we sent for the person's earlier answer or request, as our own records had it. With no record there is nothing to take back, whatever we sent before (a refused `Join` stays stored). Limitation: a withdrawal that failed to send is not tried again
  defp earlier_answer(%{previous: nil}), do: nil

  defp earlier_answer(ctx) do
    Object
    |> Queries.by_type(Map.fetch!(@sent_types, ctx.previous))
    |> Queries.by_actor(ctx.actor.ap_id)
    |> Queries.by_object_id(
      Enum.reject([ctx.event_object.data["id"], e(ctx.invite, :data, "id", nil)], &is_nil/1)
    )
    |> where([o], o.local == true)
    |> Queries.ordered()
    |> limit(1)
    |> repo().one()
  end

  # the latest `Invite` of the event the person received, as stored when it arrived (nothing is fetched). None for a host that takes an answer about the event itself
  defp invitation(_actor, _event_object, "accept", _software), do: nil

  defp invitation(_actor, _event_object, _dialect, software) when software in @accept_software,
    do: nil

  defp invitation(actor, event_object, _dialect, _software) do
    Object
    |> Queries.by_type("Invite")
    |> Queries.by_object_id(event_object.data["id"])
    |> where([o], o.local != true)
    |> where(
      [o],
      fragment(
        "(?->'to') @> to_jsonb(?::text) or (?->'cc') @> to_jsonb(?::text) or (?->'bto') @> to_jsonb(?::text) or (?->'bcc') @> to_jsonb(?::text) or (?->'audience') @> to_jsonb(?::text)",
        o.data,
        ^actor.ap_id,
        o.data,
        ^actor.ap_id,
        o.data,
        ^actor.ap_id,
        o.data,
        ^actor.ap_id,
        o.data,
        ^actor.ap_id
      )
    )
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
        # publishing reads the creator's settings (for the content type)
        event =
          repo().maybe_preload(event, created: [creator: [:settings, character: [:peered]]])

        maybe_apply(
          Bonfire.Federate.ActivityPub.Outgoing,
          :maybe_federate,
          [e(event, :created, :creator, nil), :create, event, [skip_delivery: true]],
          fallback_return: nil
        )

        Object.get_cached(pointer: event)
    end
  end

  # the host's software (its lowercased nodeinfo name), asked of the host if not cached
  defp software(ap_id) do
    case ActivityPub.Instances.software(ap_id) do
      %{name: name} -> name
      _ -> nil
    end
  end
end
