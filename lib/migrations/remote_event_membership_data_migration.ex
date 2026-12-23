defmodule Bonfire.Gatherings.RemoteEventMembershipDataMigration do
  @moduledoc """
  Gives events hosted elsewhere the membership their host's document says, where ingest left them without one, or as invite only but still holding the public's grant to `:request`. Either way our people could ask to attend an event that takes no requests, as the boundary alone decides that.

  Only events that haven't ended (their end, else their start, is after now). Those with no stored ActivityPub `Event` document are left as they are, and counted in the log. Events hosted here are not touched.

  An event nothing grants anyone `:join` on is a candidate (one that takes requests, or only invited people, included), and gets its document's membership again, so re-running changes nothing. An event with a `:join` grant is left alone, even if its host's document has changed since (an `Update` applies that).
  """
  import Ecto.Query
  use Bonfire.Common.Utils
  alias EctoSparkles.DataMigration
  use DataMigration

  alias Bonfire.Gatherings.Events

  @impl DataMigration
  def base_query do
    join_acl_ids =
      Enum.map([:everyone_may_join, :locals_may_join], &Bonfire.Boundaries.Acls.get_id!/1)

    now = DateTime.utc_now()

    from(e in Bonfire.Gatherings.Event,
      join: c in Bonfire.Data.Social.Created,
      on: c.id == e.id,
      join: p in Bonfire.Data.ActivityPub.Peered,
      on: p.id == c.creator_id,
      join: ts in Bonfire.Data.Time.TimeSpan,
      on: ts.id == e.id,
      where: coalesce(ts.has_end, ts.has_beginning) > ^now,
      where:
        e.id not in subquery(
          from(ctl in Bonfire.Data.AccessControl.Controlled,
            where: ctl.acl_id in ^join_acl_ids,
            select: ctl.id
          )
        ),
      select: %{id: e.id}
    )
  end

  @impl DataMigration
  def config do
    %DataMigration.Config{
      async: true,
      batch_size: 500,
      throttle_ms: 100,
      repo: Bonfire.Common.Repo,
      first_id: "00000000000000000000000000"
    }
  end

  @impl DataMigration
  def migrate(results) do
    documents = event_documents(Enum.map(results, & &1.id))

    with missing when missing > 0 <- Enum.count(results, &(not is_map_key(documents, &1.id))),
         do:
           warn(
             missing,
             "events hosted elsewhere left as they are, as no ActivityPub document is stored for them"
           )

    Enum.each(documents, &safely_apply/1)
  end

  # the `Event` documents stored for these events, in one query: the object itself, or embedded in the activity that brought it
  defp event_documents(ids) do
    from(o in ActivityPub.Object, where: o.pointer_id in ^ids, select: {o.pointer_id, o.data})
    |> Bonfire.Common.Repo.all()
    |> Enum.reduce(%{}, fn {id, data}, documents ->
      case event_document(data) do
        nil -> documents
        document -> Map.put(documents, id, document)
      end
    end)
  end

  defp event_document(%{"type" => "Event"} = data), do: data
  defp event_document(%{"object" => %{"type" => "Event"} = data}), do: data
  defp event_document(_), do: nil

  # one at a time, so an event that fails loses only itself, not the rest of its batch
  defp safely_apply({id, document}) do
    case Bonfire.Boundaries.Dimensions.apply_membership(
           id,
           Events.remote_membership_slug(document),
           skip_boundary_check: true
         ) do
      :ok -> :ok
      other -> error(other, "Could not repair who may attend the event #{id}, going on")
    end
  rescue
    e -> error(e, "Could not repair who may attend the event #{id}, going on")
  end
end
