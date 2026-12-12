defmodule Bonfire.Gatherings.Web.CreateEventTest do
  @moduledoc "Creating an event from the composer."
  use Bonfire.Gatherings.ConnCase, async: false
  use Bonfire.Common.Utils
  import Bonfire.Common.Config, only: [repo: 0]
  import PhoenixTest

  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.LiveHandler
  alias Bonfire.Gatherings.Web.CreateEventLive

  defp allow_creating(allowed?),
    do: Process.put([:bonfire_gatherings, Bonfire.Gatherings.Events, :local_creation], allowed?)

  defp socket(user),
    do: %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, __context__: %{current_user: user}, flash: %{}}
    }

  defp params(overrides \\ %{}) do
    Map.merge(
      %{
        "post" => %{
          "post_content" => %{"name" => "Repair café", "html_body" => "Bring a broken lamp"}
        },
        "starts_at" => "2030-06-01T16:00:00.000Z",
        "ends_at" => "2030-06-01T18:00:00.000Z",
        "timezone" => "Europe/Rome",
        "place" => "Via Baltea 3, Torino",
        "to_boundaries" => ["public"]
      },
      overrides
    )
  end

  defp named(user, name) do
    %{edges: events} = Events.list_upcoming(current_user: user)

    events
    |> repo().maybe_preload([:post_content, :time_span, primary_geolocation: [:geolocation]])
    |> Enum.filter(&(e(&1, :post_content, :name, nil) == name))
  end

  setup do
    on_exit(fn ->
      Process.delete([:bonfire_gatherings, Bonfire.Gatherings.Events, :local_creation])
    end)

    %{user: fake_user!()}
  end

  test "creates the event, with its times in UTC, the browser's time zone and the place typed", %{
    user: user
  } do
    allow_creating(true)

    {:noreply, _} = LiveHandler.handle_event("create_event", params(), socket(user))

    assert [event] = named(user, "Repair café")
    assert DateTime.compare(event.time_span.has_beginning, ~U[2030-06-01 16:00:00Z]) == :eq
    assert DateTime.compare(event.time_span.has_end, ~U[2030-06-01 18:00:00Z]) == :eq
    assert event.time_span.timezone == "Europe/Rome"
    assert event.primary_geolocation.geolocation.name == "Via Baltea 3, Torino"
  end

  test "a name with an apostrophe is stored as typed and shown as typed on the event page and in the feed" do
    allow_creating(true)
    account = fake_account!()
    user = fake_user!(account)
    conn = conn(user: user, account: account)

    {:noreply, _} =
      LiveHandler.handle_event(
        "create_event",
        params(%{"post" => %{"post_content" => %{"name" => "Let's meet!"}}}),
        socket(user)
      )

    %{edges: [event]} = Events.list_upcoming(current_user: user)
    event = repo().maybe_preload(event, :post_content)

    # control: a post's title goes through the same pipeline, and is stored the same way (as HTML), then rendered as HTML
    {:ok, post} =
      Bonfire.Posts.publish(
        current_user: user,
        post_attrs: %{post_content: %{name: "Let's meet!", html_body: "hi"}},
        boundary: "public"
      )

    post = repo().maybe_preload(post, :post_content)
    assert event.post_content.name == post.post_content.name

    conn
    |> visit("/discussion/#{event.id}")
    |> wait_async()
    |> assert_has("[data-id=event_preview]", text: "Let's meet!")
    |> refute_has("[data-id=event_preview]", text: "&#39;")

    conn
    |> visit("/feed")
    |> wait_async()
    |> assert_has("[data-id=event_preview]", text: "Let's meet!")
    |> refute_has("[data-id=event_preview]", text: "&#39;")
  end

  test "a link typed as the place is kept as the online address, with no place made", %{
    user: user
  } do
    allow_creating(true)
    url = "https://meet.example.local/room"

    {:noreply, _} =
      LiveHandler.handle_event("create_event", params(%{"place" => url}), socket(user))

    assert [event] = named(user, "Repair café")
    event = repo().maybe_preload(event, :extra_info)
    assert event.extra_info.info["online_address"] == url
    assert is_nil(event.primary_geolocation)
    assert Bonfire.Gatherings.Event.maybe_virtual_event?(event)

    # control: a plain place is still a place, and no online address
    {:noreply, _} =
      LiveHandler.handle_event(
        "create_event",
        params(%{
          "place" => "Via Baltea 3, Torino",
          "post" => %{"post_content" => %{"name" => "Plain"}}
        }),
        socket(user)
      )

    assert [plain] = named(user, "Plain")
    plain = repo().maybe_preload(plain, :extra_info)
    assert plain.primary_geolocation.geolocation.name == "Via Baltea 3, Torino"
    assert is_nil(plain.extra_info)
    refute Bonfire.Gatherings.Event.maybe_virtual_event?(plain)
  end

  test "refuses no name, no start, or an end before the start, creating nothing", %{user: user} do
    allow_creating(true)

    for bad <- [
          %{"post" => %{"post_content" => %{"name" => " "}}},
          %{"starts_at" => ""},
          %{"ends_at" => "2030-06-01T15:00:00.000Z"}
        ] do
      LiveHandler.handle_event("create_event", params(bad), socket(user))
    end

    %{edges: events} = Events.list_upcoming(current_user: user)
    assert events == []
  end

  test "creates nothing where the instance has not switched creating events on, even if the handler is called",
       %{user: user} do
    allow_creating(false)

    LiveHandler.handle_event("create_event", params(), socket(user))

    assert named(user, "Repair café") == []
  end

  test "creating events is off until the instance switches it on" do
    Process.delete([:bonfire_gatherings, Bonfire.Gatherings.Events, :local_creation])

    refute Bonfire.Gatherings.Web.NewEventButtonLive.local_creation?()
    refute CreateEventLive.smart_input_tray?()
    refute CreateEventLive in Bonfire.UI.Common.SmartInput.LiveHandler.tray_types(nil)
  end

  test "the New button on /events and the composer's Event type are there only once the instance allows it" do
    account = fake_account!()
    user = fake_user!(account)
    conn = conn(user: user, account: account)

    allow_creating(false)
    refute CreateEventLive.smart_input_tray?()
    conn |> visit("/events") |> refute_has("#events_header_new")

    allow_creating(true)
    assert CreateEventLive.smart_input_tray?()

    assert CreateEventLive in Bonfire.UI.Common.SmartInput.LiveHandler.tray_types(nil)

    conn |> visit("/events") |> assert_has("#events_header_new", text: "New")
  end
end
