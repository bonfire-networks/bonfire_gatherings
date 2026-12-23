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
    event = ingest!("invite")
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

  describe "an event hosted elsewhere that people ask to attend" do
    @organiser "https://mocked.local/users/karen"

    setup do
      {:ok, remote_event: ingest!("restricted")}
    end

    # the event as its host sends it, so its boundary is what ingest gives it, and it has the ActivityPub object our `Join` names
    defp ingest!(join_mode) do
      Process.put(:federating, true)

      Tesla.Mock.mock_global(fn
        %{method: :get, url: @organiser} ->
          Tesla.Mock.json(Bonfire.Federate.ActivityPub.Simulate.actor_json(@organiser))

        env ->
          ActivityPub.Test.HttpRequestMock.request(env)
      end)

      {:ok, data} =
        ActivityPub.Federator.Transformer.handle_incoming(%{
          "@context" => "https://www.w3.org/ns/activitystreams",
          "type" => "Event",
          "id" => "https://events.local/events/#{Needle.UID.generate()}",
          "attributedTo" => @organiser,
          "name" => "Far Away Fair",
          "startTime" =>
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601(),
          "endTime" => DateTime.utc_now() |> DateTime.add(7200, :second) |> DateTime.to_iso8601(),
          "joinMode" => join_mode,
          "to" => ["https://www.w3.org/ns/activitystreams#Public"]
        })

      {:ok, event} = Bonfire.Federate.ActivityPub.Incoming.receive_activity(data)

      event
    end

    # what the organiser's instance sends back, naming the `Join` we sent
    defp organiser_answers(type, user) do
      {:ok, actor} = ActivityPub.Actor.get_cached(pointer: user)

      join =
        Bonfire.Common.Repo.all(ActivityPub.Object)
        |> Enum.find(&(&1.data["type"] == "Join" and &1.data["actor"] == actor.ap_id))

      assert {:ok, _} =
               ActivityPub.Federator.Transformer.handle_incoming(%{
                 "@context" => "https://www.w3.org/ns/activitystreams",
                 "type" => type,
                 "id" => "#{@organiser}/#{String.downcase(type)}/#{Needle.UID.generate()}",
                 "actor" => @organiser,
                 "object" => join.data["id"],
                 "to" => [actor.ap_id]
               })
    end

    test "Ask to attend becomes Requested, and Going once the organiser accepts",
         %{remote_event: event} do
      {user, conn} = signed_in()

      session =
        conn
        |> open(event)
        |> assert_has("[data-role=rsvp_going]", text: "Ask to attend")
        |> click_button("[data-role=rsvp_going]", "Ask to attend")
        |> assert_has("[data-role=rsvp_going]", text: "Requested")
        |> assert_has("[data-role=rsvp_count_going]", text: "0 going")

      organiser_answers("Accept", user)

      # the open page hears of the answer
      session
      |> wait_async()
      |> assert_has("[data-role=rsvp_going][aria-pressed=true]", text: "Going", timeout: 2000)
      |> assert_has("[data-role=rsvp_count_going]", text: "1 going")
      |> refute_has("[data-role=rsvp_going]", text: "Requested")

      conn
      |> open(event)
      |> assert_has("[data-role=rsvp_going][aria-pressed=true]", text: "Going")
      |> refute_has("[data-role=rsvp_going]", text: "Ask to attend")
    end

    test "Ask to attend comes back when the organiser rejects", %{remote_event: event} do
      {user, conn} = signed_in()

      session =
        conn
        |> open(event)
        |> click_button("[data-role=rsvp_going]", "Ask to attend")

      organiser_answers("Reject", user)

      session
      |> wait_async()
      |> assert_has("[data-role=rsvp_going][aria-pressed=false]",
        text: "Ask to attend",
        timeout: 2000
      )
    end

    test "clicking Requested again takes the request back", %{remote_event: event} do
      {user, conn} = signed_in()

      conn
      |> open(event)
      |> click_button("[data-role=rsvp_going]", "Ask to attend")
      |> click_button("[data-role=rsvp_going]", "Requested")
      |> assert_has("[data-role=rsvp_going]", text: "Ask to attend")

      refute RSVPs.requested?(user, event)
      assert nil == RSVPs.my_answer(user, event)
    end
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

    test "interested after asking to attend takes the request back, and the button says so", %{
      ask: ask
    } do
      {user, conn} = signed_in()

      conn
      |> open(ask)
      |> click_button("[data-role=rsvp_going]", "Ask to attend")
      |> assert_has("[data-role=rsvp_going]", text: "Requested")
      |> click_button("[data-role=rsvp_interested]", "Interested")
      |> assert_has("[data-role=rsvp_interested][aria-pressed=true]")
      |> assert_has("[data-role=rsvp_going]", text: "Ask to attend")
      |> refute_has("[data-role=rsvp_going]", text: "Requested")

      refute RSVPs.requested?(user, ask)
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

  test "a guest sees the counts, and no answer buttons", %{event: event} do
    {user, _conn} = signed_in()
    {:ok, _} = RSVPs.answer(user, event, :going)

    build_conn()
    |> open(event)
    |> assert_has("[data-role=rsvp_count_going]", text: "1 going")
    |> assert_has("[data-role=rsvp_count_interested]", text: "0 interested")
    |> refute_has("button[data-role=rsvp_going]")
    |> refute_has("button[data-role=rsvp_not_going]")
    |> refute_has("[data-role=rsvp_list]")
  end

  test "a guest sees the buttons, each linking to the remote interaction page for the event",
       %{event: event} do
    session = open(build_conn(), event)

    for role <- ["rsvp_going", "rsvp_interested", "rsvp_not_going"] do
      assert_has(session, "a[data-role=#{role}][href^='/remote_interaction?type=join']")
      assert_has(session, "a[data-role=#{role}][href*='id=#{event.id}']")
    end

    refute_has(session, "button[data-role=rsvp_going]")
  end

  test "a guest sees the three remote interaction links on an event to ask to attend",
       %{organiser: organiser} do
    ask = event!(organiser, "Ask Supper", "on_request")
    session = open(build_conn(), ask)

    for role <- ["rsvp_going", "rsvp_interested", "rsvp_not_going"] do
      assert_has(session, "a[data-role=#{role}][href^='/remote_interaction?type=join']")
      assert_has(session, "a[data-role=#{role}][href*='id=#{ask.id}']")
    end
  end

  for membership <- ["invite_only", "local:members"] do
    test "a guest sees no answer buttons on a #{membership} event", %{organiser: organiser} do
      closed = event!(organiser, "Closed Supper", nil)

      # public events carry the grant to ask, which a membership applied over them replaces
      :ok =
        Bonfire.Boundaries.Dimensions.apply_membership(closed, unquote(membership),
          skip_boundary_check: true
        )

      build_conn()
      |> open(closed)
      |> refute_has("a[data-role=rsvp_going]")
      |> refute_has("a[data-role=rsvp_interested]")
      |> refute_has("a[data-role=rsvp_not_going]")
    end
  end

  describe "a public event created with a membership, as the composer creates it" do
    test "on request reads as on request, and shows a non-member the ask button and a guest the links",
         %{organiser: organiser} do
      ask = event!(organiser, "Ask Supper", "on_request")
      assert Bonfire.Boundaries.Presets.membership_slug(ask) == "on_request"

      {_user, conn} = signed_in()

      conn
      |> open(ask)
      |> assert_has("[data-role=rsvp_going]", text: "Ask to attend")

      build_conn()
      |> open(ask)
      |> assert_has("a[data-role=rsvp_going][href^='/remote_interaction?type=join']")
    end

    test "invite only reads as invite only", %{organiser: organiser} do
      invite_only = event!(organiser, "Guest List Supper", "invite_only")

      assert Bonfire.Boundaries.Presets.membership_slug(invite_only) == "invite_only"
    end

    test "invite only shows a signed-in non-member no ask to attend and no join button",
         %{organiser: organiser} do
      invite_only = event!(organiser, "Guest List Supper", "invite_only")
      {_user, conn} = signed_in()

      conn
      |> open(invite_only)
      |> assert_has("[data-id=event_preview]", text: "Guest List Supper")
      |> refute_has("[data-role=rsvp_going]", text: "Ask to attend")
      |> refute_has("[data-role=rsvp_going]")
      |> refute_has("[data-role=event_rsvp]")
    end

    test "invite only shows a guest no remote interaction links", %{organiser: organiser} do
      invite_only = event!(organiser, "Guest List Supper", "invite_only")

      build_conn()
      |> open(invite_only)
      |> assert_has("[data-id=event_preview]", text: "Guest List Supper")
      |> refute_has("a[data-role=rsvp_going]")
      |> refute_has("a[data-role=rsvp_interested]")
      |> refute_has("a[data-role=rsvp_not_going]")
    end
  end

  # the four ways to take part, each on a public event: open and on request are made as the composer makes them, the others by applying the membership after, as an invite only event is made above
  defp events_by_membership!(organiser) do
    closed = fn name, membership ->
      event = event!(organiser, name, nil)

      :ok =
        Bonfire.Boundaries.Dimensions.apply_membership(event, membership,
          skip_boundary_check: true
        )

      event
    end

    %{
      "open" => event!(organiser, "Open Supper", "open"),
      "on_request" => event!(organiser, "Request Supper", "on_request"),
      "local:members" => closed.("Locals Supper", "local:members"),
      "invite_only" => closed.("Invited Supper", "invite_only")
    }
  end

  describe "the membership read from a set of ACL ids" do
    test "gives the slug the event's own ACLs give, for each way to take part", %{
      organiser: organiser
    } do
      for {slug, event} <- events_by_membership!(organiser) do
        acl_ids =
          Bonfire.Boundaries.Controlleds.list_acl_ids_on_objects([event]) |> Map.get(event.id)

        assert Bonfire.Boundaries.Presets.membership_slug(event) == slug,
               "control: #{slug} event reads as #{slug}"

        assert Bonfire.Boundaries.Presets.membership_slug_from_acl_ids(acl_ids) == slug
      end
    end
  end

  describe "the cards of several events, as a feed loads their boundaries" do
    # the SQL of every query run while `fun` runs, in any process (this file is not async)
    defp sql_run(fun) do
      table = :ets.new(:sql_run, [:public, :bag])
      handler_id = "sql-run-#{inspect(self())}"
      repo_event = Bonfire.Common.Config.repo().config()[:telemetry_prefix] ++ [:query]

      :telemetry.attach(
        handler_id,
        repo_event,
        fn _event, _measurements, meta, _config ->
          if is_binary(meta[:query]), do: :ets.insert(table, {:sql, meta[:query]})
        end,
        nil
      )

      try do
        result = fun.()
        {result, :ets.lookup(table, :sql) |> MapSet.new(&elem(&1, 1))}
      after
        :telemetry.detach(handler_id)
      end
    end

    # the cards the way a feed hands them to `preload_boundaries/2`
    defp cards(events, viewer) do
      events
      |> Enum.map(&{%{object: &1}, %Phoenix.LiveView.Socket{}})
      |> Bonfire.Boundaries.LiveHandler.preload_boundaries(current_user: viewer)
    end

    defp assert_cards_carry_membership(events, viewer) do
      {loaded, queries} =
        Bonfire.Common.Testing.count_queries(fn -> cards(Map.values(events), viewer) end)

      for {assigns, _socket} <- loaded do
        slug =
          Enum.find_value(events, fn {slug, event} -> event.id == assigns.object.id && slug end)

        assert Bonfire.Boundaries.Presets.membership_slug_from_acl_ids(
                 assigns.object_boundary.membership_acl_ids
               ) == slug
      end

      {_, queries_for_one} =
        Bonfire.Common.Testing.count_queries(fn -> cards([events["open"]], viewer) end)

      assert queries == queries_for_one, "one query for the cards, however many events"
    end

    test "a guest's event cards each carry the membership of their event, in the queries one card takes",
         %{organiser: organiser} do
      assert_cards_carry_membership(events_by_membership!(organiser), nil)
    end

    test "a signed-in viewer's event cards carry it too", %{organiser: organiser} do
      assert_cards_carry_membership(events_by_membership!(organiser), elem(signed_in(), 0))
    end

    test "a card for something that is not an event has no membership in its boundary", %{
      organiser: organiser
    } do
      {:ok, post} =
        Bonfire.Posts.publish(
          current_user: organiser,
          post_attrs: %{post_content: %{html_body: "not an event"}},
          boundary: "public"
        )

      [{assigns, _}] = cards([post], nil)

      refute Map.has_key?(assigns.object_boundary, :membership_acl_ids)
    end

    test "a guest on an event's page is shown the links of an open event with no query for its ACLs",
         %{organiser: organiser} do
      events = events_by_membership!(organiser)

      # the queries of the per-event lookup, both ways it can be asked
      {_, lookup} =
        sql_run(fn ->
          Bonfire.Boundaries.Presets.membership_slug(%Bonfire.Gatherings.Event{
            id: events["open"].id
          })

          Bonfire.Boundaries.Presets.membership_slug(%{id: events["open"].id})
        end)

      assert MapSet.size(lookup) > 0, "control: the lookup is seen"

      {session, page} = sql_run(fn -> open(build_conn(), events["open"]) end)

      assert_has(session, "a[data-role=rsvp_going][href*='id=#{events["open"].id}']")
      assert MapSet.disjoint?(lookup, page)
    end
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

  test "Boost in the dropdown shows the boosted state afterwards, as the activity's boost button does, and boosting again is not offered",
       %{event: event} do
    {user, conn} = signed_in()

    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_going_menu] [data-role=rsvp_boost][data-boosted=false]")
    |> click_button("[data-role=rsvp_going_menu] [data-role=rsvp_boost]", "Boost")
    |> assert_has("[data-role=rsvp_going_menu] [data-role=rsvp_boost][data-boosted=true]",
      text: "Boosted"
    )
    |> assert_has("[data-role=rsvp_interested_menu] [data-role=rsvp_boost][data-boosted=true]",
      text: "Boosted"
    )
    |> refute_has("[role=alert]", text: "already boosted")

    assert Bonfire.Social.Boosts.boosted?(user, event)

    # a page opened after boosting starts in the boosted state
    conn
    |> open(event)
    |> assert_has("[data-role=rsvp_going_menu] [data-role=rsvp_boost][data-boosted=true]",
      text: "Boosted"
    )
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

  describe "an event that has ended" do
    # moves the event into the past, as waiting would
    defp ended(event) do
      import Ecto.Query

      from(t in Bonfire.Data.Time.TimeSpan, where: t.id == ^event.id)
      |> Bonfire.Common.Repo.update_all(
        set: [
          has_beginning: DateTime.add(DateTime.utc_now(), -7200, :second),
          has_end: DateTime.add(DateTime.utc_now(), -3600, :second)
        ]
      )

      event
    end

    defp refute_answer_buttons(session) do
      session
      |> refute_has("[data-role=rsvp_going]")
      |> refute_has("[data-role=rsvp_interested]")
      |> refute_has("[data-role=rsvp_not_going]")
    end

    for {answer, text} <- [
          going: "You said you were going",
          interested: "You were interested",
          not_going: "You couldn't go"
        ] do
      test "shows no buttons, and that the viewer answered #{answer}", %{event: event} do
        {user, conn} = signed_in()
        assert {:ok, _} = RSVPs.answer(user, event, unquote(answer))
        ended(event)

        conn
        |> open(event)
        |> assert_has("[data-role=rsvp_past_answer]", text: unquote(text))
        |> assert_has("[data-role=rsvp_count_interested]")
        |> refute_answer_buttons()
      end
    end

    test "shows no buttons and no answer to someone who gave none", %{event: event} do
      {_user, conn} = signed_in()
      ended(event)

      conn
      |> open(event)
      |> assert_has("[data-role=rsvp_count_interested]")
      |> refute_has("[data-role=rsvp_past_answer]")
      |> refute_answer_buttons()
    end

    test "shows a guest no buttons", %{event: event} do
      ended(event)

      build_conn()
      |> open(event)
      |> assert_has("[data-role=rsvp_count_interested]")
      |> refute_answer_buttons()
    end

    test "while one still ahead shows the buttons", %{event: event} do
      {_user, conn} = signed_in()

      conn
      |> open(event)
      |> assert_has("[data-role=rsvp_going]", text: "Going")
      |> refute_has("[data-role=rsvp_past_answer]")
    end

    test "shows no invite menu", %{event: event} do
      {_user, conn} = signed_in()

      # control: one still ahead shows it, in the boost menu and beside the calendar
      conn
      |> open(event)
      |> assert_has("[data-role=invite_action][data-in=boost_menu]")
      |> assert_has("[data-role=invite_action][data-in=rsvp_row]")

      ended(event)

      conn
      |> open(event)
      |> assert_has("[data-role=rsvp_count_interested]")
      |> refute_has("[data-role=invite_action]")
    end

    test "answering from a page opened before the end says so, with no error logged", %{
      event: event
    } do
      {user, conn} = signed_in()

      session = open(conn, event)
      ended(event)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          session
          |> click_button("[data-role=rsvp_going]", "Going")
          |> assert_has("[role=alert]", text: "This event has ended")
        end)

      refute log =~ "Could not save the answer"
      refute log =~ "[error]"
      assert nil == RSVPs.my_answer(user, event)
    end
  end
end
