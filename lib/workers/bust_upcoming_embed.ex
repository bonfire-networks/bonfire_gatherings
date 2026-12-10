defmodule Bonfire.Gatherings.Workers.BustUpcomingEmbed do
  @moduledoc """
  Drops the saved copies of the upcoming events embed (`Bonfire.Gatherings.Web.WidgetUpcomingEventsLive`), so events that have ended since leave it. Run daily by `Oban.Plugins.Cron`: an event passing changes nothing that would bust them, unlike creating or editing one (`Bonfire.Gatherings.Events`), and a saved copy on disk has no expiry of its own.
  """
  use Oban.Worker, queue: :scheduled, max_attempts: 1

  @impl Oban.Worker
  def perform(_job) do
    Bonfire.Common.Utils.maybe_apply(Bonfire.UI.Common.Widgets, :bust_embed, [:upcoming_events],
      fallback_return: nil
    )

    :ok
  end
end
