defmodule Bonfire.Gatherings.EventInviteGrantDataMigration do
  @moduledoc """
  Lets those who can see an event invite to it (`Bonfire.Gatherings.WhoCanInvite.grant_viewers/1`), for the events made or received before that was set on their boundary, without which nobody but the organiser may invite.

  Only events that haven't ended (their end, else their start, is after now, or they have no time), and are not invite only (which have their own level of who can invite). An event with no membership at all reads as invite only, so it is left too. Limitation: one with no end that started earlier today is left out, though it has not ended.

  Safe to re-run: granting again changes nothing.
  """
  import Ecto.Query
  use Bonfire.Common.Utils
  alias EctoSparkles.DataMigration
  use DataMigration

  alias Bonfire.Gatherings.Event

  @impl DataMigration
  def base_query do
    now = DateTime.utc_now()

    from(e in Event,
      left_join: ts in Bonfire.Data.Time.TimeSpan,
      on: ts.id == e.id,
      where:
        is_nil(coalesce(ts.has_end, ts.has_beginning)) or
          coalesce(ts.has_end, ts.has_beginning) > ^now,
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
    Enum.each(results, &safely_grant/1)
  end

  # one at a time, so an event that fails loses only itself, not the rest of its batch
  defp safely_grant(%{id: id}) do
    with slug when slug != "invite_only" <- Bonfire.Boundaries.Presets.membership_slug(id),
         {:error, _} = failed <- Bonfire.Gatherings.WhoCanInvite.grant_viewers(%Event{id: id}) do
      error(failed, "Could not let those who see the event #{id} invite, going on")
    end
  rescue
    e -> error(e, "Could not let those who see the event #{id} invite, going on")
  end
end
