defmodule Bonfire.Gatherings.Web.EventsGuestTest do
  @moduledoc """
  The controls of `/events` for a guest: links and a GET form, with the choice in the address (`layout`, `month`, `day`, `search`, `after`).

  Guests have no LiveView socket in a browser, while PhoenixTest connects one for them, so these tests read the HTML of plain GET requests and follow the links found in it.
  """
  # `@moduletag :ui` comes with this case
  use Bonfire.Gatherings.ConnCase, async: false

  alias Bonfire.Gatherings.Events

  doctest Bonfire.Gatherings.Web.EventsLive, only: [with_query: 3, time_label: 2]

  setup do
    {:ok, me: fake_user!(fake_account!())}
  end

  defp this_month, do: Date.beginning_of_month(Date.utc_today())
  defp month(shift), do: Date.shift(this_month(), month: shift)
  defp month_param(date), do: Calendar.strftime(date, "%Y-%m")

  defp event!(user, name, date, time \\ ~T[12:00:00]) do
    starts = DateTime.new!(date, time, "Etc/UTC")

    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: "public",
        event_attrs: %{
          post_content: %{name: name},
          time_span: %{has_beginning: starts, has_end: DateTime.add(starts, 1, :hour)}
        }
      )

    event
  end

  # `time_zone` is the one the browser keeps in its cookie, encoded as `bonfire_basic.js` does
  defp page(path, time_zone \\ nil) do
    conn = Phoenix.ConnTest.build_conn()

    if(time_zone,
      do: Plug.Test.put_req_cookie(conn, "timezone", URI.encode_www_form(time_zone)),
      else: conn
    )
    |> Phoenix.ConnTest.get(path)
    |> Phoenix.ConnTest.html_response(200)
    |> Floki.parse_document!()
  end

  defp listed(doc), do: doc |> Floki.find("[data-id=event_preview]") |> Floki.text()

  # the address of the one link this selector finds
  defp href(doc, selector) do
    assert [href] = doc |> Floki.find("a#{selector}") |> Floki.attribute("href")
    href
  end

  defp params(href), do: URI.decode_query(URI.parse(href).query || "")

  defp day(date), do: "[data-role=calendar_day][data-date='#{Date.to_iso8601(date)}']"

  test "the layout switch goes to tiles and back, and the page's other links keep the choice", %{
    me: me
  } do
    event!(me, "Next Month Fair", month(1))

    list = page("/events")
    assert listed(list) =~ "Next Month Fair"
    assert Floki.find(list, "[data-id=events_grid]") == []

    tiles = page(href(list, "[data-role=events_layout_tile]"))
    assert listed(tiles) =~ "Next Month Fair"
    assert Floki.find(tiles, "[data-id=events_grid]") != []
    assert Floki.find(tiles, "a[data-role=events_layout_tile][aria-current=true]") != []

    for link <- Floki.find(tiles, "[data-role=events_tabs] a, [data-role=events_time_menu] a"),
        [href] = Floki.attribute(link, "href"),
        do: assert(%{"layout" => "tile"} = params(href))

    back = page(href(tiles, "[data-role=events_layout_list]"))
    assert Floki.find(back, "[data-id=events_grid]") == []
  end

  test "the month arrows list the events of that month, past ones included, and open the calendar on it",
       %{me: me} do
    event!(me, "Previous Month Fair", month(-1))
    event!(me, "Next Month Fair", month(1))
    event!(me, "Later Fair", month(2))

    # control: the upcoming list has both of the later ones, not the past one
    start = page("/events")
    assert listed(start) =~ "Next Month Fair"
    assert listed(start) =~ "Later Fair"
    refute listed(start) =~ "Previous Month Fair"

    next_href = href(start, "[data-role=calendar_next]")
    assert params(next_href)["month"] == month_param(month(1))

    next = page(next_href)
    assert listed(next) =~ "Next Month Fair"
    refute listed(next) =~ "Later Fair"
    assert Floki.find(next, "#{day(month(1))} [data-role=calendar_dot]") != []

    # the arrows go on from the month shown
    assert params(href(next, "[data-role=calendar_next]"))["month"] == month_param(month(2))
    assert params(href(next, "[data-role=calendar_previous]"))["month"] == month_param(month(0))

    previous = page(href(start, "[data-role=calendar_previous]"))
    assert listed(previous) =~ "Previous Month Fair"
    refute listed(previous) =~ "Next Month Fair"
  end

  test "a month with no events says so, rather than going to the past events", %{me: me} do
    event!(me, "Previous Month Fair", month(-1))

    doc = page("/events/discover?month=#{month_param(month(3))}")

    assert doc |> Floki.find("[data-id=events_empty]") |> Floki.text() =~
             "No events on these dates"

    assert Floki.find(doc, day(month(3))) != []
  end

  test "a day lists its events only, and picking it again lists its month", %{me: me} do
    first = month(1)
    tenth = Date.add(first, 9)
    event!(me, "First Day Fair", first)
    event!(me, "Tenth Day Fair", tenth)

    # control: the month has both
    in_month = page("/events/discover?month=#{month_param(first)}")
    assert listed(in_month) =~ "First Day Fair"
    assert listed(in_month) =~ "Tenth Day Fair"

    picked = page(href(in_month, day(tenth)))
    assert listed(picked) =~ "Tenth Day Fair"
    refute listed(picked) =~ "First Day Fair"
    assert Floki.find(picked, "a#{day(tenth)}[data-picked]") != []

    again = page(href(picked, day(tenth)))
    assert listed(again) =~ "Tenth Day Fair"
    assert listed(again) =~ "First Day Fair"
  end

  test "a day's link goes to that day in the list, which can start with an event still going on from an earlier one",
       %{me: me} do
    first = month(1)
    second = Date.add(first, 1)

    {:ok, _} =
      Events.create(
        current_user: me,
        boundary: "public",
        event_attrs: %{
          post_content: %{name: "Two Day Festival"},
          time_span: %{
            has_beginning: DateTime.new!(first, ~T[12:00:00], "Etc/UTC"),
            has_end: DateTime.new!(second, ~T[18:00:00], "Etc/UTC")
          }
        }
      )

    event!(me, "Second Day Fair", second)

    link = href(page("/events/discover?month=#{month_param(first)}"), day(second))
    doc = page(link)

    # control: the festival is listed first, under the day it started
    assert ["Two Day Festival", _] =
             Regex.scan(~r/Two Day Festival|Second Day Fair/, listed(doc))
             |> List.flatten()
             |> Enum.uniq()

    assert [group] = Floki.find(doc, "#" <> URI.parse(link).fragment)
    assert Floki.text(group) =~ "Second Day Fair"
    refute Floki.text(group) =~ "Two Day Festival"
  end

  test "days are those of the time zone in the browser's cookie, else UTC", %{me: me} do
    tenth = Date.add(month(1), 9)
    eleventh = Date.add(tenth, 1)
    # 05:00 on the eleventh in Tokyo
    event!(me, "Evening Fair", tenth, ~T[20:00:00])

    on = fn date, time_zone ->
      listed(page("/events/discover?day=#{Date.to_iso8601(date)}", time_zone)) =~ "Evening Fair"
    end

    # control: with no cookie it is on the tenth
    assert on.(tenth, nil)
    refute on.(eleventh, nil)

    assert on.(eleventh, "Asia/Tokyo")
    refute on.(tenth, "Asia/Tokyo")

    month = page("/events/discover?month=#{month_param(tenth)}", "Asia/Tokyo")
    assert Floki.find(month, "#{day(eleventh)} [data-role=calendar_dot]") != []
    assert Floki.find(month, "#{day(tenth)} [data-role=calendar_dot]") == []
  end

  test "the time menu shows the month or day picked, with neither Upcoming nor Past ticked", %{
    me: me
  } do
    first = month(1)
    event!(me, "Next Month Fair", first)

    shown = fn doc ->
      doc |> Floki.find("[data-role=events_time]") |> Floki.text() |> String.trim()
    end

    ticked = fn doc ->
      doc
      |> Floki.find("[data-role=events_time_menu] a[aria-current]")
      |> Enum.map(&(&1 |> Floki.text() |> String.trim()))
    end

    # control: with no date it is the list's own time
    upcoming = page("/events/discover")
    assert {shown.(upcoming), ticked.(upcoming)} == {"Upcoming", ["Upcoming"]}
    past = page("/events/discover/past")
    assert {shown.(past), ticked.(past)} == {"Past", ["Past"]}

    in_month = page("/events/discover?month=#{month_param(first)}")
    assert {shown.(in_month), ticked.(in_month)} == {Calendar.strftime(first, "%B %Y"), []}

    on_day = page("/events/discover?day=#{Date.to_iso8601(first)}")
    assert {shown.(on_day), ticked.(on_day)} == {Calendar.strftime(first, "%-d %B"), []}

    # both choices leave the date
    for doc <- [in_month, on_day] do
      assert doc |> Floki.find("[data-role=events_time_menu] a") |> Floki.attribute("href") ==
               ["/events/discover", "/events/discover/past"]
    end
  end

  test "a month or day that isn't one, or an unknown layout, is ignored", %{me: me} do
    event!(me, "Next Month Fair", month(1))

    for query <- ["month=2027-13", "month=nope", "day=2027-02-31", "layout=nope", "month[]=1"] do
      doc = page("/events/discover?#{query}")
      assert listed(doc) =~ "Next Month Fair"
      assert Floki.find(doc, "[data-id=events_grid]") == []
    end
  end

  test "load more goes to the next events, in the same layout and month", %{me: me} do
    # one more than a page of them (2 in tests)
    for {name, n} <- [{"First Thing", 1}, {"Second Thing", 2}, {"Third Thing", 3}],
        do: event!(me, name, Date.add(month(1), n))

    doc = page("/events/discover?layout=tile&month=#{month_param(month(1))}")
    assert listed(doc) =~ "First Thing"
    assert listed(doc) =~ "Second Thing"
    refute listed(doc) =~ "Third Thing"

    more = page(href(doc, "[data-role=events_load_more]"))
    assert listed(more) =~ "Third Thing"
    refute listed(more) =~ "First Thing"
    assert Floki.find(more, "[data-id=events_grid]") != []
  end

  test "no control sends a guest to login: none is left that needs a socket", %{me: me} do
    event!(me, "Next Month Fair", month(1))

    # `bonfire_basic.js` turns a `phx-click` into a request that ends at login, even on a link
    needs_socket = [
      "[data-id=events_layout] [phx-click]",
      "[data-id=events_calendar] [data-role=calendar_day][phx-click]",
      "[data-id=events_calendar] [data-role=calendar_previous][phx-click]",
      "[data-id=events_calendar] [data-role=calendar_next][phx-click]",
      "[phx-click='load_more']",
      "[data-role=toggle_filters]",
      # sorting and filtering, until they have links too
      "[data-role=feed_preferences_widget]"
    ]

    for path <- ["/events", "/events?layout=tile"], selector <- needs_socket do
      assert {path, selector, []} == {path, selector, Floki.find(page(path), selector)}
    end
  end
end
