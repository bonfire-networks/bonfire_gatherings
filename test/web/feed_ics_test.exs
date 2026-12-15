defmodule Bonfire.Gatherings.Web.FeedIcsTest do
  @moduledoc "A feed as a calendar to subscribe to (`/feed/:feed_name[/:param]/feed.ics`): the upcoming events of the feed, as an iCalendar file, and nothing else the feed holds."
  use Bonfire.Gatherings.ConnCase, async: false

  alias Bonfire.Gatherings.Events

  @moduletag :ui

  setup do
    account = fake_account!()
    me = fake_user!(account)
    other_account = fake_account!()
    other = fake_user!(other_account)
    {:ok, account: account, me: me, other: other, other_account: other_account}
  end

  defp at(hours), do: DateTime.add(DateTime.utc_now(), hours * 3600, :second)

  defp event!(user, name, boundary \\ "public", starts \\ at(168)) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: boundary,
        event_attrs: %{
          post_content: %{name: name},
          time_span: %{has_beginning: starts, has_end: DateTime.add(starts, 7200, :second)}
        }
      )

    event
  end

  defp summaries(body),
    do: body |> ICal.from_ics() |> Map.fetch!(:events) |> Enum.map(& &1.summary)

  describe "the local feed" do
    test "gives a guest the public upcoming events as a calendar, and no posts", %{me: me} do
      event!(me, "Public meetup")
      event!(me, "Past meetup", "public", at(-30 * 24))
      event!(me, "Instance only meetup", "local")

      {:ok, _} =
        Bonfire.Posts.publish(
          current_user: me,
          post_attrs: %{post_content: %{html_body: "just a post"}},
          boundary: "public"
        )

      conn = get(conn(), "/feed/local/feed.ics")

      assert ["text/calendar" <> _] = get_resp_header(conn, "content-type")
      body = response(conn, 200)

      # the positive first, so an empty calendar cannot pass the refutes
      assert ["Public meetup"] == summaries(body)
      refute body =~ "just a post"
    end

    test "each event names its creator as the organizer, with their profile URL", %{me: me} do
      event!(me, "Public meetup")

      body = conn() |> get("/feed/local/feed.ics") |> response(200)
      unfolded = String.replace(body, "\r\n ", "")

      assert unfolded =~
               ~r/\r\nORGANIZER;CN=[^\r]+:#{Regex.escape(Bonfire.Common.URIs.canonical_url(me))}\r\n/

      refute unfolded =~ "ATTENDEE"
    end

    test "has the headers calendar apps read to name and refresh it", %{me: me} do
      event!(me, "Public meetup")

      body = conn() |> get("/feed/local/feed.ics") |> response(200)

      assert [_, name] = Regex.run(~r/\r\nX-WR-CALNAME:([^\r]+)\r\n/, body)
      # the standard property (RFC 7986), with the same name, for the apps that read it
      assert body =~ "\r\nNAME:#{name}\r\n"
      assert body =~ "REFRESH-INTERVAL;VALUE=DURATION:"
      assert body =~ "X-PUBLISHED-TTL:"
    end

    # Apple Calendar asks for `text/calendar` alone, with no `*/*`
    test "is served to a calendar app that accepts only text/calendar", %{me: me} do
      event!(me, "Public meetup")

      body =
        conn()
        |> put_req_header("accept", "text/calendar")
        |> get("/feed/local/feed.ics")
        |> response(200)

      assert summaries(body) == ["Public meetup"]
    end

    test "with no events is an empty calendar", %{me: _me} do
      body = conn() |> get("/feed/local/feed.ics") |> response(200)
      assert body =~ "BEGIN:VCALENDAR"
      assert [] == summaries(body)
    end
  end

  describe "a signed-in viewer" do
    test "sees the events their boundaries allow, which a guest does not", %{
      me: me,
      other: other,
      other_account: other_account
    } do
      event!(me, "Public meetup")
      event!(me, "Instance only meetup", "local")

      assert ["Public meetup"] ==
               conn() |> get("/feed/local/feed.ics") |> response(200) |> summaries()

      body =
        conn(user: other, account: other_account)
        |> get("/feed/local/feed.ics")
        |> response(200)

      assert ["Instance only meetup", "Public meetup"] == body |> summaries() |> Enum.sort()
    end
  end

  describe "how far back, and how many" do
    # the instance's value, in this test's process only (a `Settings.put` at the instance scope reaches the app config, which outlives the test and leaked into the next)
    defp put_instance!(key, value),
      do: Process.put([:bonfire_gatherings, Bonfire.Gatherings.CalendarFeed, key], value)

    defp local_summaries,
      do: conn() |> get("/feed/local/feed.ics") |> response(200) |> summaries() |> Enum.sort()

    test "holds events that ended in the last 15 days, and not older ones", %{me: me} do
      event!(me, "Ended 10 days ago", "public", at(-10 * 24 - 2))
      event!(me, "Ended 20 days ago", "public", at(-20 * 24 - 2))
      event!(me, "Next week", "public", at(168))

      assert ["Ended 10 days ago", "Next week"] == local_summaries()
    end

    test "reaches as far back as the instance's setting says", %{me: me} do
      event!(me, "Ended 10 days ago", "public", at(-10 * 24 - 2))
      event!(me, "Ended 20 days ago", "public", at(-20 * 24 - 2))
      put_instance!(:past_days, 30)

      assert ["Ended 10 days ago", "Ended 20 days ago"] == local_summaries()
    end

    test "has the soonest events up to the limit setting", %{me: me} do
      event!(me, "First", "public", at(24))
      event!(me, "Second", "public", at(48))
      event!(me, "Third", "public", at(72))
      put_instance!(:limit, 2)

      assert ["First", "Second"] == local_summaries()
    end

    test "fills the limit with upcoming events before past ones", %{me: me} do
      event!(me, "Ended 5 days ago", "public", at(-5 * 24 - 2))
      event!(me, "Ended 2 days ago", "public", at(-2 * 24 - 2))
      event!(me, "Tomorrow", "public", at(24))
      event!(me, "Next week", "public", at(168))
      put_instance!(:limit, 3)

      assert ["Ended 2 days ago", "Next week", "Tomorrow"] == local_summaries()
    end
  end

  describe "the URL a signed-in user subscribes with (FeedController.feed_path/4)" do
    alias Bonfire.UI.Social.FeedController

    test "keeps the ics format and carries the user's token, which a guest's URL does not", %{
      me: me,
      other: other
    } do
      # an event only this instance's users read, so only the token's user sees it
      event!(me, "Instance only meetup", "local")

      guest_path = FeedController.feed_path("ics", :events, %{})
      assert "/feed/events/feed.ics" == guest_path

      path = FeedController.feed_path("ics", :events, %{}, current_user: other)
      assert String.starts_with?(path, "/feed/events/feed.ics?token=")

      assert ["Instance only meetup"] == conn() |> get(path) |> response(200) |> summaries()
      assert [] == conn() |> get(guest_path) |> response(200) |> summaries()
    end

    test "for a person's feed carries a token scoped to that username", %{me: me, other: other} do
      event!(me, "Instance only meetup", "local")
      event!(other, "Their instance only meetup", "local")
      username = me.character.username

      path =
        FeedController.feed_path("ics", :user_activities, %{"username" => username},
          current_user: other
        )

      assert String.starts_with?(path, "/feed/user_activities/#{username}/feed.ics?token=")
      assert ["Instance only meetup"] == conn() |> get(path) |> response(200) |> summaries()

      # the same token on another person's URL gets the guest's answer
      other_url =
        "/feed/user_activities/#{other.character.username}/feed.ics?" <> URI.parse(path).query

      assert [] == conn() |> get(other_url) |> response(200) |> summaries()
    end
  end

  describe "a person's feed" do
    test "gives their events, and not somebody else's", %{me: me, other: other} do
      event!(me, "My meetup")
      event!(other, "Their meetup")

      body =
        conn()
        |> get("/feed/user_activities/#{me.character.username}/feed.ics")
        |> response(200)

      assert ["My meetup"] == summaries(body)
    end
  end
end
