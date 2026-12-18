defmodule Bonfire.Gatherings.Test.ICalFixtures do
  @moduledoc "The `.ics` files the import tests use, in `test/fixtures`."

  @dir Path.expand("../fixtures", __DIR__)

  @doc "The path of the Totnes cinema feed's subset: 3 events with a `URL`, all in the future."
  def totnes_path, do: Path.join(@dir, "totnes_cinema_subset.ics")

  @doc "The path of a real Facebook export of a public event (one event, with a link, no image), in the future."
  def facebook_path, do: Path.join(@dir, "facebook_event.ics")

  @doc "The path of a calendar with one event in the future, whose image is at `image` (in the system temp dir, removed when the test ends)."
  def image_path(image) do
    path = Path.join(System.tmp_dir!(), "image-#{System.unique_integer([:positive])}.ics")

    File.write!(path, """
    BEGIN:VCALENDAR
    VERSION:2.0
    PRODID:-//test//EN
    BEGIN:VEVENT
    DTSTART:20401216T200000Z
    DTEND:20401216T220000Z
    UID:image-#{System.unique_integer([:positive])}@venue.local
    SUMMARY:An event with an image
    URL:https://venue.local/events/#{System.unique_integer([:positive])}
    ATTACH;FMTTYPE=image/jpeg:#{image}
    END:VEVENT
    END:VCALENDAR
    """)

    ExUnit.Callbacks.on_exit(fn -> File.rm(path) end)
    path
  end

  @doc "The file's path, with the placeholders for the event that ended two days ago filled in, so it never ages. The copy is in the system temp dir and is removed when the test ends."
  def import_path do
    ended = DateTime.add(DateTime.utc_now(), -2, :day)

    content =
      @dir
      |> Path.join("import.ics")
      |> File.read!()
      |> String.replace("__RECENT_START__", stamp(DateTime.add(ended, -2, :hour)))
      |> String.replace("__RECENT_END__", stamp(ended))

    path = Path.join(System.tmp_dir!(), "import-#{System.unique_integer([:positive])}.ics")
    File.write!(path, content)
    ExUnit.Callbacks.on_exit(fn -> File.rm(path) end)
    path
  end

  @doc "Stages the file at `path` and imports all its events as `user` (with the options `ticked`), running the jobs. Returns the staged import, which is removed when the test ends."
  def import!(user, path, ticked \\ []) do
    {:ok, staged} = Bonfire.Gatherings.Import.ICal.stage(path)
    ExUnit.Callbacks.on_exit(fn -> File.rm_rf(staged.dir) end)

    {:ok, _job} = Bonfire.Common.Import.queue_import(user, staged, [:events], ticked)

    for result <- run_jobs(staged.dir), do: {:ok, _} = result
    staged
  end

  @doc "Runs the import jobs queued for the staged `dir`: the one preparing the import, then one per event. Returns the result of each event's job. In Oban's inline mode they already ran when queued, and this returns `[]`."
  def run_jobs(dir) do
    enqueued = fn ->
      Oban.Testing.all_enqueued(
        repo: Bonfire.Common.Repo,
        prefix: false,
        worker: Bonfire.Common.Import
      )
      |> Enum.filter(&(&1.args["dir"] == dir))
      |> Enum.reverse()
    end

    for %{args: %{"op" => "import_materialize"}} = job <- enqueued.() do
      :ok = Bonfire.Common.Import.perform(job)
    end

    for %{args: %{"op" => "ical_event_import"}} = job <- enqueued.() do
      Bonfire.Common.Import.perform(job)
    end
  end

  defp stamp(datetime), do: Calendar.strftime(datetime, "%Y%m%dT%H%M%SZ")
end
