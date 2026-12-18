defmodule Bonfire.Gatherings.Import.SpektrixTest do
  @moduledoc "A venue on Spektrix as an import source: staged from its Spektrix link (or its client name), each showing is an event."
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Common.Import
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Test.ICalFixtures

  @fixtures Path.expand("../fixtures/spektrix", __DIR__)
  @link "https://system.spektrix.com/dartington"
  @image "https://system.spektrix.com/dartington/files/9c9f8364-59ec-4cbe-bbce-105e9c7b7966.jpg"

  setup do
    {:ok, requests} = Agent.start_link(fn -> [] end)
    # the venue's events, as the fixture has them unless a test changes them
    {:ok, events} = Agent.start_link(fn -> File.read!(Path.join(@fixtures, "events.json")) end)

    Tesla.Mock.mock_global(fn %{url: url} ->
      Agent.update(requests, &[url | &1])

      {type, body} =
        cond do
          url =~ "/dartington/api/v3/events" ->
            {"application/json", Agent.get(events, & &1)}

          url =~ "/dartington/api/v3/instances" ->
            {"application/json", File.read!(Path.join(@fixtures, "instances.json"))}

          # the venue's own page, for a link pasted from it
          url == "https://whatson.dartington.org/" ->
            {"text/html", Bonfire.Gatherings.Test.WebPageFixtures.dartington_html()}

          true ->
            {nil, nil}
        end

      if body,
        do: %Tesla.Env{status: 200, headers: [{"content-type", type}], body: body},
        else: %Tesla.Env{status: 404, body: ""}
    end)

    {:ok, user: fake_user!(fake_account!()), requests: requests, events: events}
  end

  defp stage!(input, opts \\ []) do
    assert {:ok, staged} = Import.stage_archive(:spektrix, {:url, input}, opts)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    staged
  end

  # `fields` are the picker's extra fields for this source, as the form sends them (eg. the booking site)
  defp import!(user, staged, fields \\ %{}) do
    assert {:ok, _job} = Import.queue_import(user, staged, [:events], [], fields)
    assert Enum.all?(ICalFixtures.run_jobs(staged.dir), &match?({:ok, _}, &1))
  end

  defp events do
    Event
    |> Repo.all()
    |> Repo.preload([:post_content, :time_span, :media, primary_geolocation: :geolocation])
  end

  test "staged from the venue's link, the events item counts showings, and cancelled ones are left out",
       %{requests: requests} do
    staged = stage!(@link)

    # 3 productions, 4 showings, 1 of them cancelled
    assert [%{key: :events, count: 3, importable?: true}] =
             Enum.map(staged.items, &Map.take(&1, [:key, :count, :importable?]))

    assert Enum.any?(staged.summary, &(&1.reason =~ "1 skipped, cancelled"))

    # one request for the productions and one for the showings
    asked = Agent.get(requests, & &1)
    assert Enum.any?(asked, &(&1 =~ "/dartington/api/v3/events"))
    assert Enum.any?(asked, &(&1 =~ "/dartington/api/v3/instances"))
    assert staged.link == @link
  end

  describe "staged from a venue's own page" do
    @page "https://whatson.dartington.org/"

    # what unfurl read from the pasted page, as `Import.detect_link/2` hands it to every match (`page_unfurled`)
    defp page_unfurled! do
      assert {:ok, [_ | _] = matches} = Import.detect_link(@page)

      on_exit(fn ->
        for %{body_path: path} when is_binary(path) <- matches, do: File.rm_rf(Path.dirname(path))
      end)

      assert %{page_unfurled: page_unfurled} = Enum.find(matches, &(&1.source == :spektrix))
      page_unfurled
    end

    test "the first booking page it links gives the booking site, for the picker to show" do
      page_unfurled = page_unfurled!()

      assert %{booking_site: "https://ticket.dartington.org"} =
               stage!(@link, page_unfurled: page_unfurled)
    end

    test "a page with no booking page link gives no booking site" do
      page_unfurled = %{links: ["https://www.dartington.org/food/white-hart"], images: []}

      refute Map.has_key?(stage!(@link, page_unfurled: page_unfurled), :booking_site)
      refute Map.has_key?(stage!(@link), :booking_site)
    end
  end

  test "the client's name alone stages the same venue" do
    assert [%{count: 3}] = stage!("dartington").items
  end

  test "a showing is an event, with its production's name, text, place and image, from its start for its duration",
       %{user: user} do
    import!(user, stage!(@link))

    events = events()
    assert length(events) == 3

    doctor = Enum.filter(events, &(&1.post_content.name == "American Doctor [18]"))
    # two showings of one production are two events
    assert length(doctor) == 2

    first =
      Enum.find(
        doctor,
        &(DateTime.compare(&1.time_span.has_beginning, ~U[2040-01-10 17:00:00Z]) == :eq)
      )

    assert DateTime.diff(first.time_span.has_end, first.time_span.has_beginning, :minute) == 90
    assert first.post_content.html_body =~ "Poh Si Teng"
    assert first.primary_geolocation.geolocation.name == "Barn Cinema"
    assert [%{path: @image}] = first.media
  end

  # name => the participation links of its showings
  defp links do
    events()
    |> Repo.preload(:extra_info)
    |> Enum.group_by(
      & &1.post_content.name,
      &((&1.extra_info && &1.extra_info.info) || %{})["external_participation_url"]
    )
  end

  @doctor "American Doctor [18]"
  @behemoth "Behemoth! [15]"

  test "an event whose venue gave a web address has it as its showings' link", %{
    user: user,
    events: events
  } do
    Agent.update(events, fn body ->
      body
      |> Jason.decode!()
      |> Enum.map(
        &if(&1["name"] == @behemoth,
          do: %{&1 | "webUrl" => "https://dartington.example.local/behemoth"},
          else: &1
        )
      )
      |> Jason.encode!()
    end)

    import!(user, stage!(@link))

    assert %{@behemoth => ["https://dartington.example.local/behemoth"], @doctor => [nil, nil]} =
             links()
  end

  test "with a booking site, a showing's link goes to booking that showing, one for each", %{
    user: user
  } do
    import!(user, stage!(@link), %{"booking_site" => "https://ticket.dartington.org/"})

    assert %{@doctor => doctor_links, @behemoth => [behemoth_link]} = links()

    assert Enum.sort(doctor_links) == [
             "https://ticket.dartington.org/ChooseSeats/1598259ADBSQKHVBNGQHGNKCHJBQSQNMT",
             "https://ticket.dartington.org/ChooseSeats/1598459AQMVKHRCTDQKLTVSQQRMLGLNKL"
           ]

    assert behemoth_link == "https://ticket.dartington.org/ChooseSeats/1700001ABEHEMOTHONE"
  end

  test "with no web address and no booking site, a showing has no link", %{user: user} do
    import!(user, stage!(@link))
    assert Enum.all?(Map.values(links()), fn list -> Enum.all?(list, &is_nil/1) end)
  end

  test "a booking site that isn't a web address is refused when importing, and nothing is queued",
       %{
         user: user
       } do
    assert {:error, _} =
             Import.import_staged(user, stage!(@link),
               only: [:events],
               booking_site: "not a site"
             )

    assert events() == []
  end

  test "a booking site given when staging has no effect: it is asked at import", %{user: user} do
    import!(user, stage!(@link, booking_site: "https://ticket.dartington.org"))
    assert Enum.all?(Map.values(links()), fn list -> Enum.all?(list, &is_nil/1) end)
  end

  test "a web address of the venue wins over the booking site", %{user: user, events: events} do
    Agent.update(events, fn body ->
      body
      |> Jason.decode!()
      |> Enum.map(
        &if(&1["name"] == @behemoth,
          do: %{&1 | "webUrl" => "https://dartington.example.local/behemoth"},
          else: &1
        )
      )
      |> Jason.encode!()
    end)

    import!(user, stage!(@link), %{"booking_site" => "https://ticket.dartington.org"})

    assert %{@behemoth => ["https://dartington.example.local/behemoth"], @doctor => [_, _]} =
             links()

    assert Enum.all?(links()[@doctor], &(&1 =~ "https://ticket.dartington.org/ChooseSeats/"))
  end

  test "importing the venue again doesn't duplicate its showings", %{user: user} do
    import!(user, stage!(@link))
    assert length(events()) == 3

    again = stage!(@link)
    import!(user, again)
    assert length(events()) == 3
  end
end
