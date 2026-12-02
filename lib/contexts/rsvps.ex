defmodule Bonfire.Gatherings.RSVPs do
  @moduledoc "Answering an event (going, interested, not going): one answer per person and event, which a new answer replaces. The answers (`Bonfire.Gatherings.RSVP.Going`, `Interested` and `NotGoing`) are each an `Edge` from the person to the event, with the answer's own table id, and at most one per person and event (a unique index across the three). They are seen only by the person who gave them (the `mentions` boundary, as a like is), so the organiser's list reads them without a boundary check."
  use Bonfire.Common.Utils
  use Bonfire.Common.Repo
  import Ecto.Query
  import Untangle

  alias Bonfire.Data.Edges.Edge
  alias Bonfire.Data.Edges.EdgeTotal
  alias Bonfire.Gatherings.RSVP.{Going, Interested, NotGoing}
  alias Bonfire.Social.Activities
  alias Bonfire.Social.Edges

  @schemas %{going: Going, interested: Interested, not_going: NotGoing}
  @answers Map.keys(@schemas)

  # the activity's verb: an answer is a way of joining the event, and what it says (going, interested, not going) is read from its edge's table
  @verb :join

  @doc "The schemas of the answers."
  def possible_answers, do: [Going, Interested, NotGoing]

  @doc """
  Records the person's answer to the event, in place of any earlier one.

  Refused (`{:error, message}`) if the person cannot read the event, or the event is hosted elsewhere and they may not `:join` it (its boundary grants that only when its host takes answers over ActivityPub). Answering the same again changes nothing; a different answer deletes the earlier edge and its activity, and inserts the new one, in one transaction. The event's creator is notified of the answer, unless they gave it.

  The answer to an event hosted elsewhere is sent to its organiser alone (see `Bonfire.Gatherings.RSVPs.Federation`), once it is stored. The answer to an event hosted here is not federated.

  Returns `{:ok, answer}`, the answer's struct with its `edge`: the same whether the answer is new, or already given.
  """
  def answer(user, event, answer, opts \\ [])

  def answer(%{} = user, %{} = event, answer, opts) when answer in @answers do
    event = repo().maybe_preload(event, created: [creator: [character: :peered]])

    cond do
      not Bonfire.Boundaries.can?(user, :read, event) ->
        error(l("Sorry, you cannot answer this event"))

      not Bonfire.Social.is_local?(event) and not Bonfire.Boundaries.can?(user, :join, event) ->
        error(l("Sorry, the host of this event does not take answers from other instances"))

      true ->
        do_answer(user, event, answer, opts)
    end
  end

  def answer(_user, _event, _answer, _opts), do: error(l("Sorry, you cannot answer this event"))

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
