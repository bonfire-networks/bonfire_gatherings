defmodule Bonfire.Gatherings.Web.ParticipationLinkRsvpTest do
  @moduledoc "An event with a participation link (where its organiser takes bookings) keeps the RSVP box on its page, without Going: people go on the organiser's site, and here say Interested or Not interested, which offers Hide."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  alias Bonfire.Gatherings.Events

  @link "https://tickets.example.local/nutcracker"

  setup do
    account = fake_account!()
    organiser = fake_user!(account)
    {:ok, organiser: organiser}
  end

  defp event!(user, name, extra \\ %{}) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: "public",
        membership: "open",
        event_attrs:
          Map.merge(
            %{
              post_content: %{name: name},
              time_span: %{
                has_beginning: DateTime.add(DateTime.utc_now(), 3600, :second),
                has_end: DateTime.add(DateTime.utc_now(), 7200, :second)
              }
            },
            extra
          )
      )

    event
  end

  defp with_link, do: %{extra_info: %{info: %{"external_participation_url" => @link}}}

  defp signed_in do
    account = fake_account!()
    {fake_user!(account), conn(user: fake_user!(account), account: account)}
  end

  defp open(conn, event) do
    conn
    |> visit("/discussion/#{event.id}")
    |> wait_async()
  end

  test "control: an event with no participation link still shows Going and Not going", %{
    organiser: organiser
  } do
    event = event!(organiser, "Harvest Supper")
    {_user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_going]", text: "Going")
    |> assert_has("[data-role=rsvp_interested]", text: "Interested")
    |> assert_has("[data-role=rsvp_not_going]", text: "Not going")
    |> refute_has("[data-role=event_register]")
  end

  test "an event with a participation link shows Register on their site, Interested and Not interested, and no Going",
       %{organiser: organiser} do
    event = event!(organiser, "Nutcracker Dance Workshop", with_link())
    {_user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=event_rsvp] [data-role=event_register]",
      text: "Register on their site"
    )
    |> assert_has("[data-role=event_rsvp]", text: "Places are handled on tickets.example.local")
    |> assert_has("[data-role=rsvp_interested]", text: "Interested")
    |> assert_has("[data-role=rsvp_not_going]", text: "Not interested")
    |> refute_has("[data-role=rsvp_going]")
    |> refute_has("[data-role=rsvp_count_going]")
  end

  @facebook_link "https://www.facebook.com/events/1505472744852621/"

  defp with_facebook_link,
    do: %{extra_info: %{info: %{"external_participation_url" => @facebook_link}}}

  test "a Facebook link says See more event details, and keeps the Interested buttons", %{
    organiser: organiser
  } do
    event = event!(organiser, "Nutcracker Dance Workshop", with_facebook_link())
    {_user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=event_register]", text: "See more event details")
    |> refute_has("[data-role=event_register]", text: "Register on their site")
    |> assert_has("[data-role=rsvp_interested]", text: "Interested")
  end

  test "with no page hosts configured, a Facebook link says Register on their site", %{
    organiser: organiser
  } do
    Process.put(
      [:bonfire_gatherings, Bonfire.Gatherings.Web.Preview.EventLive, :event_page_hosts],
      []
    )

    event = event!(organiser, "Nutcracker Dance Workshop", with_facebook_link())
    {_user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=event_register]", text: "Register on their site")
  end

  test "clicking Interested counts the person as interested", %{organiser: organiser} do
    event = event!(organiser, "Nutcracker Dance Workshop", with_link())
    {_user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_count_interested]", text: "0 interested")
    |> click_button("[data-role=rsvp_interested]", "Interested")
    |> assert_has("[data-role=rsvp_status][data-state=interested]")
    |> assert_has("[data-role=rsvp_count_interested]", text: "1 interested")
  end

  test "Not interested, then Hide, takes the event out of the person's events list", %{
    organiser: organiser
  } do
    event = event!(organiser, "Nutcracker Dance Workshop", with_link())
    {_user, conn} = signed_in()

    conn
    |> visit("/events")
    |> wait_async()
    |> assert_has("*", text: "Nutcracker Dance Workshop")
    |> open(event)
    |> click_button("[data-role=rsvp_not_going]", "Not interested")
    |> assert_has("[data-role=rsvp_status][data-state=not_going]", text: "You're not interested")
    |> click_button("[data-role=rsvp_hide]", "Hide")
    |> visit("/events")
    |> wait_async()
    |> refute_has("*", text: "Nutcracker Dance Workshop")
  end
end
