defmodule Bonfire.Gatherings.Import.EventbriteTest do
  @moduledoc "An Eventbrite organiser as an import source: staged from its link or id, each of its upcoming events is an event."
  # `@moduletag :backend` comes with this case
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Common.Import
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Test.ICalFixtures

  @fixtures Path.expand("../fixtures/eventbrite", __DIR__)
  @organiser "120785975457"
  @link "https://www.eventbrite.co.uk/o/the-white-haus-#{@organiser}"
  @image "https://img.evbuc.com/https%3A%2F%2Fcdn.evbuc.com%2Fimages%2F1199713270%2F2987273473426%2F1%2Foriginal.20261213-172644?auto=format%2Ccompress&q=75&sharp=10&s=11af451b45cad3e8a9aabc5897cb785f"

  setup do
    {:ok, requests} = Agent.start_link(fn -> [] end)
    # what the website's API answers, as `{status, content type, body}`
    {:ok, answer} = Agent.start_link(fn -> nil end)
    # the organiser's name, as its own endpoint gives it (none: the endpoint doesn't answer)
    {:ok, organiser} = Agent.start_link(fn -> nil end)

    Tesla.Mock.mock_global(fn %{url: url} ->
      Agent.update(requests, &[url | &1])

      case Agent.get(answer, & &1) do
        {status, type, body} ->
          %Tesla.Env{status: status, headers: [{"content-type", type}], body: body}

        nil ->
          cond do
            url =~ "/api/v3/organizers/#{@organiser}/events/" ->
              page = if url =~ "page=2", do: "page2.json", else: "page1.json"

              %Tesla.Env{
                status: 200,
                headers: [{"content-type", "application/json"}],
                body: File.read!(Path.join(@fixtures, page))
              }

            # the organiser itself, when a test gives it a name
            url == "https://www.eventbrite.com/api/v3/organizers/#{@organiser}/" and
                is_binary(Agent.get(organiser, & &1)) ->
              %Tesla.Env{
                status: 200,
                headers: [{"content-type", "application/json"}],
                body: Jason.encode!(%{"name" => Agent.get(organiser, & &1), "id" => @organiser})
              }

            true ->
              %Tesla.Env{status: 404, body: ""}
          end
      end
    end)

    {:ok,
     user: fake_user!(fake_account!()), requests: requests, answer: answer, organiser: organiser}
  end

  # the pages of events asked for, not the organiser's own
  defp asked_events(requests), do: Enum.filter(Agent.get(requests, & &1), &(&1 =~ "/events/"))

  defp stage!(input, opts \\ []) do
    assert {:ok, staged} = Import.stage_archive(:eventbrite, {:url, input}, opts)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    staged
  end

  defp import!(user, staged) do
    assert {:ok, _job} = Import.queue_import(user, staged, [:events], [])
    assert Enum.all?(ICalFixtures.run_jobs(staged.dir), &match?({:ok, _}, &1))
  end

  defp events do
    Event
    |> Repo.all()
    |> Repo.preload([
      :post_content,
      :time_span,
      :media,
      :extra_info,
      primary_geolocation: :geolocation
    ])
  end

  defp named(name), do: Enum.find(events(), &(&1.post_content.name == name))

  test "staged from the organiser's link, the events item counts the events of both pages", %{
    requests: requests
  } do
    assert [%{key: :events, count: 4, importable?: true}] =
             Enum.map(stage!(@link).items, &Map.take(&1, [:key, :count, :importable?]))

    asked = asked_events(requests)
    assert length(asked) == 2

    assert Enum.all?(
             asked,
             &(&1 =~ "https://www.eventbrite.com/api/v3/organizers/#{@organiser}/events/")
           )

    assert Enum.any?(asked, &(&1 =~ "page=2"))
  end

  test "the organiser's own endpoint gives the staged name", %{organiser: organiser} do
    Agent.update(organiser, fn _ -> "Devon Rural Skills Trust" end)

    assert %{name: "Devon Rural Skills Trust"} = stage!(@link)
  end

  test "the organiser's endpoint failing still stages the events, with no name" do
    staged = stage!(@link)

    assert [%{key: :events, count: 4}] = Enum.map(staged.items, &Map.take(&1, [:key, :count]))
    refute Map.has_key?(staged, :name)
  end

  test "with the most pages set to 1, only the first page is staged", %{requests: requests} do
    Process.put([:bonfire_gatherings, Bonfire.Gatherings.Import.Eventbrite, :max_pages], 1)

    assert [%{key: :events, count: 3}] = stage!(@link).items
    assert [_one] = asked_events(requests)
  end

  test "staged from the link with no name, or from the organiser's id alone, the same events are counted" do
    assert [%{count: 4}] = stage!("https://www.eventbrite.com/o/#{@organiser}").items
    assert [%{count: 4}] = stage!(@organiser).items
  end

  test "an event has its name, text, start and end in their time zone, place and link", %{
    user: user
  } do
    import!(user, stage!(@link))

    assert length(events()) == 4

    party = named("NYE 2026 @ THE WHITE HAUS")
    assert party.post_content.html_body =~ "Ring in 2027"
    # 20:00 in London in July
    assert DateTime.compare(party.time_span.has_beginning, ~U[2040-07-14 19:00:00Z]) == :eq
    assert DateTime.compare(party.time_span.has_end, ~U[2040-07-15 02:00:00Z]) == :eq
    assert party.time_span.timezone == "Europe/London"
    assert party.primary_geolocation.geolocation.name == "Crossway, Totnes TQ9 5AB"

    assert party.extra_info.info["external_participation_url"] ==
             "https://www.eventbrite.com/e/nye-2026-the-white-haus-tickets-2006655642043"

    assert [%{path: @image}] = party.media
    assert named("Second Page Party")
  end

  test "an online event has no place, and one with no end has none", %{user: user} do
    import!(user, stage!(@link))

    online = named("Online DJ Lesson")
    assert is_nil(online.primary_geolocation)
    assert online.post_content.html_body =~ "Learn to"

    assert online.extra_info.info["external_participation_url"] ==
             "https://www.eventbrite.com/e/online-dj-lesson-tickets-2006655642044"

    assert is_nil(named("Late Night Open Decks").time_span.has_end)
  end

  test "importing the organiser again doesn't duplicate its events", %{user: user} do
    import!(user, stage!(@link))
    assert length(events()) == 4

    import!(user, stage!(@link))
    assert length(events()) == 4
  end

  test "an answer that isn't the expected JSON is an error that says so, and imports nothing", %{
    answer: answer
  } do
    for answered <- [
          {403, "application/json", ~s({"error":"forbidden"})},
          {200, "text/html", "<html><body>Just a moment...</body></html>"}
        ] do
      Agent.update(answer, fn _ -> answered end)

      assert {:error, message} = Import.stage_archive(:eventbrite, {:url, @link}, [])
      assert message =~ "Eventbrite didn't answer as expected"
    end

    assert events() == []
  end

  test "a link that isn't an Eventbrite organiser is refused" do
    assert {:error, _} =
             Import.stage_archive(:eventbrite, {:url, "https://example.com/o/#{@organiser}"}, [])

    assert {:error, _} =
             Import.stage_archive(
               :eventbrite,
               {:url, "https://www.eventbrite.com/e/some-event-123"},
               []
             )
  end
end
