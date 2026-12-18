defmodule Bonfire.Gatherings.Import.DetectLinkTest do
  @moduledoc "A pasted link is claimed by the calendar, web page and Spektrix sources that can read it, through `Bonfire.Common.Import.detect_link/2`."
  # `@moduletag :backend` comes with this case
  use Bonfire.Gatherings.DataCase, async: false

  alias Bonfire.Common.Import
  alias Bonfire.Gatherings.Test.{ICalFixtures, WebPageFixtures}

  @fixtures Path.expand("../fixtures", __DIR__)
  @ics_link "https://totnescinema.co.uk/03/events/list/?ical=1"
  @list_link "https://totnescinema.co.uk/03/events/list/"
  @list_feed "https://totnescinema.co.uk/03?ical=1"
  @calendar_id "c_2fee25f9a20cc549d877e5b70269af45d4f10f566d671821e212b9b46430f6c3@group.calendar.google.com"
  @embed "https://calendar.google.com/calendar/u/2/embed?src=#{@calendar_id}&ctz=Europe/London&csspa=1"
  @basic_ics "https://calendar.google.com/calendar/ical/c_2fee25f9a20cc549d877e5b70269af45d4f10f566d671821e212b9b46430f6c3%40group.calendar.google.com/public/basic.ics"
  @wgt WebPageFixtures.wegottickets_link()

  # serves `pages` (link => {content type, body}) and answers 404 to any other, keeping the links asked for
  defp serve(pages) do
    {:ok, requests} = Agent.start_link(fn -> [] end)

    Tesla.Mock.mock_global(fn %{url: url} ->
      Agent.update(requests, &[url | &1])

      case pages[url] do
        {type, body} -> %Tesla.Env{status: 200, headers: [{"content-type", type}], body: body}
        nil -> %Tesla.Env{status: 404, body: ""}
      end
    end)

    requests
  end

  defp html(name), do: {"text/html; charset=utf-8", File.read!(Path.join(@fixtures, name))}

  defp detect!(link) do
    assert {:ok, matches} = Import.detect_link(link)

    on_exit(fn ->
      for %{body_path: path} when is_binary(path) <- matches, do: File.rm_rf(Path.dirname(path))
    end)

    matches
  end

  test "a direct calendar link is claimed by iCal, with the same link" do
    serve(%{
      @ics_link => {"text/calendar; charset=utf-8", File.read!(ICalFixtures.totnes_path())}
    })

    assert [%{source: :ical, link: @ics_link, body_path: path, label: "Calendar (iCal)"}] =
             detect!(@ics_link)

    assert File.read!(path) == File.read!(ICalFixtures.totnes_path())
  end

  test "a page that links a calendar feed is claimed by iCal with the feed's link, before the web page source" do
    serve(%{@list_link => html("totnes_cinema_list.html")})

    assert [
             %{source: :ical, link: @list_feed, body_path: nil},
             %{source: :web_page, link: @list_link}
           ] =
             detect!(@list_link)
  end

  test "a Google Calendar embed link is claimed by iCal with the calendar's public iCal link" do
    serve(%{@embed => {"text/html", "<html><body>Google Calendar</body></html>"}})

    assert [%{source: :ical, link: @basic_ics, body_path: nil}] = detect!(@embed)
  end

  test "an embed that shows several calendars gives one match each" do
    link =
      "https://calendar.google.com/calendar/embed?src=one%40group.calendar.google.com&src=two%40group.calendar.google.com"

    serve(%{link => {"text/html", "<html><body>Google Calendar</body></html>"}})

    assert [
             %{
               source: :ical,
               link:
                 "https://calendar.google.com/calendar/ical/one%40group.calendar.google.com/public/basic.ics"
             },
             %{
               source: :ical,
               link:
                 "https://calendar.google.com/calendar/ical/two%40group.calendar.google.com/public/basic.ics"
             }
           ] = detect!(link) |> Enum.sort_by(& &1.link)
  end

  test "a page with a Google Calendar iframe is claimed by iCal with the calendar's public iCal link" do
    page = "https://venue.local/whats-on/"

    serve(%{
      page => {"text/html", ~s(<html><body><iframe src="#{@embed}"></iframe></body></html>)}
    })

    assert [%{source: :ical, link: @basic_ics}] = detect!(page)
  end

  test "a venue page with events in JSON-LD is claimed by the web page source only, and staging it asks for the page no more" do
    requests = serve(%{@wgt => {"text/html", WebPageFixtures.wegottickets_html()}})

    assert [%{source: :web_page, link: @wgt, unfurled: unfurled} = match] = detect!(@wgt)

    assert {:ok, staged} = Import.stage_archive(match.source, {:url, @wgt}, unfurled: unfurled)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert [%{key: :events, count: 1, importable?: true}] = staged.items

    assert [@wgt] = Agent.get(requests, & &1)
  end

  test "a Spektrix link is claimed by Spektrix" do
    link = "https://system.spektrix.com/dartington"
    serve(%{link => {"text/html", "<html><body></body></html>"}})

    assert [%{source: :spektrix, link: ^link}] = detect!(link)
  end

  test "a venue's own page whose images are on Spektrix is claimed by Spektrix, ahead of the web page source" do
    page = WebPageFixtures.dartington_link()
    serve(%{page => html("dartington_whatson.html")})

    assert [
             %{source: :spektrix, score: 95, link: "https://system.spektrix.com/dartington"},
             %{source: :web_page, link: ^page}
           ] = detect!(page)
  end

  test "a page that only mentions Spektrix in its text is not claimed by Spektrix" do
    page = "https://venue.local/about/"

    serve(%{
      page =>
        {"text/html",
         ~s(<html><body><p>Our tickets are sold through Spektrix.</p><img src="https://venue.local/logo.png"></body></html>)}
    })

    assert [] = detect!(page)
  end

  test "a page that links a Google Calendar is claimed by iCal once, though it links it three times" do
    page = "https://thingshappenhere.co.uk/whats-on/"
    serve(%{page => html("clash_whats_on.html")})

    assert [%{source: :ical, link: @basic_ics}] = detect!(page)
  end

  test "a page that links a Spektrix venue is claimed by Spektrix" do
    page = "https://venue.local/whats-on/"

    serve(%{
      page =>
        {"text/html",
         ~s(<html><body><a href="https://system.spektrix.com/examplevenue/website/">Book</a></body></html>)}
    })

    assert [%{source: :spektrix, link: "https://system.spektrix.com/examplevenue"}] =
             detect!(page)
  end

  test "a link preview of the same page saves no list of its links" do
    page = "https://thingshappenhere.co.uk/whats-on/"
    WebPageFixtures.mock_pages(%{page => elem(html("clash_whats_on.html"), 1)})

    assert {:ok, meta} = Bonfire.Files.Media.unfurl(page)
    refute Map.has_key?(meta, :links)
  end

  test "a Meetup group link is claimed by iCal with the group's feed, before the web page source" do
    link = WebPageFixtures.meetup_link()
    serve(%{link => {"text/html", WebPageFixtures.meetup_html()}})

    assert [
             %{source: :ical, link: "https://www.meetup.com/cloud-native-london/events/ical/"},
             %{source: :web_page, link: ^link}
           ] = detect!(link)
  end

  test "a match whose link isn't the pasted one has the page's unfurl as page_unfurled, never as unfurled" do
    link = WebPageFixtures.meetup_link()
    serve(%{link => {"text/html", WebPageFixtures.meetup_html()}})

    assert [
             %{source: :ical, unfurled: nil, body_path: nil, page_unfurled: %{json_ld: _}},
             %{
               source: :web_page,
               unfurled: %{json_ld: _} = unfurled,
               page_unfurled: page_unfurled
             }
           ] = detect!(link)

    # the pasted link's own match has both, and they are the same
    assert unfurled == page_unfurled
  end

  test "a Meetup group's events page is claimed by iCal too" do
    link = "https://meetup.com/Cloud-Native-London/events"
    serve(%{link => {"text/html", "<html><body></body></html>"}})

    assert [%{source: :ical, link: "https://www.meetup.com/cloud-native-london/events/ical/"}] =
             detect!(link)
  end

  test "a Meetup event link is not claimed by iCal" do
    link = "https://www.meetup.com/cloud-native-london/events/316885247/"
    serve(%{link => {"text/html", WebPageFixtures.meetup_html()}})

    refute :ical in Enum.map(detect!(link), & &1.source)
  end

  test "a page with nothing to import gives no match" do
    serve(%{"https://barrelhousetotnes.co.uk/" => html("barrel_house.html")})

    assert {:ok, []} = Import.detect_link("https://barrelhousetotnes.co.uk/")
  end
end
