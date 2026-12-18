defmodule Bonfire.Gatherings.Import.ICalStageTest do
  @moduledoc "Staging an `.ics` file: what it offers and what it leaves out, before anything is imported."
  # `@moduletag :backend` comes with this case
  use Bonfire.Gatherings.DataCase, async: true

  alias Bonfire.Gatherings.Import.ICal, as: ICalImport
  alias Bonfire.Gatherings.Test.ICalFixtures

  defp stage!(path) do
    assert {:ok, staged} = ICalImport.stage(path)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    staged
  end

  defp reasons(staged), do: Enum.map(staged.summary, & &1.reason)

  test "the calendar is a source a file can be staged from, found among the extensions" do
    assert Bonfire.Common.Import.archive_sources()[:ical] == ICalImport
    assert Bonfire.Common.Import.archive_source("ical") == ICalImport
  end

  test "a feed's events are one importable item, with nothing left out" do
    staged = stage!(ICalFixtures.totnes_path())

    assert staged.source == ICalImport
    assert [%{key: :events, count: 3, importable?: true}] = staged.items
    assert staged.summary == []
  end

  describe "the calendar's name" do
    defp named_path(name_line) do
      path = Path.join(System.tmp_dir!(), "named-#{System.unique_integer([:positive])}.ics")

      File.write!(path, """
      BEGIN:VCALENDAR
      VERSION:2.0
      PRODID:-//test//EN
      #{name_line}
      BEGIN:VEVENT
      DTSTART:20401216T200000Z
      DTEND:20401216T220000Z
      UID:named-#{System.unique_integer([:positive])}@venue.local
      SUMMARY:An event
      END:VEVENT
      END:VCALENDAR
      """)

      on_exit(fn -> File.rm(path) end)
      path
    end

    test "X-WR-CALNAME is the staged name, unescaped" do
      assert %{name: "THH opening times, events & food"} =
               stage!(named_path("X-WR-CALNAME:THH opening times\\, events & food"))

      assert %{name: "Totnes Cinema"} = stage!(ICalFixtures.totnes_path())
    end

    test "a calendar without one stages no name" do
      refute Map.has_key?(stage!(named_path("")), :name)
      refute Map.has_key?(stage!(named_path("X-WR-CALNAME:   ")), :name)
    end
  end

  test "a Facebook export is one event, with no image to download" do
    staged = stage!(ICalFixtures.facebook_path())

    assert [%{key: :events, count: 1, importable?: true} = item] = staged.items
    assert item.options == []
  end

  test "events with no start, ended long ago and recurring ones are told in the summary" do
    staged = stage!(ICalFixtures.import_path())

    # the two online/place events, the one that ended within the days kept, and the weekly one
    assert [%{key: :events, count: 4, importable?: true}] = staged.items

    reasons = reasons(staged)
    assert Enum.any?(reasons, &(&1 =~ "1 skipped" and &1 =~ "no start"))
    assert Enum.any?(reasons, &(&1 =~ "1 skipped" and &1 =~ "ended more than 15 days ago"))
    assert Enum.any?(reasons, &(&1 =~ "1 recurring event is imported as its next date only"))
  end

  test "downloading the images is offered, off by default, only when the events have images" do
    assert [%{options: [%{key: :download_images, default: false}]}] =
             stage!(ICalFixtures.totnes_path()).items

    assert [item] = stage!(ICalFixtures.import_path()).items
    assert item[:options] in [nil, []]
  end

  describe "an image on a host whose links expire" do
    test "has downloading the images ticked" do
      assert [%{options: [%{key: :download_images, default: true}]}] =
               stage!(ICalFixtures.image_path("https://scontent.xx.fbcdn.net/v/t39/event.jpg")).items
    end

    test "on any other host leaves it unticked" do
      assert [%{options: [%{key: :download_images, default: false}]}] =
               stage!(ICalFixtures.image_path("https://totnescinema.co.uk/wp-content/event.jpg")).items
    end

    test "on any other host starts ticked when the presets keep a copy of public images" do
      Process.put([:bonfire_files, Bonfire.Files.RemoteMediaPresets, :preset], :all)

      assert [%{options: [%{key: :download_images, default: true}]}] =
               stage!(ICalFixtures.image_path("https://totnescinema.co.uk/wp-content/event.jpg")).items
    end

    test "on any other host starts unticked when the presets load public images from their origin" do
      Process.put([:bonfire_files, Bonfire.Files.RemoteMediaPresets, :preset], :origin)

      assert [%{options: [%{key: :download_images, default: false}]}] =
               stage!(ICalFixtures.image_path("https://totnescinema.co.uk/wp-content/event.jpg")).items
    end

    test "with the list of hosts emptied leaves it unticked" do
      Process.put([:bonfire_gatherings, ICalImport, :expiring_image_hosts], [])

      assert [%{options: [%{key: :download_images, default: false}]}] =
               stage!(ICalFixtures.image_path("https://scontent.xx.fbcdn.net/v/t39/event.jpg")).items
    end
  end

  test "a file that isn't a calendar is an error, not an empty import" do
    path = Path.join(System.tmp_dir!(), "not-ical-#{System.unique_integer([:positive])}.ics")
    File.write!(path, "this is not a calendar")
    on_exit(fn -> File.rm(path) end)

    assert {:error, _} = ICalImport.stage(path)
  end
end
