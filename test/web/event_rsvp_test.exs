defmodule Bonfire.Gatherings.Web.EventRsvpTest do
  @moduledoc "The going, interested and not going buttons on an event's own page (a local one, or a remote one the viewer may join), with the counts everyone sees and the names only the organiser sees."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.RSVPs

  setup do
    account = fake_account!()
    organiser = fake_user!(account)
    event = event!(organiser)

    {:ok, conn: conn(user: organiser, account: account), organiser: organiser, event: event}
  end

  defp event!(user, name \\ "Harvest Supper") do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: "public",
        event_attrs: %{
          post_content: %{name: name},
          time_span: %{
            has_beginning: DateTime.add(DateTime.utc_now(), 3600, :second),
            has_end: DateTime.add(DateTime.utc_now(), 7200, :second)
          }
        }
      )

    event
  end

  defp signed_in do
    account = fake_account!()
    user = fake_user!(account)
    {user, conn(user: user, account: account)}
  end

  defp open(conn, event) do
    conn
    |> visit("/discussion/#{event.id}")
    |> wait_async()
  end

  test "answering going, then interested, then not going shows the answer selected and the counts",
       %{event: event} do
    {user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_count_going]", text: "0 going")
    |> assert_has("[data-role=rsvp_count_interested]", text: "0 interested")
    |> click_button("[data-role=rsvp_going]", "Going")
    |> assert_has("[data-role=rsvp_going][aria-pressed=true]")
    |> assert_has("[data-role=rsvp_interested][aria-pressed=false]")
    |> assert_has("[data-role=rsvp_count_going]", text: "1 going")
    |> click_button("[data-role=rsvp_interested]", "Interested")
    |> assert_has("[data-role=rsvp_interested][aria-pressed=true]")
    |> assert_has("[data-role=rsvp_going][aria-pressed=false]")
    |> assert_has("[data-role=rsvp_count_interested]", text: "1 interested")
    |> assert_has("[data-role=rsvp_count_going]", text: "0 going")
    |> click_button("[data-role=rsvp_not_going]", "Not going")
    |> assert_has("[data-role=rsvp_not_going][aria-pressed=true]")
    |> assert_has("[data-role=rsvp_count_going]", text: "0 going")
    |> assert_has("[data-role=rsvp_count_interested]", text: "0 interested")
    |> refute_has("[data-role=rsvp_count_not_going]")

    assert :not_going = RSVPs.my_answer(user, event)
  end

  test "the answer already given is shown selected when the page is opened", %{event: event} do
    {user, conn} = signed_in()
    {:ok, _} = RSVPs.answer(user, event, :interested)

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_interested][aria-pressed=true]")
    |> assert_has("[data-role=rsvp_going][aria-pressed=false]")
    |> assert_has("[data-role=rsvp_count_interested]", text: "1 interested")
  end

  test "a remote event the viewer may join shows the buttons, and the counts of the answers known here" do
    Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
    remote = Bonfire.Social.Fake.fake_remote_user!()
    {_user, conn} = signed_in()
    event = event!(remote, "Far Away Fair")
    Bonfire.Boundaries.Controlleds.add_acls(event, :everyone_may_join, skip_boundary_check: true)

    conn
    |> open(event)
    |> assert_has("[data-id=event_preview]", text: "Far Away Fair")
    |> assert_has("[data-role=rsvp_going]")
    |> assert_has("[data-role=rsvp_interested]")
    |> assert_has("[data-role=rsvp_not_going]")
    |> assert_has("[data-role=rsvp_count_going]", text: "0 going")
    |> click_button("[data-role=rsvp_going]", "Going")
    |> assert_has("[data-role=rsvp_going][aria-pressed=true]")
    |> assert_has("[data-role=rsvp_count_going]", text: "1 going")
  end

  test "a remote event the viewer may not join (its host takes no answers over ActivityPub) shows no buttons" do
    Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
    remote = Bonfire.Social.Fake.fake_remote_user!()
    event = event!(remote, "Far Away Fair")
    {_user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-id=event_preview]", text: "Far Away Fair")
    |> refute_has("[data-role=rsvp_going]")
    |> refute_has("[data-role=rsvp_interested]")
    |> refute_has("[data-role=rsvp_not_going]")
  end

  test "a guest sees the counts, and no buttons", %{event: event} do
    {user, _conn} = signed_in()
    {:ok, _} = RSVPs.answer(user, event, :going)

    build_conn()
    |> open(event)
    |> assert_has("[data-role=rsvp_count_going]", text: "1 going")
    |> assert_has("[data-role=rsvp_count_interested]", text: "0 interested")
    |> refute_has("[data-role=rsvp_going]")
    |> refute_has("[data-role=rsvp_not_going]")
    |> refute_has("[data-role=rsvp_list]")
  end

  test "another signed-in user sees the counts, and not who answered", %{event: event} do
    {answerer, _conn} = signed_in()
    {:ok, _} = RSVPs.answer(answerer, event, :going)
    {_user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_count_going]", text: "1 going")
    |> assert_has("[data-role=rsvp_going]")
    |> refute_has("[data-role=rsvp_list]")
    |> refute_has("[data-role=rsvp_list]", text: answerer.profile.name)
  end

  test "the organiser sees who answered what", %{conn: conn, event: event} do
    {going, _conn} = signed_in()
    {interested, _conn} = signed_in()
    {:ok, _} = RSVPs.answer(going, event, :going)
    {:ok, _} = RSVPs.answer(interested, event, :interested)

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_list]", text: going.profile.name)
    |> assert_has("[data-role=rsvp_list]", text: interested.profile.name)
    |> assert_has("[data-role=rsvp_list_going]", text: going.profile.name)
    |> assert_has("[data-role=rsvp_list_interested]", text: interested.profile.name)
    |> refute_has("[data-role=rsvp_list_going]", text: interested.profile.name)
  end

  # whether a dropdown is open is client state (the `Tooltip` hook opens it on the trigger's click), so what a server-side test can check is that the answer button is the dropdown's own trigger: one click saves the answer and opens the menu, and there is no separate caret
  test "each answer button is its dropdown's trigger, and its click saves the answer",
       %{event: event} do
    {user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_going_menu] button.tooltip-button", count: 1)
    |> assert_has("[data-role=rsvp_interested_menu] button.tooltip-button", count: 1)
    |> assert_has("[data-role=rsvp_not_going_menu] button.tooltip-button", count: 1)
    |> assert_has(
      "[data-role=rsvp_going_menu] button.tooltip-button[data-role=rsvp_going][phx-click='Bonfire.Gatherings:rsvp']",
      text: "Going"
    )
    |> assert_has(
      "[data-role=rsvp_not_going_menu] button.tooltip-button[data-role=rsvp_not_going][phx-click='Bonfire.Gatherings:rsvp']",
      text: "Not going"
    )
    |> refute_has("[data-role=rsvp_caret]")
    |> click_button("[data-role=rsvp_going]", "Going")

    assert :going = RSVPs.my_answer(user, event)
  end

  test "going and interested have Boost in their dropdown, which boosts the event; not going has Hide, which hides it",
       %{event: event} do
    {user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_going_menu] [data-role=rsvp_boost]", text: "Boost")
    |> assert_has("[data-role=rsvp_interested_menu] [data-role=rsvp_boost]", text: "Boost")
    |> refute_has("[data-role=rsvp_not_going_menu] [data-role=rsvp_boost]")
    |> refute_has("[data-role=rsvp_going_menu] [data-role=rsvp_hide]")
    |> assert_has("[data-role=rsvp_not_going_menu] [data-role=rsvp_hide]", text: "Hide")
    |> click_button("[data-role=rsvp_going_menu] [data-role=rsvp_boost]", "Boost")

    assert Bonfire.Social.Boosts.boosted?(user, event)
    refute Bonfire.Boundaries.Blocks.is_blocked?(event, :hide, current_user: user)

    conn
    |> open(event)
    |> click_button("[data-role=rsvp_not_going_menu] [data-role=rsvp_hide]", "Hide")

    assert Bonfire.Boundaries.Blocks.is_blocked?(event, :hide, current_user: user)
  end
end
