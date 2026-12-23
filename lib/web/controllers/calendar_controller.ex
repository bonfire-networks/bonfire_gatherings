defmodule Bonfire.Gatherings.Web.CalendarController do
  @moduledoc "An event's iCalendar file, for whoever may read the event (a guest too)."
  use Bonfire.UI.Common.Web, :controller

  alias Bonfire.Gatherings.Calendar

  @doc "Sends the event's ICS file as a download (`Calendar.to_ics/1`); a 404 for an id that is no event or one the viewer may not read."
  def download(conn, %{"id" => id}) do
    case Calendar.read(id, current_user: current_user(conn)) do
      {:ok, event} ->
        conn
        |> put_resp_content_type("text/calendar")
        |> put_resp_header("content-disposition", ~s[attachment; filename="#{id}.ics"])
        |> send_resp(200, Calendar.to_ics(event))

      _ ->
        send_resp(conn, 404, "Not Found")
    end
  end
end
