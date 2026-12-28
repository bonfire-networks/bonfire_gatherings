defmodule Bonfire.Gatherings.Web.EventsCalendarTest do
  @moduledoc "The month calendar in the sidebar of `/events` (`Bonfire.Gatherings.Web.WidgetEventsCalendarLive`): a dot on each day an event the viewer may see starts, and a click on a day narrows the list to it."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  alias Bonfire.Gatherings.Events

  doctest Bonfire.Gatherings.Web.WidgetEventsCalendarLive, import: true

  setup do
    account = fake_account!()
    me = fake_user!(account)
    {:ok, conn: conn(user: me, account: account), me: me}
  end

  # noon (UTC, the zone of a test viewer) on a day of the current month, which the calendar opens on
  defp day(n), do: Date.utc_today() |> Date.beginning_of_month() |> Date.add(n - 1)
  defp noon(date), do: DateTime.new!(date, ~T[12:00:00], "Etc/UTC")

  defp event!(user, name, starts, opts \\ []) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: opts[:boundary] || "public",
        event_attrs: %{
          post_content: %{name: name},
          # ending well ahead, so the upcoming list has it whichever day of the month it is now
          time_span: %{has_beginning: starts, has_end: DateTime.add(DateTime.utc_now(), 40, :day)}
        }
      )

    event
  end

  defp day_button(date), do: "[data-role=calendar_day][data-date='#{Date.to_iso8601(date)}']"

  test "calendar dots follow the selected tab", %{conn: conn, me: me} do
    friend = fake_user!(fake_account!())
    assert {:ok, _} = Bonfire.Social.Graph.Follows.follow(me, friend)
    event!(friend, "Neighbourhood Meetup", noon(day(3)))
    event!(me, "My Workshop", noon(day(5)))

    conn
    |> visit("/events/my")
    |> wait_async()
    |> assert_has("#{day_button(day(5))} [data-role=calendar_dot]")
    |> refute_has("#{day_button(day(3))} [data-role=calendar_dot]")
    |> click_link("[data-role=events_tabs] a", "Following")
    |> wait_async()
    |> assert_has("#{day_button(day(3))} [data-role=calendar_dot]")
    |> refute_has("#{day_button(day(5))} [data-role=calendar_dot]")
  end

  test "clicking a day lists only the events of that day, and clicking it again lists them all",
       %{conn: conn, me: me} do
    event!(me, "First Day Fair", noon(day(1)))
    event!(me, "Twentieth Day Fair", noon(day(20)))

    conn
    |> visit("/events")
    |> wait_async()
    # control: both are listed, and both their days have a dot
    |> assert_has("[data-id=event_preview]", text: "First Day Fair")
    |> assert_has("[data-id=event_preview]", text: "Twentieth Day Fair")
    |> assert_has("#{day_button(day(1))} [data-role=calendar_dot]")
    |> assert_has("#{day_button(day(20))} [data-role=calendar_dot]")
    # (the first day: the fair of the 20th starts after it ends, while the first day's lasts into the 20th)
    |> click_link(day_button(day(1)), "1")
    |> wait_async()
    |> assert_has("#{day_button(day(1))}[aria-current=true]")
    |> assert_has("[data-id=event_preview]", text: "First Day Fair")
    |> refute_has("[data-id=event_preview]", text: "Twentieth Day Fair")
    |> click_link(day_button(day(1)), "1")
    |> wait_async()
    |> refute_has("[data-role=calendar_day][aria-current=true]")
    |> assert_has("[data-id=event_preview]", text: "Twentieth Day Fair")
  end

  test "an arrow lists its month's events and a day its own, at addresses that can be opened in a new tab, and leaving them lists the upcoming ones again",
       %{conn: conn, me: me} do
    next = Date.shift(day(1), month: 1)
    later = Date.shift(day(1), month: 2)
    event!(me, "Next Month Fair", noon(next))
    event!(me, "Later Fair", noon(later))
    month = Calendar.strftime(next, "%Y-%m")

    conn
    |> visit("/events/my")
    |> wait_async()
    # control: both are upcoming
    |> assert_has("[data-id=event_preview]", text: "Next Month Fair")
    |> assert_has("[data-id=event_preview]", text: "Later Fair")
    |> click_link("[data-role=calendar_next]", "")
    |> wait_async()
    |> assert_path("/events/my", query_params: %{"month" => month})
    |> assert_has("a#{day_button(next)}[href^='/events/my?day=#{Date.to_iso8601(next)}#']")
    |> assert_has("[data-id=event_preview]", text: "Next Month Fair")
    |> refute_has("[data-id=event_preview]", text: "Later Fair")
    # as the browser's Back button does
    |> unwrap(&Phoenix.LiveViewTest.render_patch(&1, "/events/my"))
    |> wait_async()
    |> refute_has(day_button(next))
    |> assert_has("[data-id=event_preview]", text: "Later Fair")

    # the address, as a new tab opens it
    conn
    |> visit("/events/my?day=#{Date.to_iso8601(next)}")
    |> wait_async()
    |> assert_has("#{day_button(next)}[aria-current=true]")
    |> assert_has("[data-id=event_preview]", text: "Next Month Fair")
  end

  test "an event a viewer may not see puts no dot on its day for them; its creator sees the dot",
       %{conn: conn, me: me} do
    event!(me, "Secret Supper", noon(day(3)), boundary: "mentions")

    # control: the creator sees it, and its dot
    conn
    |> visit("/events")
    |> wait_async()
    |> assert_has("[data-id=event_preview]", text: "Secret Supper")
    |> assert_has("#{day_button(day(3))} [data-role=calendar_dot]")

    account = fake_account!()
    stranger = fake_user!(account)

    conn(user: stranger, account: account)
    |> visit("/events")
    |> wait_async()
    |> assert_has(day_button(day(3)))
    |> refute_has("#{day_button(day(3))} [data-role=calendar_dot]")
  end

  # the scrolling itself is in the component's JS hook, which these tests don't run: they check what it matches on
  defp day_group(date),
    do: "[data-role=events_day_group][data-date='#{Date.to_iso8601(date)}']"

  test "each day group of the list carries its date, the same as its day in the calendar",
       %{conn: conn, me: me} do
    event!(me, "First Day Fair", noon(day(1)))
    event!(me, "Twentieth Day Fair", noon(day(20)))

    conn
    |> visit("/events")
    |> wait_async()
    |> assert_has("#{day_group(day(1))} [data-id=event_preview]", text: "First Day Fair")
    |> assert_has("#{day_group(day(20))} [data-id=event_preview]", text: "Twentieth Day Fair")
    |> refute_has("#{day_group(day(1))} [data-id=event_preview]", text: "Twentieth Day Fair")
    |> assert_has(day_button(day(20)))
  end

  test "in an order with no day headings, the group has no date", %{conn: conn, me: me} do
    event!(me, "First Day Fair", noon(day(1)))

    conn
    |> visit("/events")
    |> wait_async()
    |> click_button("[data-role=feed_order_option]", "Newest first")
    |> wait_async()
    # control: the group is there, with its event
    |> assert_has("[data-role=events_day_group] [data-id=event_preview]", text: "First Day Fair")
    |> refute_has("[data-role=events_day]")
    |> refute_has("[data-role=events_day_group][data-date]")
  end
end
