defmodule Bonfire.Gatherings.Web.EventIcsDownloadTest do
  @moduledoc "An event's iCalendar file, downloaded from `/events/:id/calendar.ics`: for whoever may read the event, guests included."
  use Bonfire.Gatherings.ConnCase, async: false

  alias Bonfire.Gatherings.Calendar
  alias Bonfire.Gatherings.Events

  setup do
    account = fake_account!()
    organiser = fake_user!(account)
    {:ok, account: account, organiser: organiser}
  end

  defp event!(user, boundary) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: boundary,
        event_attrs: %{
          post_content: %{name: "Harvest Supper", html_body: "Bring a dish"},
          time_span: %{
            has_beginning: ~U[2030-09-20 18:00:00Z],
            has_end: ~U[2030-09-20 22:00:00Z]
          }
        }
      )

    event
  end

  defp expected_body(event, user) do
    {:ok, loaded} =
      Bonfire.Social.Objects.read(event.id,
        current_user: user,
        preload: [:with_post_content, :with_object_peered]
      )

    loaded
    |> Bonfire.Common.Repo.maybe_preload(
      Bonfire.Gatherings.Web.Preview.EventLive.preloads(),
      current_user: user
    )
    |> Calendar.to_ics()
  end

  defp assert_download(conn, body) do
    assert conn.status == 200
    assert [content_type] = Plug.Conn.get_resp_header(conn, "content-type")
    assert content_type == "text/calendar; charset=utf-8"
    assert [disposition] = Plug.Conn.get_resp_header(conn, "content-disposition")
    assert disposition =~ "attachment"
    assert conn.resp_body == body
  end

  test "a guest gets a public event's file", %{organiser: organiser} do
    event = event!(organiser, "public")

    conn()
    |> get("/events/#{event.id}/calendar.ics")
    |> assert_download(expected_body(event, nil))
  end

  test "a calendar app that accepts only text/calendar gets the file", %{organiser: organiser} do
    event = event!(organiser, "public")

    conn()
    |> put_req_header("accept", "text/calendar")
    |> get("/events/#{event.id}/calendar.ics")
    |> assert_download(expected_body(event, nil))
  end

  test "an invited user gets a private event's file, and a guest or another user gets a 404", %{
    organiser: organiser
  } do
    event = event!(organiser, "mentions")

    invited_account = fake_account!()
    invited = fake_user!(invited_account)
    {:ok, acl} = Bonfire.Boundaries.Acls.get_or_create_object_custom_acl(event, organiser)

    Bonfire.Boundaries.Grants.grant(invited.id, acl.id, [:read], true, skip_boundary_check: true)

    # the positive first: the invited user may read it
    assert Bonfire.Boundaries.can?(invited, :read, event)

    conn(user: invited, account: invited_account)
    |> get("/events/#{event.id}/calendar.ics")
    |> assert_download(expected_body(event, invited))

    assert get(conn(), "/events/#{event.id}/calendar.ics").status == 404

    other_account = fake_account!()
    other = fake_user!(other_account)

    assert get(conn(user: other, account: other_account), "/events/#{event.id}/calendar.ics").status ==
             404
  end

  test "an id that is no event gets a 404" do
    post_conn = conn()
    assert get(post_conn, "/events/#{Needle.UID.generate()}/calendar.ics").status == 404
  end
end
