defmodule Bonfire.Gatherings.Import.CalendarSyncTest do
  @moduledoc "A kept link is fetched again: new events come in, ones the feed changed are updated, future ones it dropped are hidden (and shown again if it lists them again), and an answer of Not Modified changes nothing."
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Common.Import
  alias Bonfire.Gatherings.Test.ICalFixtures
  alias Bonfire.Social.Import.Subscriptions

  @link "https://totnescinema.co.uk/03/events/list/?ical=1"
  @white "https://totnescinema.co.uk/03/event/white-christmas-u-1h-59m-matinee-2pm/"
  @whispers "https://totnescinema.co.uk/03/event/whispers-in-the-woods-u-1h-39m-encore-screening/"
  @baby "https://totnescinema.co.uk/03/event/bring-your-baby-screening-ghosts-the-possession-of-button-house-pg-1h-37m-matinee-1230pm/"
  @new "https://totnescinema.co.uk/03/event/the-snowman-u/"
  @past "https://totnescinema.co.uk/03/event/an-old-one/"

  # what the feed answers with, and the requests it got
  setup do
    {:ok, feed} =
      Agent.start_link(fn ->
        %{body: File.read!(ICalFixtures.totnes_path()), etag: ~s("v1"), seen: [], urls: []}
      end)

    Tesla.Mock.mock_global(fn env ->
      Agent.get_and_update(feed, fn state ->
        state = %{state | seen: [env.headers | state.seen], urls: [env.url | state.urls]}

        response =
          if {"if-none-match", state.etag} in env.headers do
            %Tesla.Env{status: 304, headers: [{"etag", state.etag}], body: ""}
          else
            %Tesla.Env{
              status: 200,
              headers: [{"content-type", "text/calendar"}, {"etag", state.etag}],
              body: state.body
            }
          end

        {response, state}
      end)
    end)

    user = fake_user!(fake_account!())
    {:ok, user: user, other: fake_user!(fake_account!()), feed: feed}
  end

  defp serve(feed, body, etag),
    do: Agent.update(feed, &%{&1 | body: body, etag: etag})

  # the feed with some of its events changed: `fun` gets each VEVENT block and returns it, or nil to drop it
  defp edited(fun) do
    text = File.read!(ICalFixtures.totnes_path())
    [head | _] = String.split(text, "BEGIN:VEVENT", parts: 2)
    blocks = Regex.scan(~r/BEGIN:VEVENT.*?END:VEVENT\n/s, text) |> List.flatten()
    head <> Enum.join(Enum.reject(Enum.map(blocks, fun), &is_nil/1)) <> "END:VCALENDAR\n"
  end

  defp event_block(uid, url, summary, start) do
    """
    BEGIN:VEVENT
    DTSTART:#{start}
    DTEND:#{start}
    LAST-MODIFIED:20261216T120000Z
    UID:#{uid}
    SUMMARY:#{summary}
    URL:#{url}
    END:VEVENT
    """
  end

  defp stamp(datetime), do: Calendar.strftime(datetime, "%Y%m%dT%H%M%SZ")

  defp subscribe!(user) do
    assert {:ok, staged} = Import.stage_archive(:ical, {:url, @link})
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert {:ok, _job} = Import.queue_import(user, staged, [:events], ["keep_importing"])
    ICalFixtures.run_jobs(staged.dir)
    assert [subscription] = Subscriptions.list(user)
    subscription
  end

  # one sync, with the jobs it queued run
  defp sync!(subscription) do
    assert {:ok, result} = Subscriptions.sync(subscription)

    with %{dir: dir} <- result do
      on_exit(fn -> File.rm_rf(dir) end)
      ICalFixtures.run_jobs(dir)
    end

    result
  end

  defp event(url) do
    assert [%{id: id}] = Bonfire.Federate.ActivityPub.Peered.list_by_canonical_uris([url])

    Bonfire.Common.Repo.get!(Bonfire.Gatherings.Event, id)
    |> Bonfire.Common.Repo.preload([:post_content, :time_span])
  end

  defp name(url), do: event(url).post_content.name
  defp visible?(user, url), do: Bonfire.Boundaries.can?(user, :read, event(url))

  test "a sync whose staging has a new name updates the subscription's name", %{
    user: user,
    feed: feed
  } do
    subscription = subscribe!(user)
    assert %{"name" => "Totnes Cinema"} = Subscriptions.data(subscription)

    serve(
      feed,
      String.replace(
        edited(& &1),
        "X-WR-CALNAME:Totnes Cinema",
        "X-WR-CALNAME:Totnes Picturehouse"
      ),
      ~s("v2")
    )

    sync!(subscription)

    assert %{"name" => "Totnes Picturehouse"} =
             Subscriptions.data(Subscriptions.get(subscription.id))
  end

  test "a new event in the feed is created", %{user: user, feed: feed} do
    subscription = subscribe!(user)

    serve(
      feed,
      edited(& &1)
      |> String.replace(
        "END:VCALENDAR\n",
        event_block("snowman@totnes", @new, "THE SNOWMAN", "20401220T140000Z") <>
          "END:VCALENDAR\n"
      ),
      ~s("v2")
    )

    sync!(subscription)

    assert name(@new) == "THE SNOWMAN"
    # the others are not made again
    assert [_] = Bonfire.Federate.ActivityPub.Peered.list_by_canonical_uris([@white])
  end

  test "an event with a newer LAST-MODIFIED is updated, one with the same is left alone",
       %{user: user, feed: feed} do
    subscription = subscribe!(user)
    old_start = event(@white).time_span.has_beginning

    serve(
      feed,
      edited(fn block ->
        cond do
          block =~ "WHITE CHRISTMAS" ->
            block
            |> String.replace("WHITE CHRISTMAS (U)", "WHITE CHRISTMAS RETURNS (U)")
            |> String.replace(
              "DTSTART;TZID=Europe/London:20401216T140000",
              "DTSTART;TZID=Europe/London:20401216T150000"
            )
            |> String.replace(
              "DTEND;TZID=Europe/London:20401216T140000",
              "DTEND;TZID=Europe/London:20401216T160000"
            )
            |> String.replace("LAST-MODIFIED:20261119T110943Z", "LAST-MODIFIED:20261216T130000Z")

          block =~ "WHISPERS" ->
            # edited, but the feed still says it was last modified before
            String.replace(block, "WHISPERS IN THE WOODS", "WHISPERS IN THE FOREST")

          true ->
            block
        end
      end),
      ~s("v2")
    )

    sync!(subscription)

    assert name(@white) =~ "WHITE CHRISTMAS RETURNS"
    assert DateTime.diff(event(@white).time_span.has_beginning, old_start, :hour) == 1
    assert name(@whispers) =~ "WHISPERS IN THE WOODS"
  end

  @old_place "Totnes Cinema\\, 27a High St\\, Totnes\\, Devon\\, TQ9 5NP\\, United Kingdom"

  # the feed with the White Christmas event changed: its name, and its place when `place` is given, newly modified
  defp white_changed(feed, place) do
    serve(
      feed,
      edited(fn block ->
        if block =~ "WHITE CHRISTMAS" do
          block
          |> String.replace("WHITE CHRISTMAS (U)", "WHITE CHRISTMAS RETURNS (U)")
          |> String.replace("LAST-MODIFIED:20261119T110943Z", "LAST-MODIFIED:20261216T130000Z")
          |> String.replace(@old_place, place || @old_place)
        else
          block
        end
      end),
      ~s("v2")
    )
  end

  defp place(url) do
    event = event(url) |> Bonfire.Common.Repo.preload(primary_geolocation: :geolocation)
    {event.primary_geolocation.geolocation_id, event.primary_geolocation.geolocation.name}
  end

  defp requests(feed), do: Agent.get(feed, &length(&1.urls))

  test "a newer event with a new LOCATION has the new place", %{user: user, feed: feed} do
    subscription = subscribe!(user)
    {old_id, _} = place(@white)

    white_changed(feed, "The Barn\\, Dartington")
    sync!(subscription)

    assert {new_id, "The Barn, Dartington"} = place(@white)
    assert new_id != old_id
  end

  test "a newer event with the same LOCATION keeps its place record, and asks no one to find it again",
       %{user: user, feed: feed} do
    subscription = subscribe!(user)
    {old_id, old_name} = place(@white)
    before = requests(feed)

    white_changed(feed, nil)
    sync!(subscription)

    assert name(@white) =~ "WHITE CHRISTMAS RETURNS"
    assert {^old_id, ^old_name} = place(@white)
    # the one request is the feed's own
    assert requests(feed) - before == 1
  end

  test "with geolocate disabled, a sync updates the name and leaves the place", %{
    user: user,
    feed: feed
  } do
    subscription = subscribe!(user)
    {old_id, _} = place(@white)

    Process.put([:bonfire_geolocate, Bonfire.Geolocate.Geolocations, :modularity], :disabled)
    white_changed(feed, "The Barn\\, Dartington")
    sync!(subscription)

    assert name(@white) =~ "WHITE CHRISTMAS RETURNS"
    assert {^old_id, _} = place(@white)
  end

  test "a future event gone from the feed is hidden, and the others stay", %{
    user: user,
    other: other,
    feed: feed
  } do
    subscription = subscribe!(user)
    assert visible?(other, @white)

    serve(feed, edited(&if(&1 =~ "WHITE CHRISTMAS", do: nil, else: &1)), ~s("v2"))
    sync!(subscription)

    refute visible?(other, @white)
    assert visible?(other, @whispers)
    assert visible?(other, @baby)
  end

  test "an event that was hidden is shown again when the feed lists it again", %{
    user: user,
    other: other,
    feed: feed
  } do
    subscription = subscribe!(user)
    without = edited(&if(&1 =~ "WHITE CHRISTMAS", do: nil, else: &1))

    serve(feed, without, ~s("v2"))
    sync!(subscription)
    refute visible?(other, @white)

    serve(feed, edited(& &1), ~s("v3"))
    subscription |> then(&(Subscriptions.get_by_link(user, @link) || &1)) |> sync!()
    assert visible?(other, @white)
  end

  test "a past event gone from the feed is not hidden, and an empty feed hides nothing", %{
    user: user,
    other: other,
    feed: feed
  } do
    ended = DateTime.add(DateTime.utc_now(), -2, :day)

    serve(
      feed,
      edited(& &1)
      |> String.replace(
        "END:VCALENDAR\n",
        event_block("old@totnes", @past, "AN OLD ONE", stamp(ended)) <> "END:VCALENDAR\n"
      ),
      ~s("v1")
    )

    subscription = subscribe!(user)
    assert visible?(other, @past)

    # the feed lists only what is coming
    serve(feed, edited(&if(&1 =~ "WHITE CHRISTMAS", do: &1, else: nil)), ~s("v2"))
    sync!(subscription)
    assert visible?(other, @past)
    assert visible?(other, @white)
    # the future ones it dropped are hidden, as in the test above
    refute visible?(other, @whispers)

    # a feed with no events at all (more likely broken than emptied) hides nothing more
    serve(feed, edited(fn _ -> nil end), ~s("v3"))
    Subscriptions.get_by_link(user, @link) |> sync!()
    assert visible?(other, @white)
    assert visible?(other, @past)
  end

  test "a link pasted as a page is synced from its feed, never the page", %{user: user} do
    page = "https://totnescinema.co.uk/03/events/list/"
    feed_link = "https://totnescinema.co.uk/03?ical=1"
    html = File.read!(Path.expand("../fixtures/totnes_cinema_list.html", __DIR__))
    {:ok, urls} = Agent.start_link(fn -> [] end)

    Tesla.Mock.mock_global(fn %{url: url} ->
      Agent.update(urls, &[url | &1])

      if url == page,
        do: %Tesla.Env{status: 200, headers: [{"content-type", "text/html"}], body: html},
        else: %Tesla.Env{
          status: 200,
          headers: [{"content-type", "text/calendar"}],
          body: File.read!(ICalFixtures.totnes_path())
        }
    end)

    assert {:ok, %{staged: [%{source: Bonfire.Gatherings.Import.ICal} = staged | _]}} =
             Import.stage_detected(page)

    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert {:ok, _job} = Import.queue_import(user, staged, [:events], ["keep_importing"])
    ICalFixtures.run_jobs(staged.dir)
    assert [subscription] = Subscriptions.list(user)

    Agent.update(urls, fn _ -> [] end)
    sync!(subscription)

    assert Agent.get(urls, & &1) == [feed_link]
  end

  test "a Not Modified answer changes nothing, and moves the next fetch", %{
    user: user,
    feed: feed
  } do
    subscription = subscribe!(user)
    before = Subscriptions.data(subscription)

    assert {:ok, :not_modified} = Subscriptions.sync(subscription)

    # asked again with the validator the link gave
    assert Agent.get(feed, & &1.seen) |> hd() |> Enum.member?({"if-none-match", ~s("v1")})

    synced = Subscriptions.get_by_link(user, @link)
    assert Subscriptions.data(synced)["etag"] == before["etag"]
    assert is_binary(Subscriptions.data(synced)["last_fetched"])
    assert DateTime.compare(synced.time_span.has_beginning, DateTime.utc_now()) == :gt
    assert name(@white) =~ "WHITE CHRISTMAS"
  end
end
