defmodule Bonfire.Gatherings.DetectLinkImportUITest do
  @moduledoc "A person pastes a link in the import settings without picking a type: the sources that can read it are found, each staged and listed in its own group, the best one's items ticked."
  use Bonfire.Gatherings.ConnCase, async: false
  use Oban.Testing, repo: Bonfire.Common.Repo

  alias Bonfire.Common.Import
  require Bonfire.Common.Config
  alias Bonfire.Gatherings.Test.ICalFixtures

  # the upload form, the only multipart one on the page
  @import_form "form[enctype='multipart/form-data']"
  @archive_form "#archive_import_form"
  @fixtures Path.expand("../fixtures", __DIR__)
  @page "https://totnescinema.co.uk/03/events/list/"
  @feed "https://totnescinema.co.uk/03?ical=1"

  setup do
    # the archive import types are offered only when federating
    Process.put(:federating, true)

    account = fake_account!()
    me = fake_user!(account)
    {:ok, conn: conn(user: me, account: account)}
  end

  # serves `pages` (link => {content type, body}) and answers 404 to any other
  defp serve(pages) do
    Tesla.Mock.mock_global(fn %{url: url} ->
      case pages[url] do
        {type, body} -> %Tesla.Env{status: 200, headers: [{"content-type", type}], body: body}
        nil -> %Tesla.Env{status: 404, body: ""}
      end
    end)
  end

  defp page_html, do: File.read!(Path.join(@fixtures, "totnes_cinema_list.html"))

  # the same page with no schema.org events in it, only its feed links
  defp page_without_events_html,
    do: Regex.replace(~r{<script type="application/ld\+json">.*?</script>}s, page_html(), "")

  defp feed, do: {"text/calendar; charset=utf-8", File.read!(ICalFixtures.totnes_path())}

  defp run_jobs(op),
    do: for(job <- all_enqueued(worker: Import), job.args["op"] == op, do: Import.perform(job))

  defp paste(conn, link, type \\ "") do
    {:ok, view, _html} = live(conn, "/settings/user/import")
    # the link field is there once a type that takes a link is picked, or with no type at all
    if type != "", do: view |> form(@import_form, %{"type" => type}) |> render_change()
    view |> form(@import_form, %{"type" => type, "link" => link}) |> render_submit()
    {view, render_async(view, 5_000)}
  end

  defp staging_dirs,
    do:
      Bonfire.Common.Config.get([Import, :archive_dir], System.tmp_dir!())
      |> Path.expand()
      |> Path.join("import-*")
      |> Path.wildcard()
      |> MapSet.new()

  test "the link tab is there before any type is picked", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/settings/user/import")

    assert has_element?(view, "#{@import_form} [role=tab]", "Link")
    assert has_element?(view, "#{@import_form} input[name=link]")
  end

  test "a page that links a calendar feed is read as a calendar, its events listed and imported",
       %{
         conn: conn
       } do
    serve(%{@page => {"text/html", page_without_events_html()}, @feed => feed()})

    {view, html} = paste(conn, @page)

    assert html =~ "What to import"
    assert has_element?(view, "#{@archive_form} [data-role=staged_source]", "Calendar (iCal)")
    assert has_element?(view, "#{@archive_form} [data-role=staged_source]", @feed)
    assert has_element?(view, "#{@archive_form} input[type=checkbox][value=events][checked]")
    assert has_element?(view, "#{@archive_form} label", "Events (3)")
    assert length(Floki.find(Floki.parse_document!(html), "[data-role=staged_source]")) == 1

    view |> form(@archive_form) |> render_submit()
    run_jobs("import_materialize")
    run_jobs("ical_event_import")

    {:ok, _view, html} = live(conn, "/events")
    assert html =~ "WHITE CHRISTMAS"
    assert html =~ "WHISPERS IN THE WOODS"
  end

  test "a page matching two sources lists both, ticks only the calendar's, and imports each event once",
       %{conn: conn} do
    serve(%{@page => {"text/html", page_html()}, @feed => feed()})

    {view, html} = paste(conn, @page)

    assert [ical, web_page] = Floki.find(Floki.parse_document!(html), "[data-role=staged_source]")
    assert Floki.text(ical) =~ "Calendar (iCal)"
    assert Floki.text(web_page) =~ "Web page with events"

    assert has_element?(view, "#{@archive_form} input[type=checkbox][value='0:events'][checked]")
    assert has_element?(view, "#{@archive_form} input[type=checkbox][value='1:events']")
    refute has_element?(view, "#{@archive_form} input[type=checkbox][value='1:events'][checked]")

    view |> form(@archive_form) |> render_submit()
    run_jobs("import_materialize")
    run_jobs("ical_event_import")

    # the feed's three events, with the page's one (the same film, as the feed has it) not imported a second time
    assert 3 == Bonfire.Common.Repo.all(Bonfire.Gatherings.Event) |> length()
  end

  test "a Meetup group link imports its feed's events, with their end times, and not the page's again",
       %{conn: conn} do
    group = Bonfire.Gatherings.Test.WebPageFixtures.meetup_link()
    feed = "https://www.meetup.com/cloud-native-london/events/ical/"

    serve(%{
      group => {"text/html", Bonfire.Gatherings.Test.WebPageFixtures.meetup_html()},
      feed => {"text/calendar", File.read!(Path.join(@fixtures, "meetup_group.ics"))}
    })

    {view, html} = paste(conn, group)

    assert [ical, web_page] = Floki.find(Floki.parse_document!(html), "[data-role=staged_source]")
    assert Floki.text(ical) =~ "Calendar (iCal)"
    assert Floki.text(web_page) =~ "Web page with events"
    assert has_element?(view, "#{@archive_form} input[type=checkbox][value='0:events'][checked]")
    refute has_element?(view, "#{@archive_form} input[type=checkbox][value='1:events'][checked]")

    view |> form(@archive_form) |> render_submit()
    run_jobs("import_materialize")
    run_jobs("ical_event_import")

    assert [_, _] = events = Bonfire.Common.Repo.all(Bonfire.Gatherings.Event)

    for event <- Bonfire.Common.Repo.preload(events, :time_span) do
      assert %DateTime{} = event.time_span.has_end
    end
  end

  test "cancelling deletes every group's staged dir", %{conn: conn} do
    serve(%{@page => {"text/html", page_html()}, @feed => feed()})
    before = staging_dirs()

    {view, _html} = paste(conn, @page)
    dirs = MapSet.difference(staging_dirs(), before)
    assert MapSet.size(dirs) >= 2

    view |> element("button[data-role=archive_cancel]") |> render_click()

    refute has_element?(view, @archive_form)
    refute Enum.any?(dirs, &File.exists?/1)
  end

  defp serve_spektrix do
    spektrix = Path.join(@fixtures, "spektrix")

    Tesla.Mock.mock_global(fn %{url: url} ->
      body =
        cond do
          url =~ "/api/v3/events" -> File.read!(Path.join(spektrix, "events.json"))
          url =~ "/api/v3/instances" -> File.read!(Path.join(spektrix, "instances.json"))
          true -> "<html><body></body></html>"
        end

      type = if url =~ "/api/v3/", do: "application/json", else: "text/html"
      %Tesla.Env{status: 200, headers: [{"content-type", type}], body: body}
    end)
  end

  defp participation_links do
    Bonfire.Gatherings.Event
    |> Bonfire.Common.Repo.all()
    |> Bonfire.Common.Repo.preload(:extra_info)
    |> Enum.map(&((&1.extra_info && &1.extra_info.info) || %{})["external_participation_url"])
  end

  test "a pasted Spektrix link asks the booking site in its group, and each showing links to it",
       %{
         conn: conn
       } do
    serve_spektrix()

    {view, html} = paste(conn, "https://system.spektrix.com/dartington")

    assert [group] = Floki.find(Floki.parse_document!(html), "[data-role=staged_source]")
    assert Floki.text(group) =~ "Spektrix venue"
    assert html =~ "Booking site (optional)"
    refute has_element?(view, "#{@import_form} input[name=booking_site]")
    assert has_element?(view, "#{@archive_form} input[name='booking_site[0]']")

    view
    |> form(@archive_form)
    |> render_submit(%{"booking_site" => %{"0" => "https://ticket.dartington.org"}})

    run_jobs("import_materialize")
    run_jobs("ical_event_import")

    links = participation_links()
    assert length(links) == 3
    assert Enum.all?(links, &(&1 =~ ~r{^https://ticket\.dartington\.org/ChooseSeats/\w+$}))
    assert length(Enum.uniq(links)) == 3
  end

  test "a venue's own page is read as Spektrix, with the booking site its links show, and the showings link to it",
       %{conn: conn} do
    page = Bonfire.Gatherings.Test.WebPageFixtures.dartington_link()
    spektrix = Path.join(@fixtures, "spektrix")

    Tesla.Mock.mock_global(fn %{url: url} ->
      {type, body} =
        cond do
          url == page ->
            {"text/html", Bonfire.Gatherings.Test.WebPageFixtures.dartington_html()}

          url =~ "/api/v3/events" ->
            {"application/json", File.read!(Path.join(spektrix, "events.json"))}

          url =~ "/api/v3/instances" ->
            {"application/json", File.read!(Path.join(spektrix, "instances.json"))}

          true ->
            {"text/html", "<html><body></body></html>"}
        end

      %Tesla.Env{status: 200, headers: [{"content-type", type}], body: body}
    end)

    {view, html} = paste(conn, page)

    assert [spektrix_group, _web_page] =
             Floki.find(Floki.parse_document!(html), "[data-role=staged_source]")

    assert Floki.text(spektrix_group) =~ "Spektrix venue"
    assert has_element?(view, "#{@archive_form} input[type=checkbox][value='0:events'][checked]")

    assert has_element?(
             view,
             "#{@archive_form} input[name='booking_site[0]'][value='https://ticket.dartington.org']"
           )

    view |> form(@archive_form) |> render_submit()
    run_jobs("import_materialize")
    run_jobs("ical_event_import")

    links = participation_links()
    assert length(links) == 3
    assert Enum.all?(links, &(&1 =~ ~r{^https://ticket\.dartington\.org/ChooseSeats/\w+$}))
  end

  test "a pasted Spektrix link with the booking site left empty gives showings with no link", %{
    conn: conn
  } do
    serve_spektrix()

    {view, _html} = paste(conn, "https://system.spektrix.com/dartington")
    view |> form(@archive_form) |> render_submit()

    run_jobs("import_materialize")
    run_jobs("ical_event_import")

    links = participation_links()
    assert length(links) == 3
    assert Enum.all?(links, &is_nil/1)
  end

  test "a booking site that isn't a web address is refused in the picker, with nothing queued", %{
    conn: conn
  } do
    serve_spektrix()

    {view, _html} = paste(conn, "https://system.spektrix.com/dartington")

    view
    |> form(@archive_form)
    |> render_submit(%{"booking_site" => %{"0" => "not a link"}})

    # the notification is a component updated after the event
    assert render(view) =~ "The booking site must be a web address"
    assert has_element?(view, "#{@archive_form} input[name='booking_site[0]']")
    assert has_element?(view, "#{@archive_form} label", "Events (3)")
    refute has_element?(view, "#archive_import_started")

    assert [] =
             for(
               job <- all_enqueued(worker: Import),
               job.args["op"] == "import_materialize",
               do: job
             )
  end

  test "the calendar group of a detected link has no booking site field", %{conn: conn} do
    serve(%{@page => {"text/html", page_without_events_html()}, @feed => feed()})

    {view, _html} = paste(conn, @page)

    assert has_element?(view, "#{@archive_form} [data-role=staged_source]", "Calendar (iCal)")
    refute has_element?(view, "#{@archive_form} input[name^=booking_site]")
    refute render(view) =~ "Booking site (optional)"
  end

  test "a page with nothing to import says so", %{conn: conn} do
    serve(%{
      "https://barrelhousetotnes.co.uk/" =>
        {"text/html", File.read!(Path.join(@fixtures, "barrel_house.html"))}
    })

    {view, html} = paste(conn, "https://barrelhousetotnes.co.uk/")

    assert html =~ "Nothing to import from this link"
    refute has_element?(view, @archive_form)
  end

  describe "a picked type that finds nothing falls back to detection" do
    @organiser_link "https://www.eventbrite.co.uk/o/104074339181"
    @organiser_api "https://www.eventbrite.com/api/v3/organizers/104074339181/events/?status=live&expand=venue,ticket_availability&page=1"
    @fallback_line "Web page with events found nothing at this link. These sources can import it:"

    defp serve_organiser do
      eventbrite = Path.join(@fixtures, "eventbrite")

      serve(%{
        @organiser_link =>
          {"text/html", File.read!(Path.join(eventbrite, "organiser_page.html"))},
        @organiser_api =>
          {"application/json", File.read!(Path.join(eventbrite, "organiser_104074339181.json"))}
      })
    end

    test "web page picked, an Eventbrite organiser's link: the line shows, Eventbrite's group is ticked, its events import",
         %{conn: conn} do
      serve_organiser()

      {view, html} = paste(conn, @organiser_link, "web_page")

      assert html =~ @fallback_line
      assert [group] = Floki.find(Floki.parse_document!(html), "[data-role=staged_source]")
      assert Floki.text(group) =~ "Eventbrite organiser"
      refute html =~ "This page has no events to import"
      assert has_element?(view, "#{@archive_form} input[type=checkbox][value=events][checked]")
      assert has_element?(view, "#{@archive_form} label", "Events (5)")

      view |> form(@archive_form) |> render_submit()
      run_jobs("import_materialize")
      run_jobs("ical_event_import")

      assert 5 == Bonfire.Common.Repo.all(Bonfire.Gatherings.Event) |> length()
    end

    test "iCal picked, a page with JSON-LD events: the web page group shows under the line", %{
      conn: conn
    } do
      wgt = Bonfire.Gatherings.Test.WebPageFixtures.wegottickets_link()
      serve(%{wgt => {"text/html", Bonfire.Gatherings.Test.WebPageFixtures.wegottickets_html()}})

      {view, html} = paste(conn, wgt, "ical")

      assert html =~ "Calendar (iCal) found nothing at this link. These sources can import it:"
      assert [group] = Floki.find(Floki.parse_document!(html), "[data-role=staged_source]")
      assert Floki.text(group) =~ "Web page with events"
      assert has_element?(view, "#{@archive_form} label", "Events (1)")
    end

    test "web page picked, a page with no events that no source claims: its own error, no picker",
         %{conn: conn} do
      link = "https://venue.example.com/"
      serve(%{link => {"text/html", Bonfire.Gatherings.Test.WebPageFixtures.no_event_html()}})

      {view, _html} = paste(conn, link, "web_page")

      # the notification is a component updated after the event
      html = render(view)
      assert html =~ "This page has no events to import"
      refute html =~ "found nothing at this link"
      refute has_element?(view, @archive_form)
    end

    test "web page picked, a page with events: staged as that type, with no fallback line", %{
      conn: conn
    } do
      wgt = Bonfire.Gatherings.Test.WebPageFixtures.wegottickets_link()
      serve(%{wgt => {"text/html", Bonfire.Gatherings.Test.WebPageFixtures.wegottickets_html()}})

      {view, html} = paste(conn, wgt, "web_page")

      assert html =~ "What to import"
      assert has_element?(view, "#{@archive_form} label", "Events (1)")
      refute html =~ "found nothing at this link"
      refute has_element?(view, "#{@archive_form} [data-role=staged_source]")
    end
  end

  test "a link with a type picked is staged as that type, with no detection", %{conn: conn} do
    link = "https://totnescinema.co.uk/03/events/list/?ical=1"
    serve(%{link => feed()})

    {view, html} = paste(conn, link, "ical")

    assert html =~ "What to import"
    assert has_element?(view, "#{@archive_form} label", "Events (3)")
    refute has_element?(view, "#{@archive_form} [data-role=staged_source]")
  end
end
