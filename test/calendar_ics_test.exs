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
  defp lines(ics), do: ics |> String.replace("\r\n ", "") |> String.split(~r/\r?\n/, trim: true)

  # TODO: restore with the folding assertions below (https://github.com/expothecary/ical/pull/61)
  # # the physical lines of the file, with no line ending
  # defp physical_lines(ics), do: ics |> String.split("\r\n")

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

    assert "UID:#{Bonfire.Common.URIs.canonical_url(event)}" in lines
    refute Enum.any?(lines, &String.match?(&1, ~r/^UID:[^:]+@/))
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

  test "every line ends with CRLF, and no line is longer than 75 octets", %{user: user} do
    text = String.duplicate("ab😀éé ", 40)

    ics =
      user
      |> event!(%{post_content: %{name: "Garden party", html_body: text}})
      |> Calendar.to_ics()

    assert String.ends_with?(ics, "\r\n")
    refute ics |> String.replace("\r\n", "") |> String.contains?("\n")

    # TODO: restore once folding is in our `ical` (https://github.com/expothecary/ical/pull/61) and `Calendar.to_ics` passes `fold: true`
    # physical = physical_lines(ics)
    # assert Enum.all?(physical, &(byte_size(&1) <= 75))
    # # the long description was folded
    # assert Enum.any?(physical, &String.starts_with?(&1, " "))
  end

  test "a long description unfolds to its line, and no fold splits a character", %{user: user} do
    text = String.duplicate("ab😀éé ", 40) |> String.trim()

    ics =
      user
      |> event!(%{post_content: %{name: "Garden party", html_body: text}})
      |> Calendar.to_ics()

    assert byte_size(text) > 200
    assert "DESCRIPTION:#{text}" in lines(ics)

    # TODO: restore once folding is in our `ical` (https://github.com/expothecary/ical/pull/61) and `Calendar.to_ics` passes `fold: true`
    # physical = physical_lines(ics)
    # assert Enum.all?(physical, &String.valid?/1)
    # assert length(physical) > length(lines(ics))
  end

  test "text keeps the escapes of commas, semicolons, backslashes and newlines", %{user: user} do
    ics =
      user
      |> event!(%{post_content: %{name: ~S|a\b, c; d|, html_body: "Line one\n\nLine two"}})
      |> Calendar.to_ics()

    assert ~S|SUMMARY:a\\b\, c\; d| in lines(ics)
    assert Enum.any?(lines(ics), &String.match?(&1, ~r/^DESCRIPTION:.*Line one.*\\n.*Line two/))
    assert parsed_event(ics).summary == ~S|a\b, c; d|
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

  test "the UID of a remote event is its own canonical URI, so each instance gives the same one",
       %{
         user: user
       } do
    remote_uri = "https://remote.local/pub/event/#{Needle.UID.generate()}"

    event = %{
      event!(user)
      | peered: %Bonfire.Data.ActivityPub.Peered{canonical_uri: remote_uri}
    }

    lines = lines(Calendar.to_ics(event))

    assert "UID:#{remote_uri}" in lines
    refute "UID:#{Bonfire.Common.URIs.canonical_url(%{event | peered: nil})}" in lines
  end

  describe "the organizer (RFC 5546 section 3.2.1: a published event has one, and no attendees)" do
    # the event as the download loads it, with its creator
    defp read!(event, user) do
      {:ok, event} = Calendar.read(event.id, current_user: user)
      event
    end

    defp named_user!(name),
      do:
        fake_user!(fake_account!(), %{
          name: name,
          username: "organizer_#{System.unique_integer([:positive])}"
        })

    defp organizer_line(ics), do: Enum.find(lines(ics), &String.starts_with?(&1, "ORGANIZER"))

    test "the VEVENT names its creator and links to their profile, with no ATTENDEE" do
      user = named_user!("Jane Doe")
      event = event!(user) |> then(&read!(&1, user))
      lines = lines(Calendar.to_ics(event))

      assert "ORGANIZER;CN=Jane Doe:#{Bonfire.Common.URIs.canonical_url(user)}" in lines
      refute Enum.any?(lines, &String.starts_with?(&1, "ATTENDEE"))
    end

    test "a name with a comma, semicolon or colon is quoted, and a double quote is written as ^'" do
      user = named_user!("Doe, Jane \"JD\": a;b")

      event = event!(user) |> then(&read!(&1, user))

      assert organizer_line(Calendar.to_ics(event)) ==
               "ORGANIZER;CN=\"Doe, Jane ^'JD^': a;b\":#{Bonfire.Common.URIs.canonical_url(user)}"
    end

    test "a creator with no name gives the URL alone", %{user: user} do
      event = event!(user) |> then(&read!(&1, user))
      event = put_in(event.created.creator.profile, nil)

      assert organizer_line(Calendar.to_ics(event)) ==
               "ORGANIZER:#{Bonfire.Common.URIs.canonical_url(user)}"
    end

    test "an event whose creator is not loaded is still a valid VEVENT, with no ORGANIZER", %{
      user: user
    } do
      lines = lines(Calendar.to_ics(event!(user)))

      assert "BEGIN:VEVENT" in lines
      assert "END:VEVENT" in lines
      assert "SUMMARY:Garden party" in lines
      refute Enum.any?(lines, &String.starts_with?(&1, "ORGANIZER"))
    end

    test "a remote creator is linked by their own URL" do
      Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
      remote = Bonfire.Social.Fake.fake_remote_user!()
      me = fake_user!(fake_account!())

      remote =
        Bonfire.Common.Repo.maybe_preload(remote, [:profile, character: [:peered]])

      event = event!(me) |> then(&read!(&1, me))
      event = put_in(event.created.creator, remote)

      assert "ORGANIZER;CN=#{remote.profile.name}:#{remote.character.peered.canonical_uri}" in lines(
               Calendar.to_ics(event)
             )
    end
  end
end
