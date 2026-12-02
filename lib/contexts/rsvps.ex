defmodule Bonfire.Gatherings.RSVPs do
  @moduledoc "Answering an event (going, interested, not going): one answer per person and event, which a new answer replaces. The answers (`Bonfire.Gatherings.RSVP.Going`, `Interested` and `NotGoing`) are each an `Edge` from the person to the event, with the answer's own table id, and at most one per person and event (a unique index across the three). They are seen only by the person who gave them (the `mentions` boundary, as a like is), so the organiser's list reads them without a boundary check."
  use Bonfire.Common.Utils
  use Bonfire.Common.Repo
  import Ecto.Query
  import Untangle

  alias Bonfire.Data.Edges.Edge
  alias Bonfire.Data.Edges.EdgeTotal
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.RSVP.{Going, Interested, NotGoing}
  alias Bonfire.Social.Activities
  alias Bonfire.Social.Edges
  alias Bonfire.Social.Requests

  @schemas %{going: Going, interested: Interested, not_going: NotGoing}
  @answers Map.keys(@schemas)

  # the activity's verb: an answer is a way of joining the event, and what it says (going, interested, not going) is read from its edge's table
  @verb :join

  @doc "The schemas of the answers."
  def possible_answers, do: [Going, Interested, NotGoing]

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
                  do: answer_for(decider, person, event, :going, opts)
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
      Requests.ignore(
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
                 to_feeds: [],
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
    case existing_edge(user, event) do
      nil ->
        {:ok, nil}

      %{table_id: table_id} ->
        with {:ok, _} <- repo().transact_with(fn -> {:ok, delete_answer(user, event)} end) do
          {:ok, answer_of(table_id)}
        end
    end
  end

  # the edge and the activity both go, so the organiser keeps only the notification of the latest answer
  defp delete_answer(user, event) do
    answers_query(user, event) |> repo().delete_many()

    Activities.delete_by_subject_verb_object(user, @verb, event)
  end

  defp existing_edge(user, event), do: answers_query(user, event) |> repo().one()

  defp answers_query(user, events) do
    from(e in Edge,
      where:
        e.subject_id == ^id(user) and e.object_id in ^Enum.map(List.wrap(events), &id/1) and
          e.table_id in ^table_ids()
    )
  end

  # what inserting the answer returns: the answer's struct with its edge
  defp answer_struct(%{table_id: table_id, id: id} = edge),
    do: struct(Map.fetch!(@schemas, answer_of(table_id)), id: id, edge: edge)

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
