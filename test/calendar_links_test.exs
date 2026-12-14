defmodule Bonfire.Gatherings.CalendarLinksTest do
  @moduledoc "The \"Add to calendar\" links of an event (`Bonfire.Gatherings.Calendar.links/1`): one per web calendar, in UTC, with the text of the event as the calendar's own query parameters."
  # `@moduletag :backend` comes with this case
  use Bonfire.Gatherings.DataCase, async: true

  import Bonfire.Me.Fake
  alias Bonfire.Gatherings.Calendar
  alias Bonfire.Gatherings.Events

  @begin ~U[2030-06-01 16:00:00Z]
  @end_ ~U[2030-06-01 18:30:00Z]

  # the event as the event page loads it
  defp event!(user, attrs) do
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

  defp query(url), do: url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
  defp base(url), do: url |> URI.parse() |> Map.put(:query, nil) |> URI.to_string()

  describe "a timed event" do
    setup do
      user = fake_user!(fake_account!())

      geo =
        Bonfire.Geolocate.Simulate.fake_geolocation!(user, nil, %{
          name: "The Old Barn",
          mappable_address: "1 Mill Lane, Springfield"
        })

      event =
        event!(user, %{
          post_content: %{name: "Garden party", html_body: "Bring snacks"},
          primary_geolocation: %{geolocation_id: geo.id}
        })

      # the event's page, which the event's cards link to
      {:ok, event: event, url: Bonfire.Common.URIs.base_url() <> "/discussion/#{event.id}"}
    end

    test "Google has the times in UTC, the name, the description then the event's URL, and the place",
         %{event: event, url: url} do
      %{google: google} = Calendar.links(event)

      assert base(google) == "https://calendar.google.com/calendar/render"
      q = query(google)
      assert q["action"] == "TEMPLATE"
      assert q["dates"] == "20300601T160000Z/20300601T183000Z"
      assert q["text"] == "Garden party"
      assert q["details"] =~ "Bring snacks"
      assert String.ends_with?(q["details"], url)
      assert q["location"] =~ "The Old Barn"
      assert q["location"] =~ "1 Mill Lane, Springfield"
    end

    test "Outlook.com and Work or school have the times in UTC, the subject, body and location",
         %{event: event, url: url} do
      links = Calendar.links(event)

      for {key, host} <- [
            outlook_com: "outlook.live.com",
            outlook_work: "outlook.cloud.microsoft"
          ] do
        link = Map.fetch!(links, key)
        assert URI.parse(link).host == host
        assert URI.parse(link).path =~ "/calendar/"
        q = query(link)
        assert q["path"] == "/calendar/action/compose"
        assert q["rru"] == "addevent"
        assert q["startdt"] == "2030-06-01T16:00:00Z"
        assert q["enddt"] == "2030-06-01T18:30:00Z"
        assert q["subject"] == "Garden party"
        assert q["body"] =~ "Bring snacks"
        assert String.ends_with?(q["body"], url)
        assert q["location"] =~ "The Old Barn"
        refute Map.has_key?(q, "allday")
      end

      assert base(links.outlook_com) == "https://outlook.live.com/calendar/deeplink/compose"
    end

    test "Yahoo has the times in UTC, the title, description and place", %{event: event} do
      %{yahoo: yahoo} = Calendar.links(event)

      assert base(yahoo) == "https://calendar.yahoo.com/"
      q = query(yahoo)
      assert q["v"] == "60"
      assert q["TITLE"] == "Garden party"

      # Yahoo reads the clock as the viewer's, so no `Z`: with no zone known, the event's (here none: UTC)
      assert q["ST"] == "20300601T160000"
      assert q["ET"] == "20300601T183000"
      assert q["DESC"] =~ "Bring snacks"
      assert q["in_loc"] =~ "The Old Barn"
    end

    test "AOL takes Yahoo's format on its own host", %{event: event} do
      %{aol: aol} = Calendar.links(event)

      assert base(aol) == "https://calendar.aol.com/"
      q = query(aol)
      assert q["v"] == "60"
      assert q["TITLE"] == "Garden party"
      assert q["ST"] == "20300601T160000"
      assert q["in_loc"] =~ "The Old Barn"
    end

    test "Proton takes the title, place and description, and no times", %{event: event} do
      %{proton: proton} = Calendar.links(event)

      assert base(proton) == "https://calendar.proton.me/"
      q = query(proton)
      assert q["action"] == "create"
      assert q["title"] == "Garden party"
      assert q["location"] =~ "The Old Barn"
      assert q["description"] =~ "Bring snacks"
      assert Map.keys(q) -- ["action", "title", "location", "description"] == []
    end
  end

  describe "Yahoo's times, which it reads as the viewer's clock" do
    setup do
      user = fake_user!(fake_account!())

      {:ok,
       event:
         event!(user, %{
           time_span: %{has_beginning: @begin, has_end: @end_, timezone: "Europe/Paris"}
         })}
    end

    test "are the event's own clock when the viewer's zone is not known", %{event: event} do
      q = query(Calendar.links(event).yahoo)
      assert q["ST"] == "20300601T180000"
      assert q["ET"] == "20300601T203000"
    end

    test "are the viewer's clock when their zone is known", %{event: event} do
      q = query(Calendar.links(event, client_timezone: "Asia/Tokyo").yahoo)
      assert q["ST"] == "20300602T010000"
      assert q["ET"] == "20300602T033000"
    end
  end

  test "several all-day days give Yahoo a start and an exclusive end, and no duration" do
    user = fake_user!(fake_account!())

    event =
      event!(user, %{
        time_span: %{
          has_beginning: ~U[2030-05-31 22:00:00Z],
          has_end: ~U[2030-06-03 21:59:00Z],
          timezone: "Europe/Rome"
        }
      })

    q = query(Calendar.links(event).yahoo)
    assert q["ST"] == "20300601"
    assert q["ET"] == "20300604"
    refute Map.has_key?(q, "DUR")
  end

  describe "the calendars come from the config's providers" do
    setup do
      user = fake_user!(fake_account!())

      Process.put(
        [:bonfire_gatherings, Bonfire.Gatherings.Calendar, :providers],
        [
          %{
            id: :google,
            name: "My Google",
            url: "https://calendar.google.com/calendar/render",
            format: :google
          },
          %{
            id: :extra,
            name: "Extra Calendar",
            url: "https://cal.example.local/new?v=1",
            format: :yahoo
          }
        ]
      )

      {:ok, event: event!(user, %{})}
    end

    test "only those get a link, one added in config in its format", %{event: event} do
      links = Calendar.links(event)

      assert Map.keys(links) |> Enum.sort() == [:extra, :google]
      assert base(links.extra) == "https://cal.example.local/new"
      q = query(links.extra)
      assert q["v"] == "1"
      assert q["TITLE"] == "Garden party"
      assert q["ST"] == "20300601T160000"
    end

    test "an item in the ICS format links to the event's ICS file", %{event: event} do
      Process.put(
        [:bonfire_gatherings, Bonfire.Gatherings.Calendar, :providers],
        Calendar.providers() ++ [%{id: :apple, name: "Apple", format: :ics}]
      )

      assert Calendar.links(event).apple == "/events/#{event.id}/calendar.ics"
    end

    test "a name is the configured one" do
      names = Calendar.providers() |> Map.new(&{&1.id, Calendar.provider_name(&1)})
      assert names == %{google: "My Google", extra: "Extra Calendar"}
    end
  end

  describe "the subscribe links of a calendar feed (Calendar.subscribe_links/3)" do
    @feed "https://bonfire.example/feed/events/feed.ics?token=t"
    @webcal "webcal://bonfire.example/feed/events/feed.ics?token=t"

    defp subscribe!, do: Calendar.subscribe_links(@feed, "Events", nil)
    defp href!(links, id), do: Enum.find_value(links, fn {p, href} -> if p.id == id, do: href end)

    test "Google has the feed as a webcal URL in `cid`" do
      google = href!(subscribe!(), :google)

      assert base(google) == "https://calendar.google.com/calendar/render"
      assert query(google)["cid"] == @webcal
    end

    test "Outlook.com and Work or school add it from the web, on their own hosts, with its URL and name" do
      links = subscribe!()

      for {id, host} <- [outlook_com: "outlook.live.com", outlook_work: "outlook.cloud.microsoft"] do
        link = href!(links, id)
        assert URI.parse(link).host == host
        assert URI.parse(link).path =~ "addfromweb"
        assert query(link)["url"] == @feed
        assert query(link)["name"] == "Events"
      end
    end

    test "Download iCal and Desktop app are the webcal URL, and the first reads \"External app\"" do
      links = subscribe!()

      assert href!(links, :ics) == @webcal
      assert href!(links, :outlook_desktop) == @webcal

      {ics, _} = Enum.find(links, fn {p, _} -> p.id == :ics end)
      assert Calendar.provider_name(ics) == "External app"
    end

    test "the calendars that cannot subscribe are left out, and Copy link is last, with the https URL" do
      links = subscribe!()
      ids = Enum.map(links, fn {p, _} -> p.id end)

      # the positive first
      assert :google in ids
      for id <- [:proton, :yahoo, :aol], do: refute(id in ids)

      assert {%{id: :copy} = copy, @feed} = List.last(links)
      assert Calendar.provider_name(copy) == "Copy link"
    end
  end

  test "a place with no address gives its name alone, and an online event its online address" do
    user = fake_user!(fake_account!())
    geo = Bonfire.Geolocate.Simulate.fake_geolocation!(user, nil, %{name: "The Old Barn"})

    assert %{google: google} =
             user |> event!(%{primary_geolocation: %{geolocation_id: geo.id}}) |> Calendar.links()

    assert query(google)["location"] =~ "The Old Barn"

    assert %{google: google} =
             user
             |> event!(%{
               extra_info: %{info: %{"online_address" => "https://meet.example.local/room"}}
             })
             |> Calendar.links()

    assert query(google)["location"] == "https://meet.example.local/room"
  end

  describe "an all-day event (Rome, 1 June)" do
    setup do
      user = fake_user!(fake_account!())

      event =
        event!(user, %{
          time_span: %{
            has_beginning: ~U[2030-05-31 22:00:00Z],
            has_end: ~U[2030-06-01 21:59:00Z],
            timezone: "Europe/Rome"
          }
        })

      {:ok, event: event}
    end

    test "Google has dates as days, the end the day after the last", %{event: event} do
      assert query(Calendar.links(event).google)["dates"] == "20300601/20300602"
    end

    test "Outlook has allday and days", %{event: event} do
      links = Calendar.links(event)

      for link <- [links.outlook_com, links.outlook_work] do
        q = query(link)
        assert q["allday"] == "true"
        assert q["startdt"] == "2030-06-01"
        assert q["enddt"] == "2030-06-02"
      end
    end

    test "Yahoo has DUR=allday and the day, no end", %{event: event} do
      q = query(Calendar.links(event).yahoo)
      assert q["DUR"] == "allday"
      assert q["ST"] == "20300601"
      refute Map.has_key?(q, "ET")
    end
  end

  test "text with &, #, quotes and a newline comes back as it was typed" do
    user = fake_user!(fake_account!())

    event =
      event!(user, %{
        post_content: %{
          name: ~s|Let's meet & greet #2 "now"|,
          html_body: "Line one\n\nLine two"
        }
      })

    links = Calendar.links(event)

    for {key, name_param, text_param} <- [
          {:google, "text", "details"},
          {:outlook_com, "subject", "body"},
          {:outlook_work, "subject", "body"},
          {:yahoo, "TITLE", "DESC"}
        ] do
      q = query(Map.fetch!(links, key))
      assert q[name_param] == ~s|Let's meet & greet #2 "now"|
      refute q[name_param] =~ "&#39;"
      assert q[text_param] =~ ~r/Line one\s*\n+\s*Line two/
    end
  end

  describe "an event with no end" do
    setup do
      user = fake_user!(fake_account!())
      {:ok, event: event!(user, %{time_span: %{has_beginning: @begin}})}
    end

    test "the links end one hour after the start", %{event: event} do
      links = Calendar.links(event)

      assert query(links.google)["dates"] == "20300601T160000Z/20300601T170000Z"
      assert query(links.outlook_com)["enddt"] == "2030-06-01T17:00:00Z"
      assert query(links.yahoo)["ET"] == "20300601T170000"
    end

    test "the length is the instance's setting", %{event: event} do
      Process.put(
        [:bonfire_gatherings, Bonfire.Gatherings.Calendar, :default_duration],
        to_timeout(minute: 90)
      )

      assert query(Calendar.links(event).google)["dates"] == "20300601T160000Z/20300601T173000Z"
    end
  end

  test "a long description is cut to the instance's length at a sentence, and the event's URL still ends it" do
    user = fake_user!(fake_account!())

    event =
      event!(user, %{
        post_content: %{
          name: "Garden party",
          html_body: "Bring a dish. Bring a chair too, and a lamp."
        }
      })

    url = Bonfire.Common.URIs.base_url() <> "/discussion/#{event.id}"

    full = query(Calendar.links(event).google)["details"]
    assert full =~ "Bring a chair"

    Process.put([:bonfire_gatherings, Bonfire.Gatherings.Calendar, :link_description_length], 20)

    details = query(Calendar.links(event).google)["details"]
    assert String.starts_with?(details, "Bring a dish.")
    refute details =~ "chair"
    assert String.ends_with?(details, url)
    # the file has no URL to fit, so it keeps the whole description
    assert Calendar.to_ics(event) =~ "chair"
  end
end
