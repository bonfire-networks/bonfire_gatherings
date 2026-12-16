defmodule Bonfire.Gatherings.Import.WebPageImportTest do
  @moduledoc "A JSON-LD event of a web page becomes an event of the importer, through the same job as an iCal event."
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Common.Import
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Import.WebPage
  alias Bonfire.Gatherings.Test.ICalFixtures
  alias Bonfire.Gatherings.Test.WebPageFixtures

  @wgt WebPageFixtures.wegottickets_link()
  @meetup WebPageFixtures.meetup_link()
  @ticket_link "https://wegottickets.com/event/726040"

  setup do
    WebPageFixtures.mock_pages(%{
      @wgt => WebPageFixtures.wegottickets_html(),
      @meetup => WebPageFixtures.meetup_html()
    })

    {:ok, user: fake_user!(fake_account!())}
  end

  defp import!(user, link, ticked \\ []) do
    assert {:ok, staged} = Import.stage_archive(:web_page, {:url, link})
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert {:ok, _job} = Import.queue_import(user, staged, [:events], ticked)
    assert Enum.all?(ICalFixtures.run_jobs(staged.dir), &match?({:ok, _}, &1))
    staged
  end

  defp events do
    Event
    |> Repo.all()
    |> Repo.preload([
      :post_content,
      :time_span,
      :created,
      :extra_info,
      primary_geolocation: :geolocation
    ])
    |> Map.new(&{&1.post_content.name, &1})
  end

  test "a WeGotTickets event has its name, start, place and ticket link", %{user: user} do
    import!(user, @wgt)

    assert [{name, event}] = Map.to_list(events())
    # as for any event, the name is stored with its `&` escaped
    assert name ==
             "Late Night Lyrics Xmas Session feat Andy Quick (Land Of The Giants) &amp; Hidden Coves"

    assert event.created.creator_id == user.id
    assert DateTime.compare(event.time_span.has_beginning, ~U[2040-12-16 18:30:00Z]) == :eq
    assert event.primary_geolocation.geolocation.name =~ "Dartington CLASH"
    assert event.primary_geolocation.geolocation.name =~ "Cider Press Centre"
    assert event.extra_info.info["external_participation_url"] == @ticket_link
  end

  test "importing the page twice doesn't duplicate its event", %{user: user} do
    import!(user, @wgt)
    assert Repo.aggregate(Event, :count) == 1

    assert {:ok, staged} = Import.stage_archive(:web_page, {:url, @wgt})
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert Enum.any?(staged.summary, &(&1.reason =~ "1 already imported"))

    import!(user, @wgt)
    assert Repo.aggregate(Event, :count) == 1
  end

  test "a Meetup event has its end, its text and the place with its address", %{user: user} do
    import!(user, @meetup)

    events = events()
    assert map_size(events) == 2

    event = events["AI &amp; Cloud London, February 2040"]
    assert DateTime.compare(event.time_span.has_beginning, ~U[2040-02-03 18:00:00Z]) == :eq
    assert DateTime.compare(event.time_span.has_end, ~U[2040-02-03 20:30:00Z]) == :eq
    assert event.post_content.html_body =~ "Welcome to our February"
    assert event.primary_geolocation.geolocation.name =~ "Just Eat London"
    # the event's own link, as it has no ticket offer
    assert event.extra_info.info["external_participation_url"] ==
             "https://www.meetup.com/cloud-native-london/events/317168747/"
  end

  describe "event_attrs/2" do
    @now ~U[2040-06-01 12:00:00Z]

    test "a cancelled event is skipped" do
      event = %{
        "@type" => "Event",
        "name" => "Off",
        "startDate" => "2040-07-01T18:00:00Z",
        "eventStatus" => "https://schema.org/EventCancelled"
      }

      assert {:skip, :cancelled} = WebPage.event_attrs(event, now: @now)
    end

    test "a date with no time starts at midnight UTC, and an end before the start is no end" do
      event = %{
        "@type" => "Event",
        "name" => "All day",
        "startDate" => "2040-07-01",
        "endDate" => "2040-06-30"
      }

      assert {:ok, %{attrs: %{time_span: time_span}}} = WebPage.event_attrs(event, now: @now)
      assert DateTime.compare(time_span.has_beginning, ~U[2040-07-01 00:00:00Z]) == :eq
      refute Map.get(time_span, :has_end)
    end

    test "a place that is only a name, a string, or a postal address is its text" do
      base = %{"@type" => "Event", "name" => "N", "startDate" => "2040-07-01T18:00:00Z"}

      assert {:ok, %{attrs: %{place: "A hall"}}} =
               WebPage.event_attrs(Map.put(base, "location", "A hall"), now: @now)

      assert {:ok, %{attrs: %{place: "The Hall, 1 High St, Town"}}} =
               WebPage.event_attrs(
                 Map.put(base, "location", %{
                   "name" => "The Hall",
                   "address" => %{"streetAddress" => "1 High St", "addressLocality" => "Town"}
                 }),
                 now: @now
               )
    end

    test "an event with no ticket offer and no url has no link" do
      event = %{"@type" => "Event", "name" => "N", "startDate" => "2040-07-01T18:00:00Z"}

      assert {:ok, %{attrs: attrs, url: nil}} = WebPage.event_attrs(event, now: @now)
      refute Map.get(attrs, :extra_info)
    end
  end
end
