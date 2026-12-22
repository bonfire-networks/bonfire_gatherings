defmodule Bonfire.Gatherings.Web.EventEditTest do
  @moduledoc "Editing an event through the \"Edit\" action of its \"More actions\" menu, the modal posts use: it changes the title and text, and leaves when and where the event is."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  alias Bonfire.Gatherings.Events

  @begin ~U[2030-06-01 12:00:00Z]
  @end_ ~U[2030-06-01 15:00:00Z]

  setup do
    # the geocoder answers with a point, so nothing asks the network
    :meck.new(Bonfire.Geolocate.Geocode, [:passthrough, :no_link])
    on_exit(fn -> :meck.unload(Bonfire.Geolocate.Geocode) end)

    :meck.expect(Bonfire.Geolocate.Geocode, :coordinates, fn _query ->
      {:ok, %{lat: 45.07, lon: 7.69}}
    end)

    account = fake_account!()
    organiser = fake_user!(account)

    {:ok, event} =
      Events.create(
        current_user: organiser,
        boundary: "public",
        membership: "open",
        event_attrs: %{
          post_content: %{name: "Harvest Supper", html_body: "<p>Bring a dish</p>"},
          time_span: %{has_beginning: @begin, has_end: @end_, timezone: "Europe/Paris"},
          place: %{name: "Garden Hall", mappable_address: "Via Roma 1, Torino"}
        }
      )

    {:ok, conn: conn(user: organiser, account: account), organiser: organiser, event: event}
  end

  defp open(conn, event) do
    conn
    |> visit("/discussion/#{event.id}")
    |> wait_async()
  end

  # what the event holds of when and where it is
  defp when_and_where(event) do
    event =
      Bonfire.Gatherings.Event
      |> Bonfire.Common.Repo.get!(event.id)
      |> Bonfire.Common.Repo.preload([:time_span, :primary_geolocation])

    {event.time_span.has_beginning, event.time_span.has_end,
     event.primary_geolocation.geolocation_id}
  end

  defp assert_time_and_place(session) do
    session
    |> assert_has("[data-role=event_time] time[datetime^='2030-06-01']")
    |> assert_has("[data-role=event_place]", text: "Garden Hall")
  end

  test "the organiser changes the title and text, and the time and place stay", %{
    conn: conn,
    event: event
  } do
    before = when_and_where(event)

    conn
    |> open(event)
    |> assert_has("[data-layout=page] h1", text: "Harvest Supper")
    |> assert_has("[data-layout=page]", text: "Bring a dish")
    |> assert_time_and_place()
    |> open_more_menu()
    |> click_button("[data-role=edit_post] [data-role=open_modal]", "Edit")
    |> fill_in("Title", with: "Winter Supper")
    |> fill_in("Text", with: "Bring a blanket")
    |> click_button("Done")
    |> assert_has("[role=alert]", text: "Edited")

    conn
    |> open(event)
    |> assert_has("[data-layout=page] h1", text: "Winter Supper")
    |> assert_has("[data-layout=page]", text: "Bring a blanket")
    |> refute_has("[data-layout=page]", text: "Bring a dish")
    |> assert_time_and_place()

    assert when_and_where(event) == before
  end

  test "someone else gets no \"Edit\" action", %{event: event} do
    account = fake_account!()
    other = fake_user!(account)

    conn(user: other, account: account)
    |> open(event)
    |> open_more_menu()
    # the control: the menu's rows loaded, so the absence below is the permission
    |> assert_has("[data-id=boundary_details]")
    |> refute_has("[data-role=edit_post]")
  end
end
