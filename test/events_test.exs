defmodule Bonfire.Gatherings.EventsTest do
  @moduledoc "Creating, reading and listing events through the `Bonfire.Gatherings.Events` context."
  use Bonfire.Gatherings.DataCase, async: true

  import Bonfire.Me.Fake
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.RSVPs

  @begin ~U[2030-06-01 18:00:00.000000Z]
  @end_ ~U[2030-06-01 23:00:00.000000Z]

  defp event_attrs(extra \\ %{}) do
    Map.merge(
      %{
        post_content: %{name: "Garden party", summary: "Bring snacks"},
        time_span: %{has_beginning: @begin, has_end: @end_}
      },
      extra
    )
  end

  defp create!(user, attrs \\ event_attrs(), boundary \\ "public") do
    assert {:ok, event} =
             Events.create(current_user: user, event_attrs: attrs, boundary: boundary)

    event
  end

  test "an event is created with its name, dates and creator" do
    user = fake_user!()
    event = create!(user)

    assert %{
             post_content: %{name: "Garden party", summary: "Bring snacks"},
             time_span: %{has_beginning: b, has_end: e},
             created: %{creator_id: creator_id}
           } = Event |> Repo.get!(event.id) |> Repo.preload([:post_content, :time_span, :created])

    assert DateTime.compare(b, @begin) == :eq
    assert DateTime.compare(e, @end_) == :eq
    assert creator_id == user.id
  end

  test "an event's edited name, summary and body are stored without a script or event handler" do
    user = fake_user!()
    event = create!(user)

    assert {:ok, _} =
             Events.update(
               user,
               event,
               %{
                 post_content: %{
                   name: "<b>Safe name</b><script>alert(1)</script>",
                   summary: "<b>Safe summary</b><script>alert(2)</script>",
                   html_body: "<p onclick=\"alert(3)\">Safe body</p><script>alert(4)</script>"
                 }
               },
               skip_federation: true
             )

    %{post_content: content} = Event |> Repo.get!(event.id) |> Repo.preload(:post_content)

    # the positive first, so an update that stored nothing cannot pass the refutes below
    assert content.name =~ "Safe name"
    assert content.summary =~ "Safe summary"
    assert content.html_body =~ "Safe body"

    for stored <- [content.name, content.summary, content.html_body] do
      refute stored =~ "<script"
      refute stored =~ "onclick"
    end
  end

  test "an event's name, summary and body are stored without a script or event handler when it is created" do
    user = fake_user!()

    event =
      create!(
        user,
        event_attrs(%{
          post_content: %{
            name: "<b>Safe name</b><script>alert(1)</script>",
            summary: "<b>Safe summary</b><script>alert(2)</script>",
            html_body: "<p onclick=\"alert(3)\">ok</p><script>alert(4)</script>"
          }
        })
      )

    %{post_content: content} = Event |> Repo.get!(event.id) |> Repo.preload(:post_content)

    # the positive first, so an event that stored nothing cannot pass the refutes below
    assert content.name =~ "Safe name"
    assert content.summary =~ "Safe summary"
    assert content.html_body =~ "ok"

    for stored <- [content.name, content.summary, content.html_body] do
      refute stored =~ "<script"
      refute stored =~ "onclick"
    end
  end

  test "an event is created for a creator read fresh from the database, with no settings loaded" do
    {:ok, fresh_user} = Bonfire.Me.Users.by_id(fake_user!().id)

    refute Ecto.assoc_loaded?(fresh_user.settings),
           "control: the creator's settings are not loaded"

    assert %{id: _} = create!(fresh_user)
  end

  test "an event is created with a place, and read back with its geolocation" do
    user = fake_user!()
    geo = Bonfire.Geolocate.Simulate.fake_geolocation!(user)

    event = create!(user, event_attrs(%{primary_geolocation: %{geolocation_id: geo.id}}))

    assert %{primary_geolocation: %{geolocation: %{id: geo_id}}} =
             Event |> Repo.get!(event.id) |> Repo.preload(primary_geolocation: :geolocation)

    assert geo_id == geo.id
  end

  test "with the place mixin disabled, an event is stored with its name and time span, and no place" do
    # before anything asks whether it is enabled: that answer is cached per process
    Process.put(
      [:bonfire_geolocate, Bonfire.Geolocate.PrimaryGeolocation, :modularity],
      :disabled
    )

    user = fake_user!()
    geo = Bonfire.Geolocate.Simulate.fake_geolocation!(user)

    event = create!(user, event_attrs(%{primary_geolocation: %{geolocation_id: geo.id}}))

    stored =
      Event
      |> Repo.get!(event.id)
      |> Repo.preload([:post_content, :time_span, :primary_geolocation])

    assert stored.post_content.name == "Garden party"
    assert stored.time_span.has_beginning == @begin
    assert is_nil(stored.primary_geolocation)
  end

  test "a place given by name is made with the event, as its geolocation" do
    user = fake_user!()

    event = create!(user, event_attrs(%{place: "Hall of the Garden Party"}))

    assert %{primary_geolocation: %{geolocation: %{name: "Hall of the Garden Party"}}} =
             Event |> Repo.get!(event.id) |> Repo.preload(primary_geolocation: :geolocation)
  end

  test "a place given as the attrs of a geolocation is made with the event" do
    user = fake_user!()

    event =
      create!(user, event_attrs(%{place: %{name: "Plaza of the Party", lat: 45.07, long: 7.69}}))

    assert %{
             primary_geolocation: %{
               # longitude first, as `Geo.Point` and PostGIS store it
               geolocation: %{name: "Plaza of the Party", geom: %{coordinates: {7.69, 45.07}}}
             }
           } =
             Event |> Repo.get!(event.id) |> Repo.preload(primary_geolocation: :geolocation)
  end

  test "an event that cannot be created leaves no place behind" do
    user = fake_user!()

    assert {:error, _} =
             Events.create(
               current_user: user,
               event_attrs:
                 event_attrs(%{
                   time_span: %{has_beginning: nil},
                   place: "Hall of the Failed Party"
                 }),
               boundary: "public"
             )

    refute Repo.get_by(Bonfire.Geolocate.Geolocation, name: "Hall of the Failed Party")
  end

  test "reading an event follows its boundary" do
    user = fake_user!()
    other = fake_user!()

    public = create!(user)
    private = create!(user, event_attrs(), "mentions")

    assert {:ok, %Event{}} = Events.read(public.id, current_user: other)
    assert {:ok, %Event{}} = Events.read(public.id, [])

    assert {:ok, %Event{}} = Events.read(private.id, current_user: user)
    assert {:error, _} = Events.read(private.id, current_user: other)
  end

  test "events are listed" do
    user = fake_user!()
    event = create!(user)

    assert %{edges: edges} = Events.list_paginated([], current_user: user)
    assert event.id in Enum.map(edges, &(Bonfire.Common.Enums.id(&1) || &1.id))
  end

  test "upcoming lists events not yet ended, happening now included, earliest start first" do
    user = fake_user!()
    now = DateTime.utc_now()
    at = fn hours -> DateTime.add(now, hours * 3600, :second) end

    span = fn name, b, e ->
      create!(
        user,
        event_attrs(%{post_content: %{name: name}, time_span: %{has_beginning: b, has_end: e}})
      )
    end

    ended = span.("ended", at.(-72), at.(-48))
    started_no_end = span.("started, no end", at.(-24), nil)
    ongoing = span.("ongoing", at.(-1), at.(1))
    later_no_end = span.("in two days, no end", at.(48), nil)
    tomorrow = span.("tomorrow", at.(24), at.(26))

    ids = fn %{edges: edges} -> Enum.map(edges, &(Bonfire.Common.Enums.id(&1) || &1.id)) end

    # pages hold 2 in tests, so the second page also checks the cursor on the joined start date
    assert %{page_info: %{end_cursor: cursor}} = page_1 = Events.list_upcoming(current_user: user)
    assert ids.(page_1) == [ongoing.id, tomorrow.id]

    page_2 = Events.list_upcoming(current_user: user, after: cursor)
    assert later_no_end.id in ids.(page_2)

    seen = ids.(page_1) ++ ids.(page_2)
    refute ended.id in seen
    refute started_no_end.id in seen
  end

  test "upcoming lists the same events in the same order, page by page, as the feed loader with the time span filters" do
    user = fake_user!()
    now = DateTime.utc_now()
    at = fn hours -> DateTime.add(now, hours * 3600, :second) end

    span = fn name, b, e ->
      create!(
        user,
        event_attrs(%{post_content: %{name: name}, time_span: %{has_beginning: b, has_end: e}})
      )
    end

    ended = span.("ended", at.(-72), at.(-48))
    started_no_end = span.("started, no end", at.(-24), nil)
    ongoing = span.("ongoing", at.(-1), at.(1))
    later_no_end = span.("in two days, no end", at.(48), nil)
    tomorrow = span.("tomorrow", at.(24), at.(26))

    event_ids = fn %{edges: edges} -> Enum.map(edges, &(Bonfire.Common.Enums.id(&1) || &1.id)) end
    object_ids = fn %{edges: edges} -> Enum.map(edges, & &1.activity.object_id) end

    feed = fn opts ->
      Bonfire.Social.FeedLoader.feed(
        :custom,
        %{
          object_types: ["Event"],
          time_limit: 0,
          time_span: :current_and_upcoming,
          sort_by: :starts_at,
          sort_order: :asc
        },
        Keyword.merge([current_user: user], opts)
      )
    end

    assert %{page_info: %{end_cursor: events_cursor}} =
             events_1 = Events.list_upcoming(current_user: user)

    assert %{page_info: %{end_cursor: feed_cursor}} = feed_1 = feed.([])

    # the fixtures are really there, and in the order the page is checked against
    assert event_ids.(events_1) == [ongoing.id, tomorrow.id]
    assert object_ids.(feed_1) == event_ids.(events_1)

    events_2 = Events.list_upcoming(current_user: user, after: events_cursor)
    feed_2 = feed.(after: feed_cursor)
    assert object_ids.(feed_2) == [later_no_end.id]
    assert event_ids.(events_2) == [later_no_end.id]

    refute ended.id in (object_ids.(feed_1) ++ object_ids.(feed_2))
    refute started_no_end.id in (object_ids.(feed_1) ++ object_ids.(feed_2))
  end

  test "Discover lists events from the explore buckets, not an outbox alone" do
    import Ecto.Query, only: [from: 2]

    host = fake_user!()
    viewer = fake_user!()
    assert {:ok, _} = Bonfire.Social.Graph.Follows.follow(viewer, host)
    event = create!(host)
    opts = [current_user: viewer]
    assert %{edges: [_]} = Events.list_by_feed(:upcoming, %{}, opts)

    # Leave the event in the followed host's outbox, outside the indexed Discover feeds.
    buckets = Bonfire.Social.Feeds.named_feed_ids(:explore)

    Repo.delete_all(
      from(p in Bonfire.Data.Social.FeedPublish,
        where: p.id == ^event.id and p.feed_id in ^buckets
      )
    )

    assert %{edges: [_]} = Events.list_by_feed(:upcoming, %{}, [feed_name: :following] ++ opts)
    assert %{edges: []} = Events.list_by_feed(:upcoming, %{}, opts)
    assert Events.start_days(DateTime.to_date(@begin), %{}, opts) == []
  end

  test "Following includes an event published in a followed group without following the organiser" do
    host = fake_user!()
    viewer = fake_user!()
    topic = Bonfire.Classify.Simulate.fake_category!(host, nil, %{type: :topic, name: "Gardens"})
    group = Bonfire.Classify.Simulate.fake_group!(host)
    assert {:ok, _} = Bonfire.Social.Graph.Follows.follow(viewer, group)

    assert {:ok, event} =
             Events.create(
               current_user: host,
               boundary: "public",
               publish_in: group.id,
               event_attrs: event_attrs(%{tags: [topic]})
             )

    create!(host)
    opts = [current_user: viewer]

    assert %{edges: [listed]} =
             Events.list_by_feed(:upcoming, %{}, [feed_name: :following] ++ opts)

    assert listed.id == event.id
    assert topic.id in Events.category_facets_my(viewer, :upcoming, feed_name: :following)
    assert %{edges: []} = Events.list_by_feed(:upcoming, %{}, [feed_name: :my_events] ++ opts)

    assert {:ok, _} =
             Bonfire.Common.Settings.put(
               [Bonfire.Social.Feeds, :include, :followed_categories],
               false,
               current_user: viewer,
               scope: :user
             )

    viewer = Repo.maybe_preload(viewer, :settings, force: true)

    assert %{edges: []} =
             Events.list_by_feed(:upcoming, %{}, current_user: viewer, feed_name: :following)

    refute topic.id in Events.category_facets_my(viewer, :upcoming, feed_name: :following)
  end

  test "Following with no outboxes is empty for the list, calendar and category chips" do
    host = fake_user!()
    viewer = fake_user!()
    topic = Bonfire.Classify.Simulate.fake_category!(host, nil, %{type: :topic, name: "Gardens"})
    create!(host, event_attrs(%{tags: [topic]}))

    opts = [current_user: viewer, feed_name: :following]
    assert %{edges: []} = Events.list_by_feed(:upcoming, %{}, opts)
    assert Events.start_days(DateTime.to_date(@begin), %{}, opts) == []
    assert Events.category_facets_my(viewer, :upcoming, feed_name: :following) == []
  end

  test "Following respects event visibility and neither signed-in feed falls back to Discover for guests" do
    host = fake_user!()
    viewer = fake_user!()
    assert {:ok, _} = Bonfire.Social.Graph.Follows.follow(viewer, host)
    public = create!(host)
    private = create!(host, event_attrs(), "mentions")

    opts = [current_user: viewer, feed_name: :following]
    assert %{edges: [event]} = Events.list_by_feed(:upcoming, %{}, opts)
    assert event.id == public.id
    assert %{edges: []} = Events.list_by_feed(:upcoming, %{}, [ids: [private.id]] ++ opts)

    for feed <- [:following, :my_events] do
      assert %{edges: []} = Events.list_by_feed(:upcoming, %{}, feed_name: feed)
    end
  end

  test "the feed list keeps to the given ids (a search's hits), and a search with no hits lists nothing" do
    user = fake_user!()
    one = create!(user)
    two = create!(user)

    ids = fn %{edges: edges} ->
      edges |> Enum.map(&(Bonfire.Common.Enums.id(&1) || &1.id)) |> Enum.sort()
    end

    list = fn opts -> Events.list_by_feed(:upcoming, %{}, [current_user: user] ++ opts) end

    # control: with no ids (no search), both are listed
    assert ids.(list.([])) == Enum.sort([one.id, two.id])
    assert ids.(list.(ids: [one.id])) == [one.id]
    # the feed reads an empty list of objects as no filter, so this is the context's to say
    assert ids.(list.(ids: [])) == []
  end

  test "the feed list makes the events from the feed's pointers, with no query of their own, and leaves out deleted ones" do
    user = fake_user!()
    kept = create!(user)
    deleted = create!(user)

    {:ok, agent} = Agent.start_link(fn -> [] end)
    handler = "events-feed-queries-#{System.unique_integer()}"

    :telemetry.attach(
      handler,
      [:bonfire, :common, :repo, :query],
      fn _event, _measurements, meta, _ -> Agent.update(agent, &[meta.query | &1]) end,
      nil
    )

    page = Events.list_by_feed(:upcoming, %{}, current_user: user)
    :telemetry.detach(handler)
    queries = Agent.get(agent, & &1)

    assert [%Event{}, %Event{}] = page.edges
    assert Enum.sort(Enum.map(page.edges, & &1.id)) == Enum.sort([kept.id, deleted.id])
    # control: the queries were seen (the feed's own)
    assert queries != []
    refute Enum.any?(queries, &(&1 =~ ~s(FROM "bonfire_gatherings_event")))

    assert {:ok, _} = Bonfire.Social.Objects.delete(deleted, current_user: user)

    assert [%Event{id: id}] = Events.list_by_feed(:upcoming, %{}, current_user: user).edges
    assert id == kept.id
  end

  test "the feed list has an event published long ago that is still to come, unless the viewer picks a window for when it was posted" do
    user = fake_user!()

    early =
      create!(
        user,
        event_attrs(%{
          id:
            Bonfire.Common.DatesTimes.past(40, :day) |> Bonfire.Common.DatesTimes.generate_ulid()
        })
      )

    recent = create!(user)
    ids = fn page -> Enum.map(page.edges, & &1.id) end

    assert Enum.sort(ids.(Events.list_by_feed(:upcoming, %{}, current_user: user))) ==
             Enum.sort([early.id, recent.id])

    assert ids.(Events.list_by_feed(:upcoming, %{time_limit: 7}, current_user: user)) == [
             recent.id
           ]
  end

  test "an event with no end lasts until the end of the day it starts, so it is upcoming and not past that day" do
    user = fake_user!()
    # midnight today (UTC, as the event has no time zone): started, and the day is not over
    midnight = DateTime.new!(Date.utc_today(), ~T[00:00:00.000000], "Etc/UTC")

    started_today =
      create!(
        user,
        event_attrs(%{
          post_content: %{name: "started today, no end"},
          time_span: %{has_beginning: midnight, has_end: nil}
        })
      )

    ids = fn %{edges: edges} -> Enum.map(edges, &(Bonfire.Common.Enums.id(&1) || &1.id)) end

    assert started_today.id in ids.(Events.list_upcoming(current_user: user))
    refute started_today.id in ids.(Events.list_past(current_user: user))
  end

  test "past lists events that have ended, most recent first" do
    user = fake_user!()
    now = DateTime.utc_now()
    at = fn hours -> DateTime.add(now, hours * 3600, :second) end

    span = fn name, b, e ->
      create!(
        user,
        event_attrs(%{post_content: %{name: name}, time_span: %{has_beginning: b, has_end: e}})
      )
    end

    last_week = span.("last week", at.(-170), at.(-168))
    yesterday = span.("yesterday", at.(-26), at.(-24))
    started_no_end = span.("started yesterday, no end", at.(-24), nil)
    ongoing = span.("ongoing", at.(-1), at.(1))
    tomorrow = span.("tomorrow", at.(24), at.(26))

    ids = fn %{edges: edges} -> Enum.map(edges, &(Bonfire.Common.Enums.id(&1) || &1.id)) end

    # pages hold 2 in tests, so the second page also checks the cursor
    assert %{page_info: %{end_cursor: cursor}} = page_1 = Events.list_past(current_user: user)
    assert ids.(page_1) == [started_no_end.id, yesterday.id]
    assert ids.(Events.list_past(current_user: user, after: cursor)) == [last_week.id]

    refute ongoing.id in ids.(page_1)
    refute tomorrow.id in ids.(page_1)
  end

  test "creating an event publishes an activity by its creator, and starts a thread" do
    user = fake_user!()
    event = create!(user)

    assert %{subject_id: subject_id} =
             Repo.one(from(a in Bonfire.Data.Social.Activity, where: a.object_id == ^event.id))

    assert subject_id == user.id

    assert %{thread_id: thread_id} = Repo.get!(Bonfire.Data.Social.Replied, event.id)
    assert thread_id == event.id
  end

  describe "who may attend a new event" do
    defp attendance_event(user, extra \\ []) do
      Events.create(
        [
          current_user: user,
          boundary: "public",
          event_attrs: event_attrs(%{post_content: %{name: "Attendance party"}})
        ]
        |> Keyword.merge(extra)
      )
    end

    test "My events excludes invitations and pending requests until the viewer has a positive answer" do
      host = fake_user!()
      viewer = fake_user!()
      assert {:ok, invited} = attendance_event(host)
      assert {:ok, requested} = attendance_event(host, membership: "on_request")
      assert {:ok, _} = RSVPs.invite(host, viewer, invited)
      assert {:ok, :requested} = RSVPs.answer(viewer, requested, :going)

      opts = [current_user: viewer, feed_name: :my_events]
      assert %{edges: []} = Events.list_by_feed(:upcoming, %{}, opts)

      assert {:ok, _} = RSVPs.answer(viewer, invited, :going)
      assert %{edges: [event]} = Events.list_by_feed(:upcoming, %{}, opts)
      assert event.id == invited.id
    end

    test "a membership that is refused leaves no event behind" do
      user = fake_user!()

      assert {:error, _} = attendance_event(user, membership: "no_such_membership")

      refute Repo.get_by(Bonfire.Data.Social.PostContent, name: "Attendance party")
    end

    test "with no membership given, takes the creator's default: a public default is `open`, which anyone may answer, with no asking" do
      user = fake_user!()

      assert {:ok, event} = attendance_event(user)

      assert Bonfire.Boundaries.Presets.membership_slug(event) == "open"
      assert Bonfire.Boundaries.can?(fake_user!(), :join, event)

      assert {:ok, answer} = Bonfire.Gatherings.RSVPs.answer(fake_user!(), event, :going)
      refute answer == :requested
    end

    test "with no membership given, takes the creator's default event preset when they have set one" do
      user = fake_user!()

      {:ok, _} =
        Bonfire.Common.Settings.put([:bonfire_gatherings, :default_event_preset], "private",
          current_user: user,
          scope: :user
        )

      user = Repo.maybe_preload(user, :settings, force: true)

      # the private preset's own visibility: invite only has no place on a public event, which carries the grant to ask
      assert {:ok, event} = attendance_event(user, boundary: "mentions")
      assert Bonfire.Boundaries.Presets.membership_slug(event) == "invite_only"
    end

    test "a membership given is the one applied, and the default is not stacked on it" do
      user = fake_user!()

      assert {:ok, event} = attendance_event(user, membership: "on_request")

      assert Bonfire.Boundaries.Presets.membership_slug(event) == "on_request"
      refute Bonfire.Boundaries.can?(fake_user!(), :join, event)
    end
  end

  test "an event needs a start" do
    user = fake_user!()

    # the reason: the start is required by the event's changeset (the shared mixin leaves it optional)
    changeset = Event.changeset(%{time_span: %{has_beginning: nil}})
    refute changeset.valid?

    assert %{time_span: %{has_beginning: ["can't be blank"]}} =
             Ecto.Changeset.traverse_errors(changeset, fn {msg, _} -> msg end)

    assert Event.changeset(%{time_span: %{has_beginning: @begin}}).valid?

    assert {:error, _} =
             Events.create(
               current_user: user,
               event_attrs: event_attrs(%{time_span: %{has_beginning: nil}}),
               boundary: "public"
             )
  end

  test "the category facets keep their limit for topics and for labels apart" do
    user = fake_user!()
    topic = Bonfire.Classify.Simulate.fake_category!(user, nil, %{type: :topic, name: "Gigs"})

    {:ok, label} =
      Bonfire.Classify.Categories.get_or_create_topic(
        %{
          name: "Outdoors",
          username: "outdoors_#{System.unique_integer([:positive])}",
          type: :label
        },
        user
      )

    create!(user, event_attrs(%{tags: [topic, label]}))

    ids = Events.category_facets_without_cache(:upcoming, 1)
    assert topic.id in ids
    assert label.id in ids
  end

  test "My events refreshes cached categories when an RSVP is added, changed or removed" do
    host = fake_user!()
    viewer = fake_user!()
    topic = Bonfire.Classify.Simulate.fake_category!(host, nil, %{type: :topic, name: "Gardens"})
    event = create!(host, event_attrs(%{tags: [topic]}))

    refute topic.id in Events.category_facets_my(viewer)
    assert {:ok, _} = RSVPs.answer(viewer, event, :going)
    assert topic.id in Events.category_facets_my(viewer)
    assert {:ok, _} = RSVPs.answer(viewer, event, :not_going)
    refute topic.id in Events.category_facets_my(viewer)
    assert {:ok, _} = RSVPs.answer(viewer, event, :interested)
    assert topic.id in Events.category_facets_my(viewer)
    assert {:ok, :interested} = RSVPs.remove(viewer, event)
    refute topic.id in Events.category_facets_my(viewer)
  end

  test "an organiser recording attendance refreshes the attendee's cached past categories" do
    host = fake_user!()
    viewer = fake_user!()
    topic = Bonfire.Classify.Simulate.fake_category!(host, nil, %{type: :topic, name: "Gardens"})
    now = DateTime.utc_now()
    span = %{has_beginning: DateTime.add(now, -2, :day), has_end: DateTime.add(now, -1, :day)}
    event = create!(host, event_attrs(%{tags: [topic], time_span: span}))

    refute topic.id in Events.category_facets_my(viewer, :past)
    assert {:ok, _} = RSVPs.answer_for(host, viewer, event, :going)
    assert topic.id in Events.category_facets_my(viewer, :past)
  end

  test "the per-user category facets are counted over the user's own feed, and cached for each user apart" do
    a = fake_user!()
    b = fake_user!()
    topic_a = Bonfire.Classify.Simulate.fake_category!(a, nil, %{type: :topic, name: "Alpha"})
    topic_b = Bonfire.Classify.Simulate.fake_category!(b, nil, %{type: :topic, name: "Beta"})

    create!(a, event_attrs(%{tags: [topic_a]}))
    create!(b, event_attrs(%{tags: [topic_b]}))

    Events.category_facets_my(a, :upcoming, cache: :reset)
    Events.category_facets_my(b, :upcoming, cache: :reset)

    facets_a = Events.category_facets_my(a, :upcoming)
    assert topic_a.id in facets_a
    refute topic_b.id in facets_a

    # not user A's cached result
    facets_b = Events.category_facets_my(b, :upcoming)
    assert topic_b.id in facets_b
    refute topic_a.id in facets_b

    # the instance-wide facets still count both
    instance = Events.category_facets_without_cache(:upcoming, 20)
    assert topic_a.id in instance and topic_b.id in instance
  end

  test "the usernames of the FEP-8a8e category topics and their parent are reserved, as archived topics, until an event uses them" do
    # idempotent: the fixtures migration has already run it
    # Bonfire.Gatherings.EventCategories.reserve_topics()
    # a startup task, run off the boot path on every boot (so a run that was interrupted is tried again), cheap to skip once done
    assert Bonfire.Gatherings.EventCategories in Bonfire.Common.StartupTasks.tasks()
    # Bonfire.Gatherings.EventCategories.run()
    # the task does nothing in tests (it would race the sandbox at boot), so the reservation it runs is called here
    Bonfire.Gatherings.EventCategories.reserve_topics()

    assert {:error, _} =
             Bonfire.Classify.Categories.get("music_events", skip_boundary_check: true)

    assert {:ok, %{id: _music_id}} = Bonfire.Classify.Categories.get_archived("music_events")
    assert {:ok, %{id: _parent_id}} = Bonfire.Classify.Categories.get_archived("events")

    # under the parent, as the tree survives archiving
    # (it does not: the tree's `parent_id` is a strong pointer to the parent's `category` row, which archiving deletes, so the children's tree rows go with it; they are reserved without a parent, and put under it when an event brings one back)
    # assert %{tree: %{parent_id: ^parent_id}} =
    #          Repo.preload(%Bonfire.Classify.Category{id: music_id}, :tree)

    # nobody else can take the name
    group = Bonfire.Classify.Simulate.fake_group!(fake_user!(), %{username: "music_events"})
    refute Repo.preload(group, :character).character.username == "music_events"
  end

  test "the Events feed and the Events filter (\"Event\") list native events, and not posts" do
    user = fake_user!()
    event = create!(user)

    {:ok, post} =
      Bonfire.Posts.publish(
        current_user: user,
        post_attrs: %{post_content: %{html_body: "<p>Not an event</p>"}},
        boundary: "public"
      )

    # the `events` preset, as `/feed/events` loads it
    assert Bonfire.Social.FeedLoader.feed_contains?(:events, event, current_user: user)
    refute Bonfire.Social.FeedLoader.feed_contains?(:events, post, current_user: user)

    # the "Events" tab of the feed filters
    filtered =
      Bonfire.Social.FeedLoader.feed(:custom, %{object_types: ["Event"]}, current_user: user)

    assert Bonfire.Social.FeedLoader.feed_contains?(filtered, event, current_user: user)
    refute Bonfire.Social.FeedLoader.feed_contains?(filtered, post, current_user: user)
  end

  test "a feed loads what the event card needs, including the links kept in extra_info (the online address decides the time zone shown)" do
    user = fake_user!()

    event =
      create!(
        user,
        event_attrs(%{extra_info: %{info: %{"online_address" => "https://meet.example.local/r"}}})
      )

    event_id = event.id

    %{edges: edges} =
      Bonfire.Social.FeedLoader.feed(:custom, %{object_types: ["Event"]}, current_user: user)

    # the object's own preloads, which the feed's live view adds to what it loaded
    activities =
      Bonfire.Social.Feeds.LiveHandler.preload_activity_and_object_assocs(
        Enum.map(edges, & &1.activity),
        [:object],
        current_user: user
      )

    assert %{object: object} = Enum.find(activities, &match?(%{object: %{id: ^event_id}}, &1))

    # control: the card's own preloads are there
    assert %Bonfire.Data.Social.PostContent{} = object.post_content
    assert %{info: %{"online_address" => "https://meet.example.local/r"}} = object.extra_info
  end
end
