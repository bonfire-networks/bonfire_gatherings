defmodule Bonfire.Gatherings.Import.ICalEventAttrsTest do
  @moduledoc "How one `VEVENT` becomes the attrs of an event, and which ones don't."
  use Bonfire.Gatherings.DataCase, async: true

  alias Bonfire.Gatherings.Import.ICal, as: ICalImport
  alias Bonfire.Gatherings.Test.ICalFixtures

  @now ~U[2030-06-01 12:00:00Z]

  defp events(path) do
    {:ok, calendar} = path |> File.read!() |> ICal.from_binary()
    Map.new(calendar.events, &{&1.uid, &1})
  end

  defp attrs(events, uid, opts \\ []),
    do: ICalImport.event_attrs(events[uid], Keyword.merge([now: @now, past_days: 15], opts))

  test "a Totnes cinema event keeps its name, body, start in its zone, place and link" do
    events = events(ICalFixtures.totnes_path())

    assert {:ok, %{attrs: attrs, url: url, image: image}} =
             attrs(events, "10000484-1797429600-1797429600@totnescinema.co.uk")

    assert url == "https://totnescinema.co.uk/03/event/white-christmas-u-1h-59m-matinee-2pm/"
    assert image == "https://totnescinema.co.uk/03/wp-content/uploads/2026/11/WHITE-XMAS-2.jpg"

    assert %{
             post_content: %{name: "WHITE CHRISTMAS (U) 1h 59m MATINEE 2PM", html_body: body},
             time_span: %{has_beginning: begin, timezone: "Europe/London"},
             place: "Totnes Cinema, 27a High St, Totnes, Devon, TQ9 5NP, United Kingdom",
             extra_info: %{info: %{"external_participation_url" => ^url}}
           } = attrs

    assert body =~ "Michael Curtiz"
    assert DateTime.compare(begin, ~U[2040-12-16 14:00:00Z]) == :eq

    # its end is its start, so the event has none
    refute Map.get(attrs.time_span, :has_end)
    # it has a link, so its UID is not kept
    refute get_in(attrs, [:extra_info, :info, "ical_uid"])
  end

  test "a Facebook event has its name trimmed, its place and the URL in its description unfolded, and its URL as its link" do
    events = events(ICalFixtures.facebook_path())

    assert {:ok, %{attrs: attrs, url: url, image: nil}} =
             attrs(events, "e1505472744852621@facebook.com")

    assert url == "https://www.facebook.com/events/1505472744852621/"
    assert attrs.post_content.name == "Nutcracker Dance Workshop"
    # the continuation line is joined to the one before it
    assert attrs.place == "Mitchell Arts Centre,Broad Street, Stoke-on-Trent"
    assert attrs.post_content.html_body =~ "Aged 7+"
    assert attrs.extra_info.info == %{"external_participation_url" => url}
  end

  test "a description whose last line is the event's link loses that line, and keeps the rest" do
    events = events(ICalFixtures.facebook_path())

    assert {:ok, %{attrs: attrs, url: url}} = attrs(events, "e1505472744852621@facebook.com")

    body = attrs.post_content.html_body
    assert body =~ "Join us for a Nutcracker inspired dance workshop"
    refute body =~ url
    refute body =~ "facebook.com"
  end

  test "a description that only mentions the link in its text keeps it" do
    event = %{
      hd(Map.values(events(ICalFixtures.facebook_path())))
      | description:
          "More at https://www.facebook.com/events/1505472744852621/ for all the details"
    }

    assert {:ok, %{attrs: attrs, url: url}} =
             ICalImport.event_attrs(event, now: @now, past_days: 15)

    assert attrs.post_content.html_body =~ url
  end

  test "an event with no link keeps its UID, and a link as its place is left for the online address" do
    events = events(ICalFixtures.import_path())

    assert {:ok, %{attrs: attrs, url: nil}} = attrs(events, "link-location@example.local")
    assert attrs.place == "https://meet.example.local/room"
    assert attrs.extra_info.info["ical_uid"] == "link-location@example.local"
    assert DateTime.compare(attrs.time_span.has_end, ~U[2040-12-01 19:00:00Z]) == :eq
  end

  test "an event with no start is skipped, and so is one that ended before the days kept" do
    events = events(ICalFixtures.import_path())

    assert {:skip, :no_start} = attrs(events, "no-start@example.local")

    # it ended on 2020-03-01: 31 days before the first time, 1 day before the second
    assert {:skip, :past} = attrs(events, "long-ago@example.local", now: ~U[2020-04-01 00:00:00Z])
    assert {:ok, _} = attrs(events, "long-ago@example.local", now: ~U[2020-03-02 00:00:00Z])
  end

  test "a recurring event starts at its first occurrence that hasn't ended" do
    events = events(ICalFixtures.import_path())

    # 2030-06-01 is a Saturday: the next Tuesday is the 4th, at 19:00 for one hour
    assert {:ok, %{attrs: attrs, recurring?: true}} = attrs(events, "weekly@example.local")
    assert DateTime.compare(attrs.time_span.has_beginning, ~U[2030-06-04 19:00:00Z]) == :eq
    assert DateTime.compare(attrs.time_span.has_end, ~U[2030-06-04 20:00:00Z]) == :eq

    # one that isn't recurring says so
    assert {:ok, %{recurring?: false}} = attrs(events, "town-hall@example.local")
  end

  test "a recurring event with no occurrence left is skipped as past" do
    rule = %ICal.Recurrence{frequency: :weekly, count: 2}

    event = %ICal.Event{
      uid: "ended-series@example.local",
      summary: "Over",
      dtstart: ~U[2020-01-07 19:00:00Z],
      dtend: ~U[2020-01-07 20:00:00Z],
      rrule: rule
    }

    assert {:skip, :past} = ICalImport.event_attrs(event, now: @now, past_days: 15)
  end
end
