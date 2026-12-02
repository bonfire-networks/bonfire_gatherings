defmodule Bonfire.Gatherings.Web.RsvpNotificationsTest do
  @moduledoc "What the organiser's notifications page says about an answer to their event."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  alias Bonfire.Gatherings.RSVPs
  alias Bonfire.Gatherings.Events

  setup do
    account = fake_account!()
    organiser = fake_user!(account)

    {:ok, event} =
      Events.create(
        current_user: organiser,
        boundary: "public",
        membership: "open",
        event_attrs: %{
          post_content: %{name: "Harvest Supper"},
          time_span: %{
            has_beginning: DateTime.add(DateTime.utc_now(), 3600, :second),
            has_end: DateTime.add(DateTime.utc_now(), 7200, :second)
          }
        }
      )

    {:ok, conn: conn(user: organiser, account: account), event: event}
  end

  for {answer, wording} <- [
        going: "is going to",
        interested: "is interested in",
        not_going: "can't go to"
      ] do
    test "the organiser's notifications say who #{answer} to the event: #{wording}", %{
      conn: conn,
      event: event
    } do
      person = fake_user!(fake_account!())
      assert {:ok, _} = RSVPs.answer(person, event, unquote(answer))

      conn
      |> visit("/notifications")
      |> wait_async()
      |> assert_has("[data-id=feed] article", text: person.profile.name)
      |> assert_has("[data-id=feed] article", text: unquote(wording))
      |> assert_has("[data-id=feed] article", text: "Harvest Supper")
    end
  end

  test "the invitee's notifications say who invited them to the event", %{
    conn: _organiser_conn,
    event: event
  } do
    inviter = fake_user!(fake_account!())
    account = fake_account!()
    invitee = fake_user!(account)
    assert {:ok, _} = RSVPs.invite(inviter, invitee, event)

    conn(user: invitee, account: account)
    |> visit("/notifications")
    |> wait_async()
    |> assert_has("[data-id=feed] article", text: inviter.profile.name)
    |> assert_has("[data-id=feed] article", text: "invited you to")
    |> assert_has("[data-id=feed] article", text: "Harvest Supper")
  end

  test "control: without the declared mapping from the answer's edge to its wording, the page does not say it",
       %{
         conn: conn,
         event: event
       } do
    person = fake_user!(fake_account!())
    assert {:ok, _} = RSVPs.answer(person, event, :going)

    Process.put([:bonfire_social, Bonfire.Social.Activities, :edge_experiences], %{})

    conn
    |> visit("/notifications")
    |> wait_async()
    |> assert_has("[data-id=feed] article", text: "Harvest Supper")
    |> refute_has("[data-id=feed] article", text: person.profile.name)
    |> refute_has("[data-id=feed] article", text: "is going to")
  end
end
