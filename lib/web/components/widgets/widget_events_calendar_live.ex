defmodule Bonfire.Gatherings.Web.WidgetEventsCalendarLive do
  @moduledoc """
  The month calendar in the sidebar of `/events`: a dot on each day an event of the list starts (`Bonfire.Gatherings.Events.start_days/3`, with the list's own filters and the viewer's boundaries), and a click on a day scrolls to it if the list already shows it (the colocated JS hook, on the list's `data-date` day groups, with nothing sent to the server), else narrows the list to it.

  The picked day is not kept here but read from the list's filters (`happening_from` and `happening_until` spanning one day in the viewer's zone), so whatever else changes them (Filters, the reset button, Discover and My events) leaves the calendar in step. A click sends the filters to the page as the filters panel does (`{Bonfire.UI.Social.FeedFiltersModalContentLive, :apply, filters}`, which `Bonfire.Gatherings.Web.EventsLive` handles); a click on the picked day clears it. The month shown is this component's own state: it opens on the current month and stays where the viewer moved it when the page sends new filters.

  Days are those of the viewer's zone, as the Happening filter's are (`Bonfire.Social.FeedFilters.happening_dates/3`); the list's day headings use each event's own zone, so an event elsewhere can sit under the day before or after the one picked.
  """
  use Bonfire.UI.Common.Web, :stateful_component

  alias Bonfire.Gatherings.Events
  alias Bonfire.Social.FeedFilters

  @doc "The list's filters as the page applies them (`Bonfire.Gatherings.Web.EventsLive`'s `filters`)."
  prop filters, :any, default: %{}

  @doc "The category or label groups the list is narrowed to (the page's `tags`), for the dots."
  prop tags, :any, default: nil

  @doc "The list's feed for the dots, one of `:explore`, `:following` or `:my_events`."
  prop feed_name, :atom, default: :explore

  @doc "The calendar feed of what the page lists, `{feed_name, params}` (`Bonfire.Gatherings.Web.EventsLive.subscribe_feed/3`), for the \"Subscribe\" link in the header; none without it."
  prop subscribe_feed, :any, default: nil

  def update(assigns, socket) do
    socket = assign(socket, assigns)
    time_zone = time_zone(socket)
    today = today(time_zone)

    {:ok,
     socket
     |> assign(
       time_zone: time_zone,
       selected: picked_day(socket.assigns.filters, time_zone),
       today: today,
       first_weekday: first_weekday()
     )
     |> assign_new(:month, fn -> Date.beginning_of_month(today) end)
     |> load_days()}
  end

  def handle_event("previous_month", _params, socket),
    do:
      {:noreply,
       socket
       |> assign(month: Date.shift(socket.assigns.month, month: -1))
       |> load_days()}

  def handle_event("next_month", _params, socket),
    do:
      {:noreply,
       socket |> assign(month: Date.shift(socket.assigns.month, month: 1)) |> load_days()}

  def handle_event("pick_day", %{"date" => date}, socket) do
    with {:ok, date} <- Date.from_iso8601(date) do
      send(
        self(),
        {Bonfire.UI.Social.FeedFiltersModalContentLive, :apply,
         day_filters(
           socket.assigns.filters,
           date,
           socket.assigns.selected,
           socket.assigns.time_zone
         )}
      )
    end

    {:noreply, socket}
  end

  @doc """
  The list's filters with `date` picked: from its start to the next day's in `time_zone`, with no side of now (so a day already past lists its events). The day already picked clears instead, back to the list's own side of now.

      iex> filters = Bonfire.Gatherings.Web.WidgetEventsCalendarLive.day_filters(%{nearby: nil}, ~D[2026-12-23], nil, "Etc/UTC")
      iex> {filters.happening_from, filters.happening_until, filters.time_span}
      {~U[2026-12-23 00:00:00Z], ~U[2026-12-24 00:00:00Z], nil}

      iex> Bonfire.Gatherings.Web.WidgetEventsCalendarLive.day_filters(%{nearby: nil, time_span: nil, happening_from: 1, happening_until: 2}, ~D[2026-12-23], ~D[2026-12-23], "Etc/UTC")
      %{nearby: nil}
  """
  def day_filters(filters, date, selected, _time_zone) when date == selected,
    do: filters |> Map.new() |> Map.drop([:happening_from, :happening_until, :time_span])

  def day_filters(filters, date, _selected, time_zone),
    do:
      filters
      |> Map.new()
      |> Map.merge(FeedFilters.happening_dates(date, date, time_zone))
      |> Map.put(:time_span, nil)

  @doc """
  The day the filters narrow the list to, when they span exactly one day in `time_zone` (as `day_filters/4` sets them), else nil.

      iex> Bonfire.Gatherings.Web.WidgetEventsCalendarLive.picked_day(%{happening_from: ~U[2026-12-22 23:00:00Z], happening_until: ~U[2026-12-23 23:00:00Z]}, "Europe/Rome")
      ~D[2026-12-23]

      iex> Bonfire.Gatherings.Web.WidgetEventsCalendarLive.picked_day(%{happening_from: ~U[2026-12-21 00:00:00Z], happening_until: ~U[2026-12-28 00:00:00Z]}, "Etc/UTC")
      nil
  """
  def picked_day(filters, time_zone) do
    with %DateTime{} = from <- e(filters, :happening_from, nil),
         %DateTime{} = until <- e(filters, :happening_until, nil),
         {:ok, local} <- DateTime.shift_zone(from, time_zone, Tzdata.TimeZoneDatabase),
         day = DateTime.to_date(local),
         %{happening_from: day_from, happening_until: day_until} <-
           FeedFilters.happening_dates(day, day, time_zone),
         :eq <- DateTime.compare(from, day_from),
         :eq <- DateTime.compare(until, day_until) do
      day
    else
      _ -> nil
    end
  end

  @doc """
  The weeks shown for the month of `month`, each a list of 7 dates starting on `first_weekday` (1 Monday … 7 Sunday), with the days of the months before and after that fill its first and last week.

      iex> weeks = Bonfire.Gatherings.Web.WidgetEventsCalendarLive.weeks(~D[2026-12-17])
      iex> {hd(hd(weeks)), List.last(List.last(weeks)), length(weeks)}
      {~D[2026-11-30], ~D[2027-01-03], 5}

      iex> Bonfire.Gatherings.Web.WidgetEventsCalendarLive.weeks(~D[2026-12-17], 7) |> hd() |> hd()
      ~D[2026-11-29]
  """
  def weeks(%Date{} = month, first_weekday \\ 1) do
    first = Date.beginning_of_month(month)
    last = Date.end_of_month(month)
    last_weekday = rem(first_weekday + 5, 7) + 1

    Date.range(
      Date.add(first, -rem(Date.day_of_week(first) - first_weekday + 7, 7)),
      Date.add(last, rem(last_weekday - Date.day_of_week(last) + 7, 7))
    )
    |> Enum.chunk_every(7)
  end

  @doc """
  The text colour of a day's number, so days with events stand out and past days recede: none for the picked day (the filled day sets its own colours), bright for today and for days to come with events, muted for days to come without events and past days with events, subtle for past days without events.

      iex> day_tone(~D[2026-12-21], ~D[2026-12-17], nil, true)
      "text-base-content"
      iex> day_tone(~D[2026-12-22], ~D[2026-12-17], nil, false)
      "text-muted"
      iex> day_tone(~D[2026-12-11], ~D[2026-12-17], nil, true)
      "text-muted"
      iex> day_tone(~D[2026-12-10], ~D[2026-12-17], nil, false)
      "text-subtle"
      iex> day_tone(~D[2026-12-17], ~D[2026-12-17], nil, false)
      "text-base-content"
      iex> day_tone(~D[2026-12-11], ~D[2026-12-17], ~D[2026-12-11], true)
      nil
  """
  def day_tone(day, _today, day, _has_events?), do: nil
  def day_tone(today, today, _selected, _has_events?), do: "text-base-content"

  def day_tone(day, today, _selected, has_events?) do
    case {has_events?, Date.compare(day, today) == :lt} do
      {true, false} -> "text-base-content"
      {false, true} -> "text-subtle"
      _ -> "text-muted"
    end
  end

  @doc "The first day of the week where the viewer's locale is (1 Monday … 7 Sunday, from CLDR), else Monday."
  def first_weekday do
    with true <- Code.ensure_loaded?(Cldr.Calendar),
         %{} = locale <- Bonfire.Common.Localise.get_locale(),
         day when day in 1..7 <- Cldr.Calendar.first_day_for_locale(locale) do
      day
    else
      _ -> 1
    end
  end

  defp load_days(socket) do
    filters =
      case socket.assigns.tags do
        tags when tags in [nil, []] -> socket.assigns.filters
        tags -> Map.put(Map.new(socket.assigns.filters), :tags, tags)
      end

    assign(socket,
      weeks: weeks(socket.assigns.month, socket.assigns.first_weekday),
      days:
        try do
          Events.start_days(socket.assigns.month, filters,
            current_user: current_user(socket),
            feed_name: socket.assigns.feed_name,
            time_zone: socket.assigns.time_zone
          )
        rescue
          # a failed load shows the month with no dots, instead of taking the page down (not cached, as events change outside this module)
          e ->
            Bonfire.Common.Errors.debug_exception(
              "Could not load the days with events, showing none",
              e,
              __STACKTRACE__
            )

            []
        end
        |> MapSet.new()
    )
  end

  # the viewer's zone as the filters panel reads it, so a day here is a day there
  defp time_zone(socket),
    do:
      maybe_apply(Bonfire.UI.Social.FeedFiltersModalContentLive, :viewer_time_zone, [socket],
        fallback_return: "Etc/UTC"
      )

  defp today(time_zone) do
    case DateTime.now(time_zone, Tzdata.TimeZoneDatabase) do
      {:ok, now} -> DateTime.to_date(now)
      _ -> Date.utc_today()
    end
  end
end
