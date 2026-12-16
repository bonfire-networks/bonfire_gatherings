defmodule Bonfire.Gatherings.CalendarFeed do
  @moduledoc """
  A feed as a calendar to subscribe to: the upcoming events of any feed (the local feed, a person's, ...), as an iCalendar file, which a calendar app fetches again from time to time. Served by `Bonfire.UI.Social.FeedController` for `/feed/:feed_name[/:param]/feed.ics`.
  """
  use Bonfire.Common.Utils
  use Bonfire.Common.Repo

  alias Bonfire.Common.Enums
  alias Bonfire.Common.Settings
  alias Bonfire.Gatherings.Calendar
  alias Bonfire.Gatherings.Events
  alias Bonfire.Common.URIs

  @doc """
  The calendar of the events in a feed, as the file of `Calendar.to_ics/2`, named and with its refresh hint: `{:ok, ics}`.

  `feed_name` and `filters` are those of `Bonfire.Social.FeedLoader.feed/3`, so the feed's own filters apply (eg. `by` for a person's), on top of the events-only and upcoming filters. Each event is shown only if the viewer (`current_user` in `opts`, none for a guest) may read it. Other `opts` are `limit` and `after`, as for a feed, and `category` and `tag` (a username or id each), which keep to the events of that category (with its subtopics) and with that tag, both for those with both, as the events page does (`Bonfire.Gatherings.Events.tag_groups/3`): `{:error, :not_found}` when either is not found for the viewer.

  Limitations: one page of the feed, at most `limit/1` events of those that ended within the last `past_days/1` days or are still to come: the upcoming ones first, soonest first, then the past ones, latest first (the feed sort `:upcoming_first`), so a calendar with more loses its oldest past events, then its furthest upcoming ones. The `limit` of `opts` is ignored, as the feed route's page size is not a calendar's. It does not check that the viewer may open the feed itself: the caller does. Federated events are included as the feed holds them.

  Cost: the feed's own query, plus one query per mixin of the events (their post content, time span, place and links) and one for their `peered`, for the whole page. The creators (the organizer of each event) add 6 more queries (see `Bonfire.Gatherings.Calendar.ics_preloads/0`), also for the whole page whatever its size.
  """
  def feed(feed_name, filters \\ %{}, opts \\ []) do
    opts = to_options(opts)
    loader_opts = Keyword.take(opts, [:current_user, :after])

    # the window starts at the end of events that ended `past_days` ago, and has no upper side: `time_span` is left out so it does not narrow the window to upcoming events
    window = %{
      time_span: nil,
      happening_from: DateTime.add(DateTime.utc_now(), -past_days(opts), :day),
      # so the limit drops the oldest past events before any upcoming one
      sort_by: :upcoming_first
    }

    with {:ok, %{tags: tags}} <-
           Events.tag_groups(opts[:category], opts[:tag], Keyword.take(opts, [:current_user])) do
      events =
        Events.list_by_feed(
          :upcoming,
          window |> Map.merge(Map.new(filters)) |> Enums.maybe_put(:tags, tags),
          loader_opts
          |> Keyword.put(:feed_name, feed_name)
          |> Keyword.put(:limit, limit(opts))
        )
        |> e(:edges, [])
        # what `Calendar.to_ics/2` reads, loaded once for the page (as `Calendar.read/2` does for one)
        |> repo().maybe_preload(
          Calendar.ics_preloads() ++ [peered: []],
          Keyword.take(opts, [:current_user])
        )

      {:ok, Calendar.to_ics(events, name: name(feed_name), refresh: true)}
    end
  end

  @doc "How many days back the calendar reaches: events that ended within that many days are in it (`[Bonfire.Gatherings.CalendarFeed, :past_days]`, 15 by default). The viewer's own setting (`current_user` in `opts`) wins over the instance's; a guest gets the instance's. Limitation: it is the same for every feed, and 0 leaves out whatever has already ended."
  def past_days(opts \\ []) do
    Settings.declare_and_get(
      [
        name: l("How many days of past events to sync with external calendars"),
        description:
          l(
            "Events stay in your synced calendars for this many days after they end. 0 keeps only upcoming events."
          ),
        scopes: [:user, :instance],
        type: :integer,
        min: 0
      ],
      [Bonfire.Gatherings.CalendarFeed, :past_days],
      15,
      current_user: current_user(opts)
    )
  end

  @doc "The most events a calendar holds (`[Bonfire.Gatherings.CalendarFeed, :limit]`, 100 by default): upcoming ones first, then the latest past ones (see `feed/3`). The viewer's own setting (`current_user` in `opts`) wins over the instance's; a guest gets the instance's. It replaces the page size of the feed route."
  def limit(opts \\ []) do
    Settings.declare_and_get(
      [
        name: l("Maximum number of events to sync with external calendars"),
        description: l("Upcoming events come first, then the most recent past ones."),
        scopes: [:user, :instance],
        type: :integer,
        min: 1
      ],
      [Bonfire.Gatherings.CalendarFeed, :limit],
      100,
      current_user: current_user(opts)
    )
  end

  @doc "The name apps show for the calendar: the instance's name and what the feed is (its preset name, eg. `local`)."
  def name(feed_name) do
    "#{Config.get([:ui, :theme, :instance_name]) || URIs.base_uri().host}: #{feed_name}"
  end
end
