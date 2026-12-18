defmodule Bonfire.Gatherings.Import.ICalDedupTest do
  @moduledoc "Importing the same `.ics` file again leaves the same events: those with a link are found by it, the others by their UID, among the importer's events."
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.Import.ICal, as: ICalImport
  alias Bonfire.Gatherings.Test.ICalFixtures

  @link "https://totnescinema.co.uk/03/event/white-christmas-u-1h-59m-matinee-2pm/"

  setup do
    {:ok, user: fake_user!(fake_account!())}
  end

  defp count, do: Repo.aggregate(Event, :count)

  defp already(staged), do: Enum.filter(staged.summary, &(&1.reason =~ "already imported"))

  test "events with a link are not imported twice, and the second staging says so", %{user: user} do
    path = ICalFixtures.totnes_path()
    ICalFixtures.import!(user, path)
    assert count() == 3

    assert {:ok, staged} = ICalImport.stage(path)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert [%{reason: "3 already imported"}] = already(staged)

    ICalFixtures.import!(user, path)
    assert count() == 3
  end

  test "a Facebook event is found again by its URL", %{user: user} do
    # saving the link makes the host a known peer, which may ask it about itself
    Tesla.Mock.mock_global(fn _ -> %Tesla.Env{status: 404, body: ""} end)

    path = ICalFixtures.facebook_path()
    ICalFixtures.import!(user, path)
    assert count() == 1

    assert {:ok, _} =
             Bonfire.Federate.ActivityPub.Peered.get_by_uri(
               "https://www.facebook.com/events/1505472744852621/"
             )

    assert {:ok, staged} = ICalImport.stage(path)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert [%{reason: "1 already imported"}] = already(staged)

    ICalFixtures.import!(user, path)
    assert count() == 1
  end

  test "events with no link are not imported twice either, and another person's events don't count",
       %{user: user} do
    path = ICalFixtures.import_path()
    ICalFixtures.import!(user, path)
    assert count() == 4

    ICalFixtures.import!(user, path)
    assert count() == 4

    # the same file imported by someone else is their own events
    ICalFixtures.import!(fake_user!(fake_account!()), path)
    assert count() == 8
  end

  test "staging doesn't count the events with no link that someone else imported", %{user: user} do
    path = ICalFixtures.import_path()
    ICalFixtures.import!(fake_user!(fake_account!()), path)
    assert count() == 4

    assert {:ok, staged} = ICalImport.stage(path)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert already(staged) == []

    # the importer's own are skipped when importing, and said so in the report
    {:ok, materialized} =
      ICalImport.materialize(staged, [:events], current_user: user)

    assert length(materialized.jobs) == 4
    assert materialized.skipped == []

    ICalFixtures.import!(user, path)
    assert count() == 8

    {:ok, materialized} = ICalImport.materialize(staged, [:events], current_user: user)
    assert materialized.jobs == []
    assert [%{reason: "4 already imported"}] = already(%{summary: materialized.skipped})
  end

  test "an event imported with a link is recorded as coming from it, and is published and edited like one made here",
       %{user: user} do
    ICalFixtures.import!(user, ICalFixtures.totnes_path())

    assert {:ok, %{id: id}} = Bonfire.Federate.ActivityPub.Peered.get_by_uri(@link)

    # the positive first: it went out when it was created
    assert {:ok, object} = ActivityPub.Object.get_cached(pointer: id)
    assert object.data["name"] =~ "WHITE CHRISTMAS"

    event = Repo.get!(Event, id)

    assert {:ok, _} =
             Events.update(user, event, %{post_content: %{name: "WHITE CHRISTMAS, a new name"}})

    assert {:ok, object} = ActivityPub.Object.get_cached(pointer: id)
    assert object.data["name"] =~ "a new name"
  end
end
