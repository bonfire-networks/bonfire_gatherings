defmodule Bonfire.Gatherings.ICalImportUITest do
  @moduledoc "A person picks \"Calendar (iCal)\" as the import type in the import settings, uploads an `.ics` file, sees how many events it holds, imports, and finds them on the events page."
  use Bonfire.Gatherings.ConnCase, async: false
  use Oban.Testing, repo: Bonfire.Common.Repo

  alias Bonfire.Common.Import
  require Bonfire.Common.Config
  alias Bonfire.Gatherings.Test.ICalFixtures

  # the upload form, the only multipart one on the page
  @import_form "form[enctype='multipart/form-data']"
  @archive_form "#archive_import_form"

  setup do
    # the archive import types are offered only when federating
    Process.put(:federating, true)

    account = fake_account!()
    me = fake_user!(account)
    {:ok, conn: conn(user: me, account: account)}
  end

  defp run_jobs(op),
    do: for(job <- all_enqueued(worker: Import), job.args["op"] == op, do: Import.perform(job))

  test "an .ics file is staged, its events are listed, and importing them puts them on the events page",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/settings/user/import")

    assert has_element?(view, "#{@import_form} select option[value=ical]", "Calendar (iCal)")

    view |> form(@import_form, %{"type" => "ical"}) |> render_change()

    view
    |> file_input(@import_form, :file, [
      %{
        name: "events.ics",
        content: File.read!(ICalFixtures.totnes_path()),
        type: "text/calendar"
      }
    ])
    |> render_upload("events.ics")

    # staging reads the file in the background
    assert render_async(view) =~ "What to import"
    assert has_element?(view, "#{@archive_form} input[type=checkbox][value=events][checked]")
    assert has_element?(view, "#{@archive_form} label", "Events (3)")

    view |> form(@archive_form) |> render_submit(%{"keys" => ["events"]})

    run_jobs("import_materialize")
    run_jobs("ical_event_import")

    {:ok, _view, html} = live(conn, "/events")
    # tests list 2 events a page, earliest first
    assert html =~ "WHITE CHRISTMAS"
    assert html =~ "WHISPERS IN THE WOODS"
  end

  test "downloading the images is ticked for a calendar whose images are on a host whose links expire, not for another",
       %{conn: conn} do
    stage = fn image ->
      {:ok, view, _html} = live(conn, "/settings/user/import")
      view |> form(@import_form, %{"type" => "ical"}) |> render_change()

      view
      |> file_input(@import_form, :file, [
        %{
          name: "events.ics",
          content: File.read!(ICalFixtures.image_path(image)),
          type: "text/calendar"
        }
      ])
      |> render_upload("events.ics")

      assert render_async(view) =~ "What to import"
      view
    end

    option = "#{@archive_form} input[type=checkbox][value=download_images]"

    assert has_element?(
             stage.("https://scontent.xx.fbcdn.net/v/t39/event.jpg"),
             option <> "[checked]"
           )

    other = stage.("https://totnescinema.co.uk/wp-content/event.jpg")
    assert has_element?(other, option)
    refute has_element?(other, option <> "[checked]")
  end

  test "with no type picked the link tab is there, to detect the type from the link, but no booking site field",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/settings/user/import")

    assert has_element?(view, "#{@import_form} [role=tab]", "Upload")
    assert has_element?(view, "#{@import_form} [role=tab]", "Link")
    assert has_element?(view, "#{@import_form} input[name=link]")
    refute has_element?(view, "#{@import_form} input[name=booking_site]")
  end

  test "a type that can't be staged from a link has no link tab", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/settings/user/import")

    # an ActivityPub outbox is read from an upload only (every CSV list can be staged from a link)
    view |> form(@import_form, %{"type" => "outbox"}) |> render_change()

    refute has_element?(view, "#{@import_form} [role=tab]", "Link")
    refute has_element?(view, "#{@import_form} input[name=link]")
  end

  test "a type that stages has both tabs, upload selected first", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/settings/user/import")

    view |> form(@import_form, %{"type" => "ical"}) |> render_change()

    assert has_element?(view, "#{@import_form} [role=tab][aria-selected=true]", "Upload")
    assert has_element?(view, "#{@import_form} [role=tab]", "Link")
    assert has_element?(view, "#{@import_form} input[name=link]")
    assert render(view) =~ "Paste the link to the file instead of uploading it."
  end

  describe "a source that only reads a link" do
    for type <- ~w(web_page spektrix eventbrite) do
      test "#{type} opens on the link field, with no tabs and no file input", %{conn: conn} do
        {:ok, view, _html} = live(conn, "/settings/user/import")

        view |> form(@import_form, %{"type" => unquote(type)}) |> render_change()

        assert has_element?(view, "#{@import_form} input[name=link]")
        refute has_element?(view, "#{@import_form} [role=tab]")
        refute has_element?(view, "#{@import_form} input[type=file]")
      end
    end

    test "link_only?/1 is true for them and false for a source that stages a file" do
      for type <- [:web_page, :spektrix, :eventbrite, "web_page"],
          do: assert(Bonfire.Common.Import.link_only?(type))

      for type <- [:ical, :archive, "ical", :following, nil],
          do: refute(Bonfire.Common.Import.link_only?(type))

      assert Bonfire.Common.Import.link_only?(Bonfire.Gatherings.Import.WebPage)
      refute Bonfire.Common.Import.link_only?(Bonfire.Gatherings.Import.ICal)
    end
  end

  test "a Spektrix venue's link form has no booking site: it is asked in the picker", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/settings/user/import")

    view |> form(@import_form, %{"type" => "spektrix"}) |> render_change()
    assert has_element?(view, "#{@import_form} input[name=link]")
    refute has_element?(view, "#{@import_form} input[name=booking_site]")
    refute render(view) =~ "Booking site (optional)"
  end

  test "a Spektrix venue picked by hand is asked its booking site in the picker, and each showing links to it",
       %{conn: conn} do
    Tesla.Mock.mock_global(fn %{url: url} ->
      body =
        if url =~ "/api/v3/events",
          do: File.read!(Path.expand("../fixtures/spektrix/events.json", __DIR__)),
          else: File.read!(Path.expand("../fixtures/spektrix/instances.json", __DIR__))

      %Tesla.Env{status: 200, headers: [{"content-type", "application/json"}], body: body}
    end)

    {:ok, view, _html} = live(conn, "/settings/user/import")
    view |> form(@import_form, %{"type" => "spektrix"}) |> render_change()

    view
    |> form(@import_form, %{
      "type" => "spektrix",
      "link" => "https://system.spektrix.com/dartington"
    })
    |> render_submit()

    assert render_async(view) =~ "What to import"
    assert has_element?(view, "#{@archive_form} label", "Events (3)")
    assert has_element?(view, "#{@archive_form} input[name='booking_site[0]']")
    assert render(view) =~ "Booking site (optional)"

    view
    |> form(@archive_form)
    |> render_submit(%{
      "keys" => ["events"],
      "booking_site" => %{"0" => "https://ticket.dartington.org"}
    })

    run_jobs("import_materialize")
    run_jobs("ical_event_import")

    assert [_ | _] =
             Bonfire.Common.Repo.all(Bonfire.Gatherings.Event)
             |> Bonfire.Common.Repo.preload(:extra_info)
             |> Enum.filter(
               &(&1.extra_info.info["external_participation_url"] =~
                   "https://ticket.dartington.org/ChooseSeats/")
             )
  end

  defp staging_dirs,
    do:
      Bonfire.Common.Config.get([Import, :archive_dir], System.tmp_dir!())
      |> Path.expand()
      |> Path.join("import-*")
      |> Path.wildcard()
      |> MapSet.new()

  defp stage_upload(conn) do
    {:ok, view, _html} = live(conn, "/settings/user/import")
    before = staging_dirs()

    view |> form(@import_form, %{"type" => "ical"}) |> render_change()

    view
    |> file_input(@import_form, :file, [
      %{
        name: "events.ics",
        content: File.read!(ICalFixtures.totnes_path()),
        type: "text/calendar"
      }
    ])
    |> render_upload("events.ics")

    assert render_async(view) =~ "What to import"
    {view, MapSet.difference(staging_dirs(), before)}
  end

  test "once a file is staged the upload form gives way to the picker", %{conn: conn} do
    {view, _dirs} = stage_upload(conn)

    refute has_element?(view, "#{@import_form} input[type=file]")
    assert has_element?(view, "#{@archive_form} label", "Events (3)")
    assert has_element?(view, "button[data-role=archive_cancel]", "Cancel")
  end

  test "cancelling a staged import brings the form back and deletes the staged dir", %{
    conn: conn
  } do
    {view, dirs} = stage_upload(conn)
    assert MapSet.size(dirs) == 1
    assert Enum.all?(dirs, &File.dir?/1)

    view |> element("button[data-role=archive_cancel]") |> render_click()

    assert has_element?(view, "#{@import_form} input[type=file]")
    refute has_element?(view, @archive_form)
    refute Enum.any?(dirs, &File.exists?/1)
  end

  test "a link pasted in the link field is staged like an upload, and its events imported", %{
    conn: conn
  } do
    Tesla.Mock.mock_global(fn _ ->
      %Tesla.Env{
        status: 200,
        headers: [{"content-type", "text/calendar"}],
        body: File.read!(ICalFixtures.totnes_path())
      }
    end)

    {:ok, view, _html} = live(conn, "/settings/user/import")

    # the link tab appears once a type that takes a link is picked
    view |> form(@import_form, %{"type" => "ical"}) |> render_change()
    assert has_element?(view, "#{@import_form} [role=tab]", "Link")

    view
    |> form(@import_form, %{
      "type" => "ical",
      "link" => "webcal://totnescinema.co.uk/03/?post_type=tribe_events&ical=1&eventDisplay=list"
    })
    |> render_submit()

    assert render_async(view) =~ "What to import"
    assert has_element?(view, "#{@archive_form} label", "Events (3)")

    view |> form(@archive_form) |> render_submit(%{"keys" => ["events"]})

    run_jobs("import_materialize")
    run_jobs("ical_event_import")

    {:ok, _view, html} = live(conn, "/events")
    assert html =~ "WHITE CHRISTMAS"
    assert html =~ "WHISPERS IN THE WOODS"
  end
end
