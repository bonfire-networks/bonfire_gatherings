defmodule Bonfire.Gatherings.Import.ICalImageTest do
  @moduledoc "The image an event's `ATTACH` points to comes in as the event's image: a link to where it is, or, when the person ticked \"Download event images\", a file stored here."
  use Bonfire.Gatherings.DataCase, async: false
  use Oban.Testing, repo: Bonfire.Common.Repo

  import Bonfire.Me.Fake
  alias Bonfire.Files.{RemoteMedia, RemoteMediaWorker}
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Test.ICalFixtures

  @link "https://totnescinema.co.uk/03/event/white-christmas-u-1h-59m-matinee-2pm/"
  @image "https://totnescinema.co.uk/03/wp-content/uploads/2026/11/WHITE-XMAS-2.jpg"

  setup do
    {:ok, requests} = Agent.start_link(fn -> [] end)

    # the site serves a small image, and nothing else is reachable
    Tesla.Mock.mock_global(fn %{url: url} ->
      Agent.update(requests, &[url | &1])
      assert String.starts_with?(url, "https://totnescinema.co.uk/")

      %Tesla.Env{
        status: 200,
        headers: [{"content-type", "image/jpeg"}],
        body: File.read!(Bonfire.Files.Simulation.image_with_exif_file().path)
      }
    end)

    user = fake_user!(fake_account!())
    on_exit(fn -> File.rm_rf("data/uploads/#{user.id}") end)

    {:ok, user: user, requests: requests}
  end

  defp image_of_imported_event do
    assert {:ok, %{id: id}} = Bonfire.Federate.ActivityPub.Peered.get_by_uri(@link)
    assert [media] = Event |> Repo.get!(id) |> Repo.preload(:media) |> Map.fetch!(:media)
    media
  end

  test "an event's image stays a link to where it is, and is not downloaded, unless asked for", %{
    user: user,
    requests: requests
  } do
    ICalFixtures.import!(user, ICalFixtures.totnes_path())

    assert %{path: @image, file: nil} = image_of_imported_event()
    assert Agent.get(requests, & &1) == []
  end

  test "an image whose link has an image extension keeps the type that extension gives", %{
    user: user
  } do
    ICalFixtures.import!(user, ICalFixtures.totnes_path())

    assert %{path: @image, media_type: "image/jpeg"} = image_of_imported_event()
  end

  test "an image whose link has no extension still comes in as an image", %{user: user} do
    link = "https://venue.local/events/no-extension-event"
    image = "https://images.venue.local/resize/9f3a2c?auto=format&q=75"
    path = Path.join(System.tmp_dir!(), "no-extension-#{System.unique_integer([:positive])}.ics")

    File.write!(path, """
    BEGIN:VCALENDAR
    VERSION:2.0
    PRODID:-//test//EN
    BEGIN:VEVENT
    DTSTART:20401216T200000Z
    DTEND:20401216T220000Z
    UID:no-extension@venue.local
    SUMMARY:No extension
    URL:#{link}
    ATTACH;FMTTYPE=image/jpeg:#{image}
    END:VEVENT
    END:VCALENDAR
    """)

    on_exit(fn -> File.rm(path) end)
    ICalFixtures.import!(user, path)

    assert {:ok, %{id: id}} = Bonfire.Federate.ActivityPub.Peered.get_by_uri(link)

    assert [%{path: ^image, media_type: "image/" <> _}] =
             Event |> Repo.get!(id) |> Repo.preload(:media) |> Map.fetch!(:media)
  end

  # the jobs of the remote media queue, run one by one as the queue would
  defp run_media_jobs do
    for job <- all_enqueued(worker: RemoteMediaWorker) do
      assert :ok = perform_job(RemoteMediaWorker, job.args)
    end
  end

  test "with the option ticked, each event's image is queued on the remote media queue, with no file until its job runs",
       %{user: user, requests: requests} do
    ICalFixtures.import!(user, ICalFixtures.totnes_path(), ["download_images"])

    # one job for the image of each of the 3 events, for the importing user, and nothing fetched in the import's own job
    jobs = all_enqueued(worker: RemoteMediaWorker)
    assert [%{queue: "remote_media"} | _] = jobs
    assert length(jobs) == 3
    assert Enum.all?(jobs, &(&1.args["user_id"] == user.id))
    assert Agent.get(requests, & &1) == []

    media = image_of_imported_event()
    assert media.id in Enum.map(jobs, & &1.args["media_id"])
    assert media.file == nil
    assert media.path == @image

    run_media_jobs()

    media = image_of_imported_event()
    assert media.file
    assert media.path != @image
    requests = Agent.get(requests, & &1)
    assert length(requests) == 3
    assert @image in requests
  end

  test "with the option unticked, no job is queued and the image's row says it stays a link", %{
    user: user
  } do
    ICalFixtures.import!(user, ICalFixtures.totnes_path())

    refute_enqueued(worker: RemoteMediaWorker)
    assert %{metadata: %{} = metadata, file: nil} = image_of_imported_event()
    assert metadata[RemoteMedia.stays_link_key()] == true
  end
end
