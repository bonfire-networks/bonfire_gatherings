defmodule Bonfire.Gatherings.Test.WebPageFixtures do
  @moduledoc "The web pages the import-from-a-page tests serve, saved in `test/fixtures`, and the HTTP mock that serves them."

  @dir Path.expand("../fixtures", __DIR__)

  @wegottickets_link "https://wegottickets.com/location/32869"
  @meetup_link "https://www.meetup.com/Cloud-Native-London/"

  @doc "The link of the WeGotTickets venue page (Dartington CLASH), which has one `MusicEvent`."
  def wegottickets_link, do: @wegottickets_link

  @doc "The link of the Meetup group page, which has two `Event`s and other JSON-LD (the group, as `Organization`)."
  def meetup_link, do: @meetup_link

  @doc "The WeGotTickets venue page, saved as it was served (its event moved to the future)."
  def wegottickets_html, do: File.read!(Path.join(@dir, "wegottickets_venue.html"))

  @doc "The Meetup group page, trimmed to its JSON-LD (its events moved to the future)."
  def meetup_html, do: File.read!(Path.join(@dir, "meetup_group.html"))

  @doc "The link of the Dartington What's On page, whose JSON-LD is one `ItemList` of `ListItem`s that each hold an `Event`."
  def dartington_link, do: "https://whatson.dartington.org/"

  @doc "The Dartington What's On page, trimmed to its head and JSON-LD (its 10 events moved to the future)."
  def dartington_html, do: File.read!(Path.join(@dir, "dartington_whatson.html"))

  @doc "A page whose JSON-LD is the given term, encoded."
  def page_with_json_ld(json_ld),
    do:
      ~s(<html><head><title>A venue</title><script type="application/ld+json">#{Jason.encode!(json_ld)}</script></head><body>hi</body></html>)

  @doc "A page with JSON-LD that has no event."
  def no_event_html,
    do:
      ~s(<html><head><title>A venue</title><script type="application/ld+json">{"@context":"https://schema.org","@type":"Organization","name":"A venue","url":"https://venue.example.com/"}</script></head><body>hi</body></html>)

  @doc """
  Serves `pages` (a map from link to HTML) for every test request, and answers 404 to any other. Returns an agent holding the links asked for, newest first (`requested/1`). Unfurl's favicon lookup uses Req, which Tesla.Mock doesn't intercept, so it is answered 404 here.
  """
  def mock_pages(pages) do
    {:ok, requests} = Agent.start_link(fn -> [] end)
    Process.put(:req_adapter, fn request -> {request, Req.Response.new(status: 404)} end)

    Tesla.Mock.mock_global(fn %{url: url} ->
      Agent.update(requests, &[url | &1])

      case Map.get(pages, url) do
        nil ->
          %Tesla.Env{status: 404, body: ""}

        html ->
          %Tesla.Env{
            status: 200,
            headers: [{"content-type", "text/html; charset=utf-8"}],
            body: html
          }
      end
    end)

    requests
  end

  @doc "The links the mock was asked for, newest first."
  def requested(requests), do: Agent.get(requests, & &1)
end
