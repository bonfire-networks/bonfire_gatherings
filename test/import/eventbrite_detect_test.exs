defmodule Bonfire.Gatherings.Import.EventbriteDetectTest do
  @moduledoc "A pasted Eventbrite organiser link is claimed by the Eventbrite source, through `Bonfire.Common.Import.detect_link/2`."
  # `@moduletag :backend` comes with this case
  use Bonfire.Gatherings.DataCase, async: false

  alias Bonfire.Common.Import

  @organiser "120785975457"
  @link "https://www.eventbrite.co.uk/o/the-white-haus-#{@organiser}"

  # serves `pages` (link => body) as HTML and answers 404 to any other, keeping the links asked for
  defp serve(pages) do
    {:ok, requests} = Agent.start_link(fn -> [] end)

    Tesla.Mock.mock_global(fn %{url: url} ->
      Agent.update(requests, &[url | &1])

      case pages[url] do
        nil -> %Tesla.Env{status: 404, body: ""}
        body -> %Tesla.Env{status: 200, headers: [{"content-type", "text/html"}], body: body}
      end
    end)

    requests
  end

  defp detect!(link) do
    assert {:ok, matches} = Import.detect_link(link)

    on_exit(fn ->
      for %{body_path: path} when is_binary(path) <- matches, do: File.rm_rf(Path.dirname(path))
    end)

    matches
  end

  test "an organiser's link is claimed by Eventbrite, with the same link" do
    requests = serve(%{@link => "<html><body></body></html>"})

    assert [%{source: :eventbrite, link: @link, label: "Eventbrite organiser"}] = detect!(@link)

    # only the pasted link was asked for: the API isn't called to detect
    assert [@link] = Agent.get(requests, & &1)
  end

  test "an organiser's link on another country's domain, or with only its id, is claimed too" do
    for link <- [
          "https://www.eventbrite.com/o/#{@organiser}",
          "https://www.eventbrite.com.au/o/the-white-haus-#{@organiser}"
        ] do
      serve(%{link => "<html><body></body></html>"})
      assert [%{source: :eventbrite, link: ^link}] = detect!(link)
    end
  end

  test "an event's link, or a page that is not Eventbrite's, is not claimed by Eventbrite" do
    event = "https://www.eventbrite.com/e/nye-2026-the-white-haus-tickets-2006655642043"
    other = "https://venue.local/o/the-white-haus-#{@organiser}"
    serve(%{event => "<html><body></body></html>", other => "<html><body></body></html>"})

    refute Enum.any?(detect!(event) ++ detect!(other), &(&1.source == :eventbrite))
  end
end
