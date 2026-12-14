defmodule Bonfire.Gatherings.CalendarIcsTest do
  @moduledoc "An event as an iCalendar file (`Bonfire.Gatherings.Calendar.to_ics/1`): one `VEVENT` per event, times in UTC, and the text of the event as plain text."
  # `@moduletag :backend` comes with this case
  use Bonfire.Gatherings.DataCase, async: true

  import Bonfire.Me.Fake
  alias Bonfire.Gatherings.Calendar
  alias Bonfire.Gatherings.Events

  @begin ~U[2030-06-01 16:00:00Z]
  @end_ ~U[2030-06-01 18:30:00Z]

  # the event as the event page loads it
  defp event!(user, attrs \\ %{}) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: "public",
        event_attrs:
          Map.merge(
            %{
              post_content: %{name: "Garden party"},
              time_span: %{has_beginning: @begin, has_end: @end_}
            },
            attrs
          )
      )

    {:ok, event} =
      Bonfire.Social.Objects.read(event.id,
        current_user: user,
        preload: [:with_post_content, :with_object_peered]
      )

    Bonfire.Common.Repo.maybe_preload(
      event,
      Bonfire.Gatherings.Web.Preview.EventLive.preloads(),
      current_user: user
    )
  end

  # the unfolded lines of the file
  defp lines(ics), do: ics |> String.split(~r/\r?\n/, trim: true)

  defp parsed_event(ics), do: ics |> ICal.from_ics() |> Map.fetch!(:events) |> hd()

  setup do
    {:ok, user: fake_user!(fake_account!())}
  end

  test "an event is a calendar with one VEVENT, its stable UID, and its times in UTC", %{
    user: user
  } do
    event = event!(user)
    ics = Calendar.to_ics(event)
    lines = lines(ics)

    assert is_binary(ics)
    assert "BEGIN:VCALENDAR" in lines
    assert "VERSION:2.0" in lines
    assert "METHOD:PUBLISH" in lines
    assert Enum.any?(lines, &String.starts_with?(&1, "PRODID:"))
    assert Enum.count(lines, &(&1 == "BEGIN:VEVENT")) == 1
    assert "END:VCALENDAR" in lines

    host = Bonfire.Common.URIs.base_uri().host
    assert "UID:#{event.id}@#{host}" in lines
    # the same file on each fetch, so a calendar app sees no change
    assert ics == Calendar.to_ics(event)

    assert Enum.any?(lines, &String.match?(&1, ~r/^DTSTAMP:\d{8}T\d{6}Z$/))
    assert "DTSTART:20300601T160000Z" in lines
    assert "DTEND:20300601T183000Z" in lines
    assert "SUMMARY:Garden party" in lines
  end

  test "an event with no end has no DTEND", %{user: user} do
    ics = user |> event!(%{time_span: %{has_beginning: @begin}}) |> Calendar.to_ics()

    assert "DTSTART:20300601T160000Z" in lines(ics)
    refute Enum.any?(lines(ics), &String.starts_with?(&1, "DTEND"))
  end

  test "an all-day event has dates, the day after the last as its end", %{user: user} do
    ics =
      user
      |> event!(%{
        time_span: %{
          has_beginning: ~U[2030-05-31 22:00:00Z],
          has_end: ~U[2030-06-01 21:59:00Z],
          timezone: "Europe/Rome"
        }
      })
      |> Calendar.to_ics()

    assert "DTSTART;VALUE=DATE:20300601" in lines(ics)
    assert "DTEND;VALUE=DATE:20300602" in lines(ics)
  end

  test "text is plain text, with what iCalendar escapes, and a place with its coordinates and the event's URL",
       %{user: user} do
    geo =
      Bonfire.Geolocate.Simulate.fake_geolocation!(user, nil, %{
        name: "The Old Barn",
        mappable_address: "1 Mill Lane, Springfield"
      })

    event =
      event!(user, %{
        post_content: %{
          name: ~s|Let's meet, greet; #2 "now"|,
          html_body: "Line one\n\nLine two"
        },
        primary_geolocation: %{geolocation_id: geo.id}
      })

    ics = Calendar.to_ics(event)
    lines = lines(ics)

    # escaped in the file, as the format says
    assert ~S|SUMMARY:Let's meet\, greet\; #2 "now"| in lines
    # the stored point, as the place's own page shows it
    place =
      Bonfire.Geolocate.Geolocations.populate_coordinates(event.primary_geolocation.geolocation)

    assert "GEO:#{place.lat};#{place.long}" in lines
    assert "URL:#{Bonfire.Common.URIs.base_url()}/discussion/#{event.id}" in lines

    # and read back as it was typed
    parsed = parsed_event(ics)
    assert parsed.summary == ~s|Let's meet, greet; #2 "now"|
    assert parsed.description =~ ~r/Line one\s*\n+\s*Line two/
    refute parsed.description =~ "<p>"
    assert parsed.location =~ "The Old Barn"
    assert parsed.location =~ "1 Mill Lane, Springfield"
  end

  test "a list of events is one calendar with a VEVENT each", %{user: user} do
    one = event!(user)
    two = event!(user, %{post_content: %{name: "Second party"}})

    lines = lines(Calendar.to_ics([one, two]))

    assert Enum.count(lines, &(&1 == "BEGIN:VCALENDAR")) == 1
    assert Enum.count(lines, &(&1 == "BEGIN:VEVENT")) == 2
    assert "SUMMARY:Garden party" in lines
    assert "SUMMARY:Second party" in lines
  end
end
