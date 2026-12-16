defmodule Bonfire.Gatherings.Import.ICalImportTest do
  @moduledoc "Importing the picked events of a staged `.ics` file: each one is queued as a job and created as an event of the importer."
  use Bonfire.Gatherings.DataCase, async: true

  import Bonfire.Me.Fake
  alias Bonfire.Common.Import
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Import.ICal, as: ICalImport
  alias Bonfire.Gatherings.Test.ICalFixtures

  setup do
    {:ok, user: fake_user!(fake_account!())}
  end

  defp stage!(path) do
    assert {:ok, staged} = ICalImport.stage(path)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    staged
  end

  defp import!(user, staged) do
    assert {:ok, _job} = Import.queue_import(user, staged, [:events])

    # the jobs each succeeded
    assert Enum.all?(ICalFixtures.run_jobs(staged.dir), &match?({:ok, _}, &1))
  end

  defp events do
    Event
    |> Repo.all()
    |> Repo.preload([:post_content, :time_span, :created, primary_geolocation: :geolocation])
    |> Map.new(&{&1.post_content.name, &1})
  end

  test "the picked events are created as the importer's, with their name, start and place", %{
    user: user
  } do
    import!(user, stage!(ICalFixtures.totnes_path()))

    events = events()
    assert map_size(events) == 3

    event = events["WHITE CHRISTMAS (U) 1h 59m MATINEE 2PM"]
    assert event.created.creator_id == user.id
    assert DateTime.compare(event.time_span.has_beginning, ~U[2040-12-16 14:00:00Z]) == :eq
    assert event.time_span.timezone == "Europe/London"

    assert event.primary_geolocation.geolocation.name ==
             "Totnes Cinema, 27a High St, Totnes, Devon, TQ9 5NP, United Kingdom"
  end

  test "a link as the location is the online address, and a recurring event comes in at its next date",
       %{user: user} do
    import!(user, stage!(ICalFixtures.import_path()))

    events = events()
    # the one with no start and the one that ended long ago aren't imported
    assert events |> Map.keys() |> Enum.sort() ==
             ["Ended a couple of days ago", "Online meetup", "Town hall evening", "Weekly choir"]

    online = events["Online meetup"]
    assert is_nil(online.primary_geolocation)

    assert %{extra_info: %{info: %{"online_address" => "https://meet.example.local/room"}}} =
             Repo.preload(online, :extra_info)

    # its first occurrence that hasn't ended is in the future, on a Tuesday
    next = events["Weekly choir"].time_span.has_beginning
    assert DateTime.compare(next, DateTime.utc_now()) == :gt
    assert Date.day_of_week(next) == 2
  end

  test "an event is only picked when it is importable", %{user: user} do
    staged = stage!(ICalFixtures.totnes_path())

    assert {:error, _} = Import.queue_import(user, staged, [:nope])
    assert events() == %{}
  end
end
