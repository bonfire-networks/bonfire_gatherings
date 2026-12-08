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

  # `membership` is who may attend (a membership slug); nil leaves the event as events were made before attendance had its own option
  defp event!(user, name \\ "Harvest Supper", membership \\ "open", boundary \\ "public") do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: boundary,
        membership: membership || false,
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
    event = event!(remote, "Far Away Fair", nil)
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
    event = event!(remote, "Far Away Fair", nil)
    {_user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-id=event_preview]", text: "Far Away Fair")
    |> refute_has("[data-role=rsvp_going]")
    |> refute_has("[data-role=rsvp_interested]")
    |> refute_has("[data-role=rsvp_not_going]")
  end

  test "an event nobody may join or ask to join (invite only) shows no block, to someone who can see it" do
    invite_only = event!(elem(signed_in(), 0), "Old Supper", nil)

    # public events carry the grant to ask, which invite only takes away
    :ok =
      Bonfire.Boundaries.Dimensions.apply_membership(invite_only, "invite_only",
        skip_boundary_check: true
      )

    {_user, conn} = signed_in()

    organiser_event = invite_only

    conn
    |> open(organiser_event)
    |> assert_has("[data-id=event_preview]", text: "Old Supper")
    |> refute_has("[data-role=event_rsvp]")
    |> refute_has("[data-role=rsvp_going]")
  end

  test "an event for local people only shows the buttons to a local viewer, and none to someone of another instance" do
    Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
    event = event!(elem(signed_in(), 0), "Neighbours' Supper", "local:members", "local")
    {_user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_going]")
    |> assert_has("[data-role=rsvp_count_going]", text: "0 going")

    # a person of another instance is shown the block only when they may join, which the boundary the page loads answers
    remote = Bonfire.Social.Fake.fake_remote_user!()
    refute Bonfire.Boundaries.can?(remote, :join, event)
  end

  describe "an event to ask to attend" do
    setup %{organiser: organiser} do
      {:ok, ask: event!(organiser, "Ask Supper", "on_request")}
    end

    test "has Ask to attend in place of Going, and Requested once asked", %{ask: ask} do
      {user, conn} = signed_in()

      conn
      |> open(ask)
      |> assert_has("[data-role=rsvp_going]", text: "Ask to attend")
      |> assert_has("[data-role=rsvp_interested]", text: "Interested")
      |> click_button("[data-role=rsvp_going]", "Ask to attend")
      |> assert_has("[data-role=rsvp_going]", text: "Requested")
      |> assert_has("[data-role=rsvp_count_going]", text: "0 going")

      assert RSVPs.requested?(user, ask)
      assert nil == RSVPs.my_answer(user, ask)

      # the state is read back when the page is opened again
      conn
      |> open(ask)
      |> assert_has("[data-role=rsvp_going]", text: "Requested")
    end

    test "interested is answered at once", %{ask: ask} do
      {user, conn} = signed_in()

      conn
      |> open(ask)
      |> click_button("[data-role=rsvp_interested]", "Interested")
      |> assert_has("[data-role=rsvp_interested][aria-pressed=true]")

      assert :interested = RSVPs.my_answer(user, ask)
    end

    test "the organiser accepts a request from the list of who answered, which makes the person going",
         %{conn: organiser_conn, ask: ask} do
      {user, conn} = signed_in()
      conn |> open(ask) |> click_button("[data-role=rsvp_going]", "Ask to attend")

      organiser_conn
      |> open(ask)
      |> assert_has("[data-role=rsvp_requests]", text: user.profile.name)
      |> click_button("[data-role=rsvp_request] button", "Approve")
      |> assert_has("[data-role=rsvp_list_going]", text: user.profile.name)
      |> refute_has("[data-role=rsvp_requests]")
      |> assert_has("[data-role=rsvp_count_going]", text: "1 going")

      assert :going = RSVPs.my_answer(user, ask)
    end

    test "the organiser declines a request from the list, and the person is left out",
         %{conn: organiser_conn, ask: ask} do
      {user, conn} = signed_in()
      conn |> open(ask) |> click_button("[data-role=rsvp_going]", "Ask to attend")

      organiser_conn
      |> open(ask)
      |> click_button("[data-role=rsvp_request] button", "Decline")
      |> assert_has("[data-role=rsvp_request]", text: "Declined")
      |> assert_has("[data-role=rsvp_request] button", text: "Approve instead")
      |> refute_has("[data-role=rsvp_list_going]")

      refute RSVPs.requested?(user, ask)
      assert nil == RSVPs.my_answer(user, ask)
    end

    test "the organiser accepts a request from their notifications", %{
      conn: organiser_conn,
      ask: ask
    } do
      {user, conn} = signed_in()
      conn |> open(ask) |> click_button("[data-role=rsvp_going]", "Ask to attend")

      organiser_conn
      |> visit("/notifications")
      |> wait_async()
      |> assert_has("[data-id=feed] article", text: user.profile.name)
      |> assert_has("[data-id=feed] article", text: "Ask Supper")
      |> click_button("[data-id=feed] article button", "Approve")
      |> assert_has("[data-id=flash_info]", text: "Request approved")

      assert :going = RSVPs.my_answer(user, ask)
    end

    test "someone else sees no requests", %{ask: ask} do
      {user, conn} = signed_in()
      conn |> open(ask) |> click_button("[data-role=rsvp_going]", "Ask to attend")
      {_other, other_conn} = signed_in()

      other_conn
      |> open(ask)
      |> refute_has("[data-role=rsvp_requests]")
      |> refute_has("[data-role=rsvp_requests]", text: user.profile.name)
    end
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
