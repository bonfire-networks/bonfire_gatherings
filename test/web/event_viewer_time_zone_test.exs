defmodule Bonfire.Gatherings.Web.EventViewerTimeZoneTest do
  @moduledoc "An online event shows its times in the signed-in viewer's time zone (the browser's, `client_timezone`); an in-person one in its own."
  use Bonfire.Gatherings.ConnCase, async: System.get_env("TEST_UI_ASYNC") != "no"
  import PhoenixTest

  alias Bonfire.Me.Fake

  defp create!(user, name, starts, extra, zone \\ "Europe/Rome") do
    {:ok, event} =
      Bonfire.Gatherings.Events.create(
        current_user: user,
        boundary: "public",
        event_attrs:
          Map.merge(
            %{
              post_content: %{name: name},
              time_span: %{has_beginning: starts, timezone: zone}
            },
            extra
          )
      )

    event
  end

  # 16:00 UTC is 18:00 in Rome (GMT+2) and 04:00 the next day in Auckland (GMT+12); 15:00 UTC is 17:00 and 03:00
  defp setup_events do
    account = Fake.fake_account!()
    user = Fake.fake_user!(account)

    # online by its place being a link (an `online_address` alone isn't loaded on feed cards)
    link =
      Bonfire.Geolocate.Simulate.fake_geolocation!(user, nil, %{
        name: "https://meet.example.local/room"
      })

    create!(user, "Online Meetup", ~U[2030-06-01 16:00:00Z], %{
      primary_geolocation: %{geolocation_id: link.id}
    })

    geo = Bonfire.Geolocate.Simulate.fake_geolocation!(user, nil, %{name: "The Old Barn"})

    create!(user, "Barn Dance", ~U[2030-06-01 15:00:00Z], %{
      primary_geolocation: %{geolocation_id: geo.id}
    })

    {user, account}
  end

  test "a signed-in viewer sees an online event in their own zone, with its label, and an in-person event in its own" do
    {user, account} = setup_events()

    conn(user: user, account: account)
    |> Phoenix.LiveViewTest.put_connect_params(%{"timezone" => "Pacific/Auckland"})
    |> visit("/feed")
    |> wait_async()
    |> assert_has_or_open_browser("[data-id=event_preview] [data-role=event_time]",
      text: "4:00 AM"
    )
    |> assert_has("[data-id=event_preview] [data-role=event_time]", text: "GMT+12")
    # the in-person event keeps the event's own zone
    |> assert_has("[data-id=event_preview] [data-role=event_time]", text: "5:00 PM")
    |> assert_has("[data-id=event_preview] [data-role=event_time]", text: "GMT+2")
    |> refute_has("[data-id=event_preview] [data-role=event_time]", text: "6:00 PM")
    |> refute_has("[data-id=event_preview] [data-role=event_time]", text: "3:00 AM")
  end

  describe "a viewer who chose 24 hours" do
    test "sees 18:00 on an event card and on its page, not 6:00 PM" do
      account = Fake.fake_account!()
      user = Fake.fake_user!(account)

      assert {:ok, _} =
               Bonfire.Common.Settings.put([:ui, :hour_cycle], :h24,
                 current_user: user,
                 scope: :user
               )

      event = create!(user, "Evening Meetup", ~U[2030-06-01 16:00:00Z], %{})
      conn = conn(user: user, account: account)

      conn
      |> visit("/feed")
      |> wait_async()
      |> assert_has_or_open_browser("[data-id=event_preview] [data-role=event_time]",
        text: "18:00"
      )
      |> refute_has("[data-id=event_preview] [data-role=event_time]", text: "6:00 PM")

      conn
      |> visit("/discussion/#{event.id}")
      |> wait_async()
      |> assert_has_or_open_browser("[data-layout=page] [data-role=event_time]", text: "18:00")
      |> refute_has("[data-layout=page] [data-role=event_time]", text: "6:00 PM")
    end
  end

  describe "an event starting today" do
    defp today_and_tomorrow do
      account = Fake.fake_account!()
      user = Fake.fake_user!(account)
      today = Date.utc_today()

      {:ok, starts_today} = DateTime.new(today, ~T[23:59:00], "Etc/UTC")
      {:ok, starts_tomorrow} = DateTime.new(Date.add(today, 1), ~T[12:00:00], "Etc/UTC")

      today_event = create!(user, "Tonight", starts_today, %{}, "Etc/UTC")
      tomorrow_event = create!(user, "Tomorrow", starts_tomorrow, %{}, "Etc/UTC")
      {user, account, today_event, tomorrow_event}
    end

    test "shows its time and then the relative time on its own page, and only the time on its feed card" do
      {user, account, today_event, _} = today_and_tomorrow()
      conn = conn(user: user, account: account)

      conn
      |> visit("/discussion/#{today_event.id}")
      |> wait_async()
      |> assert_has_or_open_browser(
        "[data-layout=page] [data-role=event_time] [data-format=relative]"
      )

      conn
      |> visit("/feed")
      |> wait_async()
      |> assert_has_or_open_browser("[data-layout=list] [data-role=event_time]", text: "11:59 PM")
      |> refute_has("[data-layout=list] [data-role=event_time] [data-format=relative]")
    end

    test "an event tomorrow shows only its time on its own page" do
      {user, account, _, tomorrow_event} = today_and_tomorrow()

      conn(user: user, account: account)
      |> visit("/discussion/#{tomorrow_event.id}")
      |> wait_async()
      |> assert_has_or_open_browser("[data-layout=page] [data-role=event_time]", text: "12:00 PM")
      |> refute_has("[data-layout=page] [data-role=event_time] [data-format=relative]")
    end
  end

  test "a guest's page carries an online event's instant and the hook, to be shown in the browser's zone; an in-person event's doesn't" do
    {user, _account} = setup_events()
    %{edges: events} = Bonfire.Gatherings.Events.list_upcoming(current_user: user)

    ids =
      for event <- Bonfire.Common.Repo.maybe_preload(events, :post_content),
          into: %{},
          do: {event.post_content.name, event.id}

    # the server's text is in the event's own zone, as for any guest
    conn()
    |> visit("/discussion/#{ids["Online Meetup"]}")
    |> assert_has_or_open_browser(
      "[data-layout=page] time[data-format=datetime][datetime^='2030-06-01T16:00:00'][data-timezone='Europe/Rome'][phx-hook]",
      text: "6:00 PM"
    )

    conn()
    |> visit("/discussion/#{ids["Barn Dance"]}")
    |> assert_has_or_open_browser("[data-layout=page] [data-role=event_time]", text: "5:00 PM")
    |> refute_has("[data-layout=page] time[data-format=datetime]")
  end

  test "a feed card of an event with only an online address shows its Online link and the viewer's zone" do
    account = Fake.fake_account!()
    user = Fake.fake_user!(account)

    create!(user, "Address Only", ~U[2030-06-01 16:00:00Z], %{
      extra_info: %{info: %{"online_address" => "https://meet.example.local/room"}}
    })

    conn(user: user, account: account)
    |> Phoenix.LiveViewTest.put_connect_params(%{"timezone" => "Pacific/Auckland"})
    |> visit("/feed")
    |> wait_async()
    |> assert_has_or_open_browser(
      "[data-id=event_preview] a[data-role=event_online][href='https://meet.example.local/room']"
    )
    |> assert_has("[data-id=event_preview] [data-role=event_time]", text: "4:00 AM")
    |> assert_has("[data-id=event_preview] [data-role=event_time]", text: "GMT+12")
  end

  describe "an online event viewed from another zone" do
    defp online_place(user) do
      Bonfire.Geolocate.Simulate.fake_geolocation!(user, nil, %{
        name: "https://meet.example.local/room"
      })
    end

    defp create_ranged!(user, name, starts, ends) do
      geo = online_place(user)

      {:ok, event} =
        Bonfire.Gatherings.Events.create(
          current_user: user,
          boundary: "public",
          event_attrs: %{
            post_content: %{name: name},
            time_span: %{has_beginning: starts, has_end: ends, timezone: "Europe/Rome"},
            primary_geolocation: %{geolocation_id: geo.id}
          }
        )

      event
    end

    test "an all day event keeps its own day and says so, with no zone label" do
      account = Fake.fake_account!()
      user = Fake.fake_user!(account)
      # 00:00 on 1 June in Rome, which is already 10:00 that day in Auckland
      create_ranged!(user, "All Day Online", ~U[2030-05-31 22:00:00Z], ~U[2030-06-01 21:59:00Z])

      conn(user: user, account: account)
      |> Phoenix.LiveViewTest.put_connect_params(%{"timezone" => "Pacific/Auckland"})
      |> visit("/feed")
      |> wait_async()
      |> assert_has_or_open_browser("[data-id=event_preview] [data-role=event_time]",
        text: "All day"
      )
      |> assert_has("[data-id=event_preview] [data-role=event_date_chip]", text: "1")
      |> refute_has("[data-id=event_preview] [data-role=event_zone]")
    end

    test "a span ending at the end of a later day converts only the start's clock time" do
      account = Fake.fake_account!()
      user = Fake.fake_user!(account)
      # 18:00 on 1 June in Rome until the end of Monday 3 June there
      create_ranged!(user, "Mixed Online", ~U[2030-06-01 16:00:00Z], ~U[2030-06-03 21:59:00Z])

      conn(user: user, account: account)
      |> Phoenix.LiveViewTest.put_connect_params(%{"timezone" => "Pacific/Auckland"})
      |> visit("/feed")
      |> wait_async()
      |> assert_has_or_open_browser("[data-id=event_preview] [data-role=event_time]",
        text: "4:00 AM until Monday, June 3 (all day)"
      )
      |> assert_has("[data-id=event_preview] [data-role=event_zone]", text: "GMT+12")
    end
  end

  describe "an event's links are printed as posts print links" do
    @url "https://meet.example.local/room/abc-123?pwd=xyz"

    test "the online address reads Online and the short link, on its card and its page" do
      account = Fake.fake_account!()
      user = Fake.fake_user!(account)

      event =
        create!(user, "Short Link", ~U[2030-06-01 16:00:00Z], %{
          extra_info: %{info: %{"online_address" => @url}}
        })

      for path <- ["/feed", "/discussion/#{event.id}"] do
        conn(user: user, account: account)
        |> visit(path)
        |> wait_async()
        |> assert_has_or_open_browser(
          "[data-id=event_preview] a[data-role=event_online][href='#{@url}'][rel='nofollow noopener ugc']",
          text: "Online · meet.example.local/room"
        )
        |> refute_has("[data-id=event_preview] a[data-role=event_online]", text: "https://")
      end
    end

    test "a place that is a link reads as its short link" do
      account = Fake.fake_account!()
      user = Fake.fake_user!(account)

      geo = Bonfire.Geolocate.Simulate.fake_geolocation!(user, nil, %{name: @url})

      event =
        create!(user, "Short Place", ~U[2030-06-01 16:00:00Z], %{
          primary_geolocation: %{geolocation_id: geo.id}
        })

      for path <- ["/feed", "/discussion/#{event.id}"] do
        conn(user: user, account: account)
        |> visit(path)
        |> wait_async()
        |> assert_has_or_open_browser(
          "[data-id=event_preview] a[data-role=event_place][href='#{@url}'][rel='nofollow noopener ugc']",
          text: "meet.example.local/room"
        )
        |> refute_has("[data-id=event_preview] a[data-role=event_place]", text: "https://")
      end
    end
  end

  test "with no browser zone yet, an online event keeps the event's own zone" do
    {user, account} = setup_events()

    conn(user: user, account: account)
    |> visit("/feed")
    |> wait_async()
    |> assert_has_or_open_browser("[data-id=event_preview] [data-role=event_time]",
      text: "6:00 PM"
    )
    |> refute_has("[data-id=event_preview] [data-role=event_time]", text: "4:00 AM")
  end
end
