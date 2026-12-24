defmodule Bonfire.Gatherings.Web.EventAddToCalendarTest do
  @moduledoc "The \"Add to calendar\" menu on an event's own page: the standard dropdown, its calendar links built when the page renders, for a signed-in viewer and a guest alike. It sits in the RSVP box's counts row, or beside the other buttons when there is no box."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  alias Bonfire.Gatherings.Calendar
  alias Bonfire.Gatherings.Events

  setup do
    account = fake_account!()
    organiser = fake_user!(account)
    event = event!(organiser, %{}, [])

    {:ok, loaded} = Calendar.read(event.id, current_user: organiser)

    {:ok, event: event, links: Calendar.links(loaded), account: account, organiser: organiser}
  end

  defp event!(user, info, opts) do
    {:ok, event} =
      Events.create(
        [
          current_user: user,
          boundary: "public",
          event_attrs: %{
            post_content: %{name: "Harvest Supper & Dance", html_body: "Bring a dish"},
            time_span: %{
              has_beginning: ~U[2030-09-20 18:00:00Z],
              has_end: ~U[2030-09-20 22:00:00Z]
            },
            extra_info: %{info: info}
          }
        ] ++ opts
      )

    event
  end

  # what needs no event data: the `.ics` items
  defp assert_ics_items(session, event) do
    ics = "/events/#{event.id}/calendar.ics"

    session
    |> assert_has("[data-role=add_to_calendar]", text: "Add to calendar")
    |> assert_has("[data-role=add_to_calendar] a[data-role=add_ics][href=\"#{ics}\"]",
      text: "Download iCal"
    )
    |> assert_has(
      "[data-role=add_to_calendar] a[data-role=add_outlook_desktop][href=\"#{ics}\"]",
      text: "Desktop app"
    )
  end

  defp assert_calendar_items(session, hrefs) do
    session
    |> assert_has("[data-role=add_to_calendar]", text: "Outlook")
    |> assert_has("[data-role=add_to_calendar] a[data-role=add_google][href=\"#{hrefs.google}\"]",
      text: "Google"
    )
    |> assert_has("[data-role=add_to_calendar] a[data-role=add_yahoo][href=\"#{hrefs.yahoo}\"]",
      text: "Yahoo"
    )
    |> assert_has("[data-role=add_to_calendar] a[data-role=add_aol][href=\"#{hrefs.aol}\"]",
      text: "AOL"
    )
    |> assert_has(
      "[data-role=add_to_calendar] a[data-role=add_proton][href=\"#{hrefs.proton}\"]",
      text: "Proton"
    )
    |> assert_has(
      "[data-role=add_to_calendar] a[data-role=add_outlook_com][href=\"#{hrefs.outlook_com}\"]",
      text: "Outlook.com"
    )
    |> assert_has(
      "[data-role=add_to_calendar] a[data-role=add_outlook_work][href=\"#{hrefs.outlook_work}\"]",
      text: "Work or school"
    )
  end

  test "a signed-in organiser's menu is in the RSVP box with every calendar's link, with no click",
       %{event: event, links: links, account: account, organiser: organiser} do
    conn(user: organiser, account: account)
    |> visit("/discussion/#{event.id}")
    |> wait_async()
    |> assert_has("[data-role=event_rsvp] [data-role=add_to_calendar]")
    |> assert_has("[data-role=add_to_calendar]", count: 1)
    |> assert_calendar_items(links)
    |> assert_ics_items(event)
  end

  test "a guest's menu has each calendar's own link, and no redirect route", %{
    event: event,
    links: links
  } do
    html = conn() |> get("/discussion/#{event.id}") |> html_response(200)
    doc = Floki.parse_document!(html)

    assert Floki.find(doc, "[data-role=add_to_calendar]") != []

    assert doc
           |> Floki.find("[data-role=add_to_calendar] a[data-role=add_google]")
           |> Floki.attribute("href") ==
             [links.google]

    refute html =~ "/add_to_calendar/"
    assert html =~ ~s|href="/events/#{event.id}/calendar.ics"|
  end

  test "an event that takes registrations on another site has that button and the RSVP box, which holds the one calendar menu",
       %{account: account, organiser: organiser} do
    event =
      event!(
        organiser,
        %{"external_participation_url" => "https://tickets.example.local/e/1"},
        []
      )

    conn(user: organiser, account: account)
    |> visit("/discussion/#{event.id}")
    |> wait_async()
    |> assert_has("a[data-role=event_register]")
    |> assert_has("[data-role=event_rsvp]")
    |> assert_has("[data-role=add_to_calendar]", count: 1)
    |> assert_has("[data-role=add_to_calendar] a[data-role=add_google]")
  end

  test "a viewer who may not answer (invite only) still has the menu, in the box that says so", %{
    organiser: organiser
  } do
    event = event!(organiser, %{}, membership: "invite_only")

    other_account = fake_account!()
    other = fake_user!(other_account)

    conn(user: other, account: other_account)
    |> visit("/discussion/#{event.id}")
    |> wait_async()
    |> assert_has("[data-id=event_preview]", text: "Harvest Supper")
    |> assert_has("[data-role=event_rsvp]", text: "Invite only")
    |> assert_has("[data-role=add_to_calendar]", count: 1)
    |> assert_has("[data-role=add_to_calendar] a[data-role=add_google]")
  end

  test "a calendar added in the config has an item in the menu, with its own link", %{
    event: event
  } do
    Process.put(
      [:bonfire_gatherings, Bonfire.Gatherings.Calendar, :providers],
      Calendar.providers() ++
        [
          %{
            id: :extra,
            name: "Extra Calendar",
            url: "https://cal.example.local/new",
            format: :yahoo
          }
        ]
    )

    html = conn() |> get("/discussion/#{event.id}") |> html_response(200)

    assert html =~ ~s|data-role="add_extra"|
    assert html =~ ~s|href="https://cal.example.local/new?|
    assert html =~ "Extra Calendar"
  end

  test "items the config gives a group share a submenu of that name, where its first item is", %{
    event: event
  } do
    Process.put(
      [:bonfire_gatherings, Bonfire.Gatherings.Calendar, :providers],
      [
        %{
          id: :google,
          name: "Google",
          url: "https://calendar.google.com/calendar/render",
          format: :google,
          group: "Big"
        },
        %{id: :ics, name: "Download iCal", format: :ics},
        %{
          id: :yahoo,
          name: "Yahoo",
          url: "https://calendar.yahoo.com/?v=60",
          format: :yahoo,
          group: "Big"
        }
      ]
    )

    doc =
      conn() |> get("/discussion/#{event.id}") |> html_response(200) |> Floki.parse_document!()

    assert doc
           |> Floki.find("[data-role=add_to_calendar] [data-role=add_group] summary")
           |> Floki.text() =~ "Big"

    assert doc
           |> Floki.find("[data-role=add_to_calendar] [data-role=add_group] a")
           |> Floki.attribute("data-role") == ["add_google", "add_yahoo"]

    assert doc
           |> Floki.find("[data-role=add_to_calendar] a")
           |> Floki.attribute("data-role") == ["add_google", "add_yahoo", "add_ics"]
  end

  test "a post's page has no such menu" do
    account = fake_account!()
    user = fake_user!(account)

    {:ok, post} =
      Bonfire.Posts.publish(
        current_user: user,
        post_attrs: %{post_content: %{html_body: "Just a post"}},
        boundary: "public"
      )

    conn(user: user, account: account)
    |> visit("/post/#{post.id}")
    |> wait_async()
    |> assert_has("article", text: "Just a post")
    |> refute_has("[data-role=add_to_calendar]")
  end
end
