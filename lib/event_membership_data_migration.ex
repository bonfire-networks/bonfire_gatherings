defmodule Bonfire.Gatherings.EventMembershipDataMigration do
  @moduledoc """
  Gives the events made here before attendance had its own option the `open` membership, so people may still answer them: answering needs the `:join` verb, which only a membership grants.

  An event is taken to be one of those when it was made by someone on this instance and nothing grants anyone `:join` on it. Events hosted elsewhere are left alone (their host's `joinMode` decided their membership when they arrived), and so are those that already have a membership which grants `:join` (`open` or `local:members`). An event that was set to ask to attend or to invite only after attendance came in has no `:join` grant either, and cannot be told from one made before (`on_request` adds only `everyone_may_request`, which a public or local event has anyway), so it is opened too: run it before those options reach anyone.

  Safe to re-run: an event it has opened no longer matches.
  """
  import Ecto.Query
  use Bonfire.Common.Utils
  alias EctoSparkles.DataMigration
  use DataMigration

  @impl DataMigration
  def base_query do
    join_acl_ids =
      Enum.map([:everyone_may_join, :locals_may_join], &Bonfire.Boundaries.Acls.get_id!/1)

    from(e in Bonfire.Gatherings.Event,
      join: c in Bonfire.Data.Social.Created,
      on: c.id == e.id,
      left_join: p in Bonfire.Data.ActivityPub.Peered,
      on: p.id == c.creator_id,
      where: is_nil(p.id),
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
    Enum.each(results, &safely_open/1)
  end

  # one at a time, so an event that fails loses only itself, not the rest of its batch
  defp safely_open(%{id: id} = event) do
    case Bonfire.Boundaries.Dimensions.apply_membership(id, "open",
           skip_boundary_check: true,
           replace: false
         ) do
      :ok -> :ok
      other -> error(other, "Could not open the event #{inspect(event)} to attendance, going on")
    end
  rescue
    e -> error(e, "Could not open the event #{inspect(event)} to attendance, going on")
  end
end
