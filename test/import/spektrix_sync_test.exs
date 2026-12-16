defmodule Bonfire.Gatherings.Import.SpektrixSyncTest do
  @moduledoc "A kept Spektrix link is fetched again: a showing that moved is updated, one that was cancelled is hidden, a new one comes in."
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Common.Import
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Test.ICalFixtures
  alias Bonfire.Social.Import.Subscriptions

  @fixtures Path.expand("../fixtures/spektrix", __DIR__)
  @link "https://system.spektrix.com/dartington"
  @doctor_1 "1598259ADBSQKHVBNGQHGNKCHJBQSQNMT"
  @behemoth "1700001ABEHEMOTHONE"

  setup do
    {:ok, feed} =
      Agent.start_link(fn ->
        %{
          events: File.read!(Path.join(@fixtures, "events.json")),
          instances: File.read!(Path.join(@fixtures, "instances.json"))
        }
      end)

    Tesla.Mock.mock_global(fn %{url: url} ->
      state = Agent.get(feed, & &1)

      cond do
        url =~ "/api/v3/events" -> json(state.events)
        url =~ "/api/v3/instances" -> json(state.instances)
        true -> %Tesla.Env{status: 404, body: ""}
      end
    end)

    {:ok, user: fake_user!(fake_account!()), other: fake_user!(fake_account!()), feed: feed}
  end

  defp json(body),
    do: %Tesla.Env{status: 200, headers: [{"content-type", "application/json"}], body: body}

  # the showings, edited by `fun` (each as a map), and added to by `extra`
  defp serve(feed, fun, extra \\ []) do
    instances =
      Path.join(@fixtures, "instances.json")
      |> File.read!()
      |> Jason.decode!()
      |> Enum.map(fun)
      |> Kernel.++(extra)
      |> Jason.encode!()

    Agent.update(feed, &%{&1 | instances: instances})
  end

  defp subscribe!(user) do
    assert {:ok, staged} = Import.stage_archive(:spektrix, {:url, @link})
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

  defp showing(id) do
    uid = "https://system.spektrix.com/dartington/api/v3/instances/#{id}"

    Event
    |> Repo.all()
    |> Repo.preload([:post_content, :time_span, :extra_info])
    |> Enum.find(&(&1.extra_info && &1.extra_info.info["ical_uid"] == uid))
  end

  test "the booking site asked at import is kept with the source, and a sync's new showing gets its link",
       %{
         user: user,
         feed: feed
       } do
    assert {:ok, staged} = Import.stage_archive(:spektrix, {:url, @link})
    on_exit(fn -> File.rm_rf(staged.dir) end)

    assert {:ok, _job} =
             Import.queue_import(user, staged, [:events], ["keep_importing"], %{
               "booking_site" => "https://tickets.example.local"
             })

    ICalFixtures.run_jobs(staged.dir)
    assert [subscription] = Subscriptions.list(user)

    assert [
             %{
               "source" => "spektrix",
               "options" => %{"booking_site" => "https://tickets.example.local"}
             }
           ] =
             Subscriptions.sources(subscription)

    assert showing(@doctor_1).extra_info.info["external_participation_url"] ==
             "https://tickets.example.local/ChooseSeats/#{@doctor_1}"

    serve(
      feed,
      fn
        %{"id" => @doctor_1} = i ->
          %{i | "startUtc" => "2040-01-10T18:30:00", "start" => "2040-01-10T18:30:00"}

        i ->
          i
      end,
      [
        %{
          "id" => "1700003ANEWSHOWING",
          "event" => %{"id" => "888199AKSKVBCNBGQRMVCJLTKQCDKQHMD"},
          "start" => "2040-01-15T20:00:00",
          "startUtc" => "2040-01-15T20:00:00",
          "cancelled" => false
        }
      ]
    )

    sync!(subscription)

    moved = showing(@doctor_1)
    assert DateTime.compare(moved.time_span.has_beginning, ~U[2040-01-10 18:30:00Z]) == :eq

    assert moved.extra_info.info["external_participation_url"] ==
             "https://tickets.example.local/ChooseSeats/#{@doctor_1}"

    assert showing("1700003ANEWSHOWING").extra_info.info["external_participation_url"] ==
             "https://tickets.example.local/ChooseSeats/1700003ANEWSHOWING"
  end

  test "a showing that moved is updated, one cancelled is hidden, and a new one is imported", %{
    user: user,
    other: other,
    feed: feed
  } do
    subscription = subscribe!(user)
    assert Bonfire.Boundaries.can?(other, :read, showing(@behemoth))

    serve(
      feed,
      fn
        %{"id" => @doctor_1} = i ->
          %{i | "startUtc" => "2040-01-10T18:30:00", "start" => "2040-01-10T18:30:00"}

        %{"id" => @behemoth} = i ->
          %{i | "cancelled" => true}

        i ->
          i
      end,
      [
        %{
          "id" => "1700003ANEWSHOWING",
          "event" => %{"id" => "888199AKSKVBCNBGQRMVCJLTKQCDKQHMD"},
          "start" => "2040-01-15T20:00:00",
          "startUtc" => "2040-01-15T20:00:00",
          "cancelled" => false
        }
      ]
    )

    sync!(subscription)

    assert DateTime.compare(showing(@doctor_1).time_span.has_beginning, ~U[2040-01-10 18:30:00Z]) ==
             :eq

    refute Bonfire.Boundaries.can?(other, :read, showing(@behemoth))
    assert showing("1700003ANEWSHOWING").post_content.name == "Behemoth! [15]"
  end
end
