defmodule Bonfire.Gatherings.RSVPs do
  @moduledoc "Answering an event (going, interested, not going): one answer per person and event, which a new answer replaces. The answers (`Bonfire.Gatherings.RSVP.Going`, `Interested` and `NotGoing`) are each an `Edge` from the person to the event, with the answer's own table id, and at most one per person and event (a unique index across the three). They are seen only by the person who gave them (the `mentions` boundary, as a like is), so the organiser's list reads them without a boundary check."
  use Bonfire.Common.Utils
  use Bonfire.Common.Repo
  import Ecto.Query
  import Untangle

  alias Bonfire.Data.Edges.Edge
  alias Bonfire.Data.Edges.EdgeTotal
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.RSVP.{Going, Interested, Invited, NotGoing}
  alias Bonfire.Gatherings.WhoCanInvite
  alias Bonfire.Social.Activities
  alias Bonfire.Social.Edges
  alias Bonfire.Social.Requests

  @schemas %{going: Going, interested: Interested, not_going: NotGoing, invited: Invited}
  # what a person answers: an invitation is not one, though it is kept in the same one-per-person-and-event slot, so an answer replaces it
  @answers [:going, :interested, :not_going]

  # the activity's verb: an answer is a way of joining the event, and what it says (going, interested, not going, invited) is read from its edge's table
  @verb :join

  @doc "The schemas an edge between a person and an event can have (the answers, and the invitation): at most one of them per person and event."
  def possible_answers, do: [Going, Interested, NotGoing, Invited]

  @doc """
  Records the person's answer to the event, in place of any earlier one.

  Refused (`{:error, message}`) if the person cannot read the event, or may not `:join` it, whether it is hosted here or elsewhere (its membership grants that: `open` to everyone, `local:members` to people of this instance; for an event hosted elsewhere only when its host takes answers over ActivityPub). Answering the same again changes nothing; a different answer deletes the earlier edge and its activity, and inserts the new one, in one transaction. The event's creator is notified of the answer, unless they gave it.

  The answer to an event hosted elsewhere is sent to its organiser alone (see `Bonfire.Gatherings.RSVPs.Federation`), once it is stored. The answer to an event hosted here is not federated.

  An event hosted here that people ask to attend (its membership grants `:request` and not `:join`) takes going as a request to the organiser, who accepts or declines it (`accept_request/3`, `decline_request/3`); the answer is recorded when they accept. Interested and not going need no approval, so they are recorded at once.

  Returns `{:ok, answer}`, the answer's struct with its `edge`: the same whether the answer is new, or already given. Returns `{:ok, :requested}` when going was sent as a request to attend, which is also the answer when it was already pending.
  """
  def answer(user, event, answer, opts \\ [])

  def answer(%{} = user, %{} = event, answer, opts) when answer in @answers do
    event = repo().maybe_preload(event, created: [creator: [character: :peered]])

    cond do
      not Bonfire.Boundaries.can?(user, :read, event) ->
        error(l("Sorry, you cannot answer this event"))

      Bonfire.Boundaries.can?(user, :join, event) ->
        do_answer(user, event, answer, opts)

      Bonfire.Social.is_local?(event) and Bonfire.Boundaries.can?(user, :request, event) ->
        if answer == :going,
          do: request_to_attend(user, event, opts),
          else: do_answer(user, event, answer, opts)

      Bonfire.Social.is_local?(event) ->
        error(l("Sorry, you may not attend this event"))

      true ->
        error(l("Sorry, the host of this event does not take answers from other instances"))
    end
  end

  def answer(_user, _event, _answer, _opts), do: error(l("Sorry, you cannot answer this event"))

  @doc """
  Records the person's answer to the event on their behalf, as the organiser's decision (accepting someone's request to attend is one). Only someone who may moderate the event (its creator, or one the boundary lets `:mediate`) may; anyone else gets an error. The person's pending request to attend, if any, goes, as this answers it.

  Not federated, and `:join` is not asked of the person, as the organiser decided. Returns what `answer/4` does for an answer given.
  """
  def answer_for(decider, person, event, answer, opts \\ [])

  def answer_for(%{} = decider, %{} = person, %{} = event, answer, opts)
      when answer in @answers do
    event = repo().maybe_preload(event, created: [creator: [character: :peered]])

    if may_decide?(decider, event) do
      with {:ok, _} = result <- do_answer(person, event, answer, opts) do
        clear_request(person, event)
        result
      end
    else
      error(l("Sorry, only the organiser can answer for someone"))
    end
  end

  def answer_for(_decider, _person, _event, _answer, _opts),
    do: error(l("Sorry, you cannot answer this event"))

  defp may_decide?(decider, event),
    do:
      Bonfire.Social.is_local?(event) and
        (id(decider) == e(event, :created, :creator_id, nil) or
           Bonfire.Boundaries.can?(decider, :mediate, event))

  @doc """
  Invites the person to the event, as `inviter`, and tells them. Returns `{:ok, invited}` (an `Invited` with its `edge`: the invited person is the edge's subject, and the inviter the subject of its activity), or `{:ok, answer}` with their answer when they have answered already, in which case nothing is done. Inviting again is the same one invitation.

  The inviter must be able to read the event, and not be the invitee. Then it depends on the event:
    * An event hosted here that only invited people may attend (membership `invite_only`): the inviter must hold `:invite` on it (its creator always does), or the invitation is refused. The invitee is granted `:see`, `:read` and `:join` on the event's own ACL, and `:invite` too as the event's `Bonfire.Gatherings.WhoCanInvite` level says: not at all for `organisers`, only when the inviter is the organiser or holds `:administer` or `:mediate` on the event for `one_level`, always for `chain`.
    * Any other event: a nudge. It is recorded and told, and nothing is granted, as the invitee could read and answer already. Someone who cannot read the event is refused (an error naming them), as there is nothing to nudge them to.

  The person's answer replaces the invitation. It is not counted. A new invitation to someone on another instance is sent on, once stored (`Bonfire.Gatherings.RSVPs.Federation`, verb `:invite`), unless `skip_federation: true`; one to a person here is not.
  """
  def invite(inviter, invitee, event, opts \\ [])

  def invite(%{} = inviter, %{} = invitee, %{} = event, opts) do
    event = repo().maybe_preload(event, created: [creator: [character: :peered]])
    inviter = repo().maybe_preload(inviter, character: [:peered])
    invitee = repo().maybe_preload(invitee, character: [:peered])

    invite_only? = invite_only_here?(event)

    cond do
      id(inviter) == id(invitee) ->
        error(l("Sorry, you cannot invite yourself"))

      not Bonfire.Boundaries.can?(inviter, :read, event) ->
        error(l("Sorry, you cannot invite people to this event"))

      invite_only? and not may_invite?(inviter, event) ->
        error(l("Sorry, you may not invite people to this event"))

      # an invitation that grants access is how they come to read it, so only another one needs them to be able to already
      not (invite_only? and may_invite?(inviter, event)) and
          not Bonfire.Boundaries.can?(invitee, :read, event) ->
        error(l("Sorry, %{name} cannot see this event", name: invitee_name(invitee)))

      true ->
        do_invite(inviter, invitee, event, opts)
    end
  end

  def invite(_inviter, _invitee, _event, _opts),
    do: error(l("Sorry, you cannot invite people to this event"))

  @doc "Whether an invitation from the person to the event grants the invitee access (the event is hosted here, only invited people may attend it, and the person may invite), as opposed to being a nudge."
  def grants_invitation?(%{} = inviter, %{} = event),
    do: invite_only_here?(event) and may_invite?(inviter, event)

  def grants_invitation?(_inviter, _event), do: false

  defp invitee_name(invitee),
    do:
      e(invitee, :profile, :name, nil) || e(invitee, :character, :username, nil) ||
        l("this person")

  defp invite_only_here?(event),
    do:
      Bonfire.Social.is_local?(event) and
        Bonfire.Boundaries.Presets.membership_slug(event) == "invite_only"

  defp may_invite?(inviter, event),
    do: organiser?(inviter, event) or Bonfire.Boundaries.can?(inviter, :invite, event) == true

  defp organiser?(person, event),
    do: id(person) != nil and id(person) == e(event, :created, :creator_id, nil)

  defp do_invite(inviter, invitee, event, opts) do
    invited_id = answer_table_id(:invited)

    case existing_edge(invitee, event) do
      %{table_id: table_id} = edge when table_id != invited_id ->
        {:ok, answer_struct(edge)}

      existing ->
        with {:ok, result} = ok <-
               repo().transact_with(fn ->
                 if grants_invitation?(inviter, event), do: grant_invitee(inviter, invitee, event)

                 if existing,
                   do: {:ok, answer_struct(existing)},
                   else: insert_invited(inviter, invitee, event, opts)
               end) do
          # sent once the invitation is stored, and only a new one, to an invitee elsewhere
          if is_nil(existing) and !opts[:skip_federation] and
               not Bonfire.Social.is_local?(invitee),
             do:
               Bonfire.Social.maybe_federate(inviter, :invite, result, nil,
                 federation_module: Bonfire.Gatherings.RSVPs.Federation,
                 event: event,
                 invitee: invitee
               )

          ok
        end
    end
  end

  defp grant_invitee(inviter, invitee, event) do
    with {:ok, acl} <-
           Bonfire.Boundaries.Acls.get_or_create_object_custom_acl(event,
             skip_boundary_check: true
           ) do
      # `:see` too, as the event is listed (in notifications, say) only for those who may see it
      verbs =
        [:see, :read, :join] ++ if invitee_may_invite?(inviter, event), do: [:invite], else: []

      for verb <- verbs,
          do:
            Bonfire.Boundaries.Grants.grant(id(invitee), uid!(acl), verb, true,
              skip_boundary_check: true
            )
    end
  end

  defp invitee_may_invite?(inviter, event) do
    case WhoCanInvite.get(event) do
      "chain" ->
        true

      "one_level" ->
        organiser?(inviter, event) or
          Bonfire.Boundaries.can?(inviter, :administer, event) == true or
          Bonfire.Boundaries.can?(inviter, :mediate, event) == true

      _ ->
        false
    end
  end

  defp insert_invited(inviter, invitee, event, opts) do
    Edges.insert_and_publish(
      Invited,
      invitee,
      @verb,
      event,
      Keyword.merge(opts,
        boundary: "mentions",
        activity_subject: inviter,
        # the invitee reads it and is told, and the event's creator is not told of whom someone else invites
        to_circles: [id(invitee)],
        to_feeds: [notifications: [id(invitee)]],
        notify_creator: false,
        skip_federation: true
      )
    )
  end

  defp join_verb, do: Bonfire.Boundaries.Verbs.get_id!(:join)

  defp request_to_attend(user, event, opts) do
    if requested?(user, event) do
      {:ok, :requested}
    else
      organiser_id = e(event, :created, :creator_id, nil)

      with {:ok, _request} <-
             Requests.request(
               user,
               join_verb(),
               event,
               Keyword.merge(opts,
                 # the organiser decides, and reads the request (as it is addressed to them, as well as to the event), and nothing leaves this instance
                 to_feeds: [notifications: List.wrap(organiser_id)],
                 to_circles: Enum.reject([id(event), organiser_id], &is_nil/1),
                 skip_federation: true
               )
             ) do
        {:ok, :requested}
      end
    end
  end

  defp clear_request(person, event) do
    if requested?(person, event), do: Requests.unrequest(person, join_verb(), event)
  end

  @doc "Whether the person has a request to attend the event that is waiting for the organiser."
  def requested?(%{} = person, %{} = event),
    do: Requests.requested?(person, join_verb(), event)

  def requested?(_person, _event), do: false

  @doc "The events (of those given, or their ids) the person has a request to attend waiting for the organiser, as a `MapSet` of their ids, in one query. No person, or no events, is an empty set with no query."
  def requested_ids(%{} = person, [_ | _] = events_or_ids) do
    verb = join_verb()
    ids = Enum.map(events_or_ids, &id/1)

    from(r in Bonfire.Data.Social.Request,
      join: e in Edge,
      on: e.id == r.id,
      where:
        e.subject_id == ^id(person) and e.table_id == ^verb and e.object_id in ^ids and
          is_nil(r.ignored_at),
      select: e.object_id
    )
    |> repo().all()
    |> MapSet.new()
  end

  def requested_ids(_person, _events_or_ids), do: MapSet.new()

  @doc """
  Accepts someone's request to attend the event, as its organiser (or someone who may moderate it): records the person as going on their behalf (`answer_for/5`) and takes the request away, and for a person elsewhere sends the `Accept` of their `Join`. Returns `{:ok, answer}`.

  `request_or_id` is a request to join; `:not_for_events` is returned for any other, which belongs to whatever else asks (a group's join request), so a caller that handles every kind of request can hand it on.
  """
  def accept_request(decider, request_or_id, opts \\ []) do
    with {:ok, edge} <- event_request(request_or_id),
         {:ok, event} <- local_event(edge.object_id),
         true <- may_decide?(decider, event) || error(l("Sorry, only the organiser can decide")),
         {:ok, person} <- Bonfire.Common.Needles.get(edge.subject_id, skip_boundary_check: true),
         person = repo().maybe_preload(person, character: [:peered]),
         {:ok, answer} <-
           repo().transact_with(fn ->
             with {:ok, _} <-
                    Requests.accept_and_delete(
                      request_or_id,
                      join_verb(),
                      Keyword.merge(opts, current_user: decider, skip_boundary_check: true)
                    ),
                  do:
                    answer_for(
                      decider,
                      person,
                      event,
                      :going,
                      # a person here is told they are going (as a granted follow request tells the follower), one elsewhere gets the `Accept`
                      Keyword.put(opts, :notify_answerer, Bonfire.Social.is_local?(person))
                    )
           end) do
      Bonfire.Gatherings.RSVPs.Federation.accept_requested_join(event, person)
      {:ok, answer}
    else
      :not_for_events -> :not_for_events
      other -> other
    end
  end

  @doc "Declines someone's request to attend the event, as its organiser (or someone who may moderate it): it is marked ignored and nothing is sent to the person, who may ask again. Returns `:not_for_events` for any request that is not to attend an event."
  def decline_request(decider, request_or_id, opts \\ []) do
    with {:ok, edge} <- event_request(request_or_id),
         {:ok, event} <- local_event(edge.object_id),
         true <- may_decide?(decider, event) || error(l("Sorry, only the organiser can decide")) do
      Requests.mark_ignored(
        request_or_id,
        Keyword.merge(opts, current_user: decider, skip_boundary_check: true)
      )
    else
      :not_for_events -> :not_for_events
      other -> other
    end
  end

  # the edge of the request, when it asks to join an event (the join verb is a group's as well)
  defp event_request(request_or_id) do
    verb = join_verb()
    event_table = Event.__pointers__(:table_id)

    with %{table_id: ^verb, object_id: object_id} = edge <- Requests.edge(request_or_id),
         true <-
           repo().exists?(
             from(p in Needle.Pointer, where: p.id == ^object_id and p.table_id == ^event_table)
           ) do
      {:ok, edge}
    else
      _ -> :not_for_events
    end
  end

  defp local_event(event_id) do
    case repo().get(Event, event_id) do
      nil -> error(event_id, l("Could not find the event"))
      event -> {:ok, repo().maybe_preload(event, created: [creator: [character: :peered]])}
    end
  end

  @doc """
  The pending requests to attend the event, as `{:ok, [%{request: request, person: user}]}`, for its organiser (or someone who may moderate it) only; anyone else gets an error.
  """
  def list_requests_for_organiser(%{} = user, %{} = event) do
    event = repo().maybe_preload(event, created: [creator: [character: :peered]])

    if may_decide?(user, event) do
      verb = join_verb()

      requests =
        from(r in Bonfire.Data.Social.Request,
          join: e in Edge,
          on: e.id == r.id,
          where: e.object_id == ^id(event) and e.table_id == ^verb and is_nil(r.ignored_at),
          order_by: [asc: r.id],
          preload: [edge: [subject: [:profile, :character]]]
        )
        |> repo().all()
        |> Enum.map(&%{request: &1, person: &1.edge.subject})

      {:ok, requests}
    else
      error(l("Sorry, only the organiser can see who asked"))
    end
  end

  def list_requests_for_organiser(_user, _event),
    do: error(l("Sorry, only the organiser can see who asked"))

  defp do_answer(user, event, answer, opts) do
    new_table_id = answer_table_id(answer)

    case existing_edge(user, event) do
      %{table_id: ^new_table_id} = edge -> {:ok, answer_struct(edge)}
      existing -> replace_answer(user, event, answer, existing, opts)
    end
  end

  # Not for callers: `answer/4` has checked the event and looked for an earlier answer, which is `existing`. Made public for the one case that can't be told apart from outside: another request inserting an answer between that look and this insert, which the unique index refuses with a constraint error. Then the answer is looked for again and replaced, once.
  @doc false
  def replace_answer(user, event, answer, existing, opts) do
    insert_replacing(user, event, answer, existing, opts)
  rescue
    Ecto.ConstraintError ->
      new_table_id = answer_table_id(answer)

      case existing_edge(user, event) do
        %{table_id: ^new_table_id} = edge ->
          {:ok, answer_struct(edge)}

        existing ->
          insert_replacing(user, event, answer, existing, opts)
      end
  end

  defp insert_replacing(user, event, answer, existing, opts) do
    with {:ok, inserted} = result <-
           repo().transact_with(fn ->
             if existing, do: delete_answer(user, event)

             Edges.insert_and_publish(
               Map.fetch!(@schemas, answer),
               user,
               @verb,
               event,
               Keyword.merge(opts,
                 boundary: "mentions",
                 # only the organiser's decision tells the person their own answer (`accept_request/3`)
                 to_feeds: if(opts[:notify_answerer], do: [notifications: [id(user)]], else: []),
                 to_circles: if(opts[:notify_answerer], do: [id(user)], else: []),
                 skip_federation: true
               )
             )
           end) do
      # sent once the answer is stored, and only for an event hosted elsewhere
      if not Bonfire.Social.is_local?(event) and !opts[:skip_federation],
        do:
          Bonfire.Social.maybe_federate(user, @verb, inserted, nil,
            federation_module: Bonfire.Gatherings.RSVPs.Federation,
            event: event,
            answer: answer
          )

      result
    end
  end

  @doc """
  Takes the person's answer to the event back, so they have none (which is not the same as "not going"), and the organiser's notification of it goes too. Returns `{:ok, answer}` with the answer that was removed, or `{:ok, nil}` when there was none.

  Only the person's own answer is touched, so no boundary is checked. Nothing is federated: this is for an answer that was itself received over ActivityPub, being withdrawn.
  """
  def remove(%{} = user, %{} = event) do
    case answers_query(user, event) |> repo().one() do
      nil ->
        {:ok, nil}

      %{table_id: table_id} ->
        with {:ok, _} <- repo().transact_with(fn -> {:ok, delete_answer(user, event)} end) do
          {:ok, answer_of(table_id)}
        end
    end
  end

  # the edge and the activity both go (the activity has the edge's id), so the organiser keeps only the notification of the latest answer. The activity of an invitation is by the inviter, who may have sent others to the same event, so it is found by its id and not by its subject
  defp delete_answer(user, event) do
    edge_ids = existing_edges_query(user, event) |> select([e], e.id) |> repo().all()

    from(e in Edge, where: e.id in ^edge_ids) |> repo().delete_many()

    Enum.each(edge_ids, &Activities.delete(&1, skip_boundary_check: true))
  end

  # the person's answer or invitation to the event, the one they have
  defp existing_edge(user, event), do: existing_edges_query(user, event) |> repo().one()

  defp existing_edges_query(user, events),
    do: answers_query(user, events, [Invited.__pointers__(:table_id) | table_ids()])

  defp answers_query(user, events, table_ids \\ table_ids()) do
    from(e in Edge,
      where:
        e.subject_id == ^id(user) and e.object_id in ^Enum.map(List.wrap(events), &id/1) and
          e.table_id in ^table_ids
    )
  end

  # what inserting the answer returns: the answer's struct with its edge
  defp answer_struct(%{table_id: table_id, id: id} = edge) do
    {_, schema} =
      Enum.find(@schemas, fn {_, schema} -> schema.__pointers__(:table_id) == table_id end)

    struct(schema, id: id, edge: edge)
  end

  @doc "The person's answer to the event: `:going`, `:interested`, `:not_going`, or nil."
  def my_answer(%{} = user, %{} = event), do: my_answers(user, [event]) |> Map.get(id(event))

  @doc """
  The person's answers to many events (or their ids) in one query, as `%{event_id => :going | :interested | :not_going}`. Events they have not answered are left out; no person, or no events, is `%{}` with no query.
  """
  def my_answers(user, events_or_ids)

  def my_answers(%{} = user, [_ | _] = events_or_ids) do
    answers_query(user, events_or_ids)
    |> select([e], {e.object_id, e.table_id})
    |> repo().all()
    |> Map.new(fn {object_id, table_id} -> {object_id, answer_of(table_id)} end)
  end

  def my_answers(_user, _events_or_ids), do: %{}

  @doc """
  How many are going and how many are interested, as `%{going: n, interested: n}`: one query on the edge totals. Not going has no count.

  Given a list of events, answers a map of their ids to such counts, still in one query.
  """
  def counts(events) when is_list(events) do
    ids = Enum.map(events, &id/1)
    going = answer_table_id(:going)
    interested = answer_table_id(:interested)

    totals =
      from(t in EdgeTotal,
        where: t.id in ^ids and t.table_id in ^[going, interested],
        select: {t.id, t.table_id, t.object_count}
      )
      |> repo().all()
      |> Enum.group_by(&elem(&1, 0))

    Map.new(ids, fn event_id ->
      per_table =
        for {_, table_id, count} <- Map.get(totals, event_id, []),
            into: %{},
            do: {table_id, count}

      {event_id,
       %{going: Map.get(per_table, going, 0), interested: Map.get(per_table, interested, 0)}}
    end)
  end

  def counts(%{} = event), do: counts([event]) |> Map.fetch!(id(event))

  @doc """
  Every answer to the event, as `{:ok, [%{answer: answer, person: user}]}`, for the event's creator (the organiser) only; anyone else gets an error. Read without a boundary check, since the answers are seen only by those who gave them.
  """
  def list_for_organiser(%{} = user, %{} = event) do
    event = repo().maybe_preload(event, :created)

    if id(user) && id(user) == e(event, :created, :creator_id, nil) do
      answers =
        from(e in Edge,
          where: e.object_id == ^id(event) and e.table_id in ^table_ids(),
          preload: [subject: [:profile, :character]]
        )
        |> repo().all()
        |> Enum.map(&%{answer: answer_of(&1.table_id), person: &1.subject})

      {:ok, answers}
    else
      error(l("Sorry, only the organiser can see who answered"))
    end
  end

  def list_for_organiser(_user, _event),
    do: error(l("Sorry, only the organiser can see who answered"))

  defp answer_table_id(answer), do: Map.fetch!(@schemas, answer).__pointers__(:table_id)

  defp table_ids, do: Enum.map(@answers, &answer_table_id/1)

  defp answer_of(table_id), do: Enum.find(@answers, &(answer_table_id(&1) == table_id))
end
