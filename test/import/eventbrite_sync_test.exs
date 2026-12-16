defmodule Bonfire.Gatherings.Import.EventbriteSyncTest do
  @moduledoc "A kept Eventbrite link is fetched again: an event that moved is updated, one that is gone is hidden, a new one comes in."
  # `@moduletag :backend` comes with this case
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Common.Import
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Test.ICalFixtures
  alias Bonfire.Social.Import.Subscriptions

  @fixtures Path.expand("../fixtures/eventbrite", __DIR__)
  @organiser "120785975457"
  @link "https://www.eventbrite.co.uk/o/the-white-haus-#{@organiser}"
  @party "https://www.eventbrite.com/e/nye-2026-the-white-haus-tickets-2006655642043"
  @lesson "https://www.eventbrite.com/e/online-dj-lesson-tickets-2006655642044"
  @new "https://www.eventbrite.com/e/brand-new-night-tickets-2006655642099"

  setup do
    {:ok, feed} =
      Agent.start_link(fn ->
        %{
          page1: File.read!(Path.join(@fixtures, "page1.json")),
          page2: File.read!(Path.join(@fixtures, "page2.json"))
        }
      end)

    Tesla.Mock.mock_global(fn %{url: url} ->
      state = Agent.get(feed, & &1)

      cond do
        not (url =~ "/api/v3/organizers/#{@organiser}/events/") ->
          %Tesla.Env{status: 404, body: ""}

        url =~ "page=2" ->
          json(state.page2)

        true ->
          json(state.page1)
      end
    end)

    {:ok, user: fake_user!(fake_account!()), other: fake_user!(fake_account!()), feed: feed}
  end

  defp json(body),
    do: %Tesla.Env{status: 200, headers: [{"content-type", "application/json"}], body: body}

  # the first page's events, edited by `fun` (each as a map), and the second page's with `extra` added
  defp serve(feed, fun, extra) do
    page1 =
      Path.join(@fixtures, "page1.json")
      |> File.read!()
      |> Jason.decode!()
      |> Map.update!("events", fn events -> events |> Enum.map(fun) |> Enum.reject(&is_nil/1) end)
      |> Jason.encode!()

    page2 =
      Path.join(@fixtures, "page2.json")
      |> File.read!()
      |> Jason.decode!()
      |> Map.update!("events", &(&1 ++ extra))
      |> Jason.encode!()

    Agent.update(feed, &%{&1 | page1: page1, page2: page2})
  end

  defp subscribe!(user) do
    assert {:ok, staged} = Import.stage_archive(:eventbrite, {:url, @link})
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert {:ok, _job} = Import.queue_import(user, staged, [:events], ["keep_importing"])
    ICalFixtures.run_jobs(staged.dir)
    assert [subscription] = Subscriptions.list(user)
    subscription
  end

  defp sync!(subscription) do
    assert {:ok, %{dir: dir}} = Subscriptions.sync(subscription)
    on_exit(fn -> File.rm_rf(dir) end)
    ICalFixtures.run_jobs(dir)
  end

  defp event_at(url) do
    Event
    |> Repo.all()
    |> Repo.preload([:post_content, :time_span, :extra_info])
    |> Enum.find(&(&1.extra_info && &1.extra_info.info["external_participation_url"] == url))
  end

  test "an event that moved is updated, one that is gone is hidden, and a new one is imported", %{
    user: user,
    other: other,
    feed: feed
  } do
    subscription = subscribe!(user)
    assert Bonfire.Boundaries.can?(other, :read, event_at(@lesson))

    new = new_event()

    serve(
      feed,
      fn
        %{"url" => @party} = e ->
          %{
            e
            | "start" => %{
                "timezone" => "Europe/London",
                "utc" => "2040-07-14T20:30:00Z",
                "local" => "2040-07-14T21:30:00"
              },
              "changed" => "2040-01-01T10:00:00Z"
          }

        %{"url" => @lesson} ->
          nil

        e ->
          e
      end,
      [new]
    )

    sync!(subscription)

    assert DateTime.compare(event_at(@party).time_span.has_beginning, ~U[2040-07-14 20:30:00Z]) ==
             :eq

    refute Bonfire.Boundaries.can?(other, :read, event_at(@lesson))
    assert event_at(@new).post_content.name == "Brand New Night"
  end

  test "syncing again with nothing changed leaves the events as they are", %{
    user: user,
    feed: feed
  } do
    subscription = subscribe!(user)
    before = event_at(@party)

    serve(feed, & &1, [])
    sync!(subscription)

    assert event_at(@party).time_span.has_beginning == before.time_span.has_beginning
    assert length(Repo.all(Event)) == 4
  end

  # a new event, as the second page's one with another name, link and day
  defp new_event do
    Path.join(@fixtures, "page2.json")
    |> File.read!()
    |> Jason.decode!()
    |> Map.fetch!("events")
    |> hd()
    |> Map.merge(%{
      "id" => "2006655642099",
      "url" => @new,
      "name" => %{"text" => "Brand New Night", "html" => "Brand New Night"},
      "start" => %{
        "timezone" => "Europe/London",
        "utc" => "2040-10-12T19:00:00Z",
        "local" => "2040-10-12T20:00:00"
      },
      "end" => %{
        "timezone" => "Europe/London",
        "utc" => "2040-10-13T01:00:00Z",
        "local" => "2040-10-13T02:00:00"
      }
    })
  end
end
