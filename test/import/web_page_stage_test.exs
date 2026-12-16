defmodule Bonfire.Gatherings.Import.WebPageStageTest do
  @moduledoc "A web page as an import source: staged from its link, its schema.org `Event` items in JSON-LD are the events to import."
  # `@moduletag :backend` comes with this case
  use Bonfire.Gatherings.DataCase, async: false

  alias Bonfire.Common.Import
  alias Bonfire.Gatherings.Import.WebPage
  alias Bonfire.Gatherings.Test.WebPageFixtures

  @wgt WebPageFixtures.wegottickets_link()
  @meetup WebPageFixtures.meetup_link()

  defp stage!(link) do
    assert {:ok, staged} = Import.stage_archive(:web_page, {:url, link})
    on_exit(fn -> File.rm_rf(staged.dir) end)
    staged
  end

  test "the web page is a source, found among the extensions" do
    assert Import.archive_sources()[:web_page] == WebPage
  end

  test "a page with one event stages it" do
    WebPageFixtures.mock_pages(%{@wgt => WebPageFixtures.wegottickets_html()})
    staged = stage!(@wgt)

    assert staged.source == WebPage
    assert [%{key: :events, count: 1, importable?: true}] = staged.items
    assert staged.link == @wgt
  end

  test "the page's title is the staged name" do
    WebPageFixtures.mock_pages(%{@wgt => WebPageFixtures.wegottickets_html()})

    assert %{name: "Dartington CLASH"} = stage!(@wgt)
  end

  test "a page with several events stages them all, and not its other JSON-LD" do
    WebPageFixtures.mock_pages(%{@meetup => WebPageFixtures.meetup_html()})

    assert [%{key: :events, count: 2, importable?: true}] = stage!(@meetup).items
  end

  test "a page with no event is an error that says so" do
    WebPageFixtures.mock_pages(%{"https://venue.example.com/" => WebPageFixtures.no_event_html()})

    assert {:error, message} =
             Import.stage_archive(:web_page, {:url, "https://venue.example.com/"})

    assert message =~ "This page has no events to import"
  end

  describe "events inside an ItemList" do
    @venue "https://venue.example.com/"

    test "the Dartington page stages the 10 events of its ItemList, the first named Behemoth" do
      link = WebPageFixtures.dartington_link()
      WebPageFixtures.mock_pages(%{link => WebPageFixtures.dartington_html()})

      assert [%{key: :events, count: 10, importable?: true}] = stage!(link).items

      [_, json] =
        Regex.run(
          ~r{<script type="application/ld\+json">(.*?)</script>}s,
          WebPageFixtures.dartington_html()
        )

      assert [%{"name" => "Behemoth! [15]"} | _] = WebPage.events_in(Jason.decode!(json))
    end

    test "an ItemList whose elements are events directly is found" do
      event = fn name ->
        %{
          "@type" => "Event",
          "name" => name,
          "startDate" => "2040-12-18T20:00:00+00:00",
          "url" => "https://venue.example.com/#{name}"
        }
      end

      html =
        WebPageFixtures.page_with_json_ld(%{
          "@context" => "https://schema.org",
          "@type" => "ItemList",
          "itemListElement" => [event.("a"), event.("b")]
        })

      WebPageFixtures.mock_pages(%{@venue => html})

      assert [%{key: :events, count: 2, importable?: true}] = stage!(@venue).items
    end

    test "an ItemList of ListItems holding no event stages nothing" do
      html =
        WebPageFixtures.page_with_json_ld(%{
          "@context" => "https://schema.org",
          "@type" => "ItemList",
          "itemListElement" => [
            %{
              "@type" => "ListItem",
              "position" => 1,
              "item" => %{"@type" => "Product", "name" => "A mug"}
            }
          ]
        })

      WebPageFixtures.mock_pages(%{@venue => html})

      assert {:error, message} = Import.stage_archive(:web_page, {:url, @venue})
      assert message =~ "This page has no events to import"
    end
  end

  test "a file given to a source that only reads a link is the source's link error, not a crash" do
    path =
      Path.join(System.tmp_dir!(), "web-page-upload-#{System.unique_integer([:positive])}.html")

    File.write!(path, WebPageFixtures.wegottickets_html())
    on_exit(fn -> File.rm(path) end)

    for type <- [:web_page, :spektrix, :eventbrite] do
      assert {:error, message} = Import.stage_archive(type, path)
      assert is_binary(message) and message != ""
    end

    assert {:error, "Give the link of the page"} = Import.stage_archive(:web_page, path)
  end

  test "a page that can't be fetched is an error" do
    WebPageFixtures.mock_pages(%{})

    assert {:error, _} = Import.stage_archive(:web_page, {:url, "https://gone.example.com/"})
  end
end
