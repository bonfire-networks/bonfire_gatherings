defmodule Bonfire.Gatherings.Import.WebPageLinkTest do
  @moduledoc "A link in a post to a page that is one event becomes that event (made by the instance's service actor, with no RSVP box), and the post quotes it. Any other page stays a link preview."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest
  import Ecto.Query, only: [from: 2]

  alias Bonfire.Common.Repo
  alias Bonfire.Files.Media
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Test.WebPageFixtures

  @wgt WebPageFixtures.wegottickets_link()
  @meetup WebPageFixtures.meetup_link()
  @no_event "https://venue.example.com/"
  @ticket_link "https://wegottickets.com/event/726040"

  setup do
    WebPageFixtures.mock_pages(%{
      @wgt => WebPageFixtures.wegottickets_html(),
      @meetup => WebPageFixtures.meetup_html(),
      @no_event => WebPageFixtures.no_event_html()
    })

    account = fake_account!()
    {:ok, account: account, me: fake_user!(account)}
  end

  defp post!(user, link) do
    {:ok, post} =
      Bonfire.Posts.publish(
        current_user: user,
        post_attrs: %{post_content: %{html_body: "Anyone going to #{link} ?"}},
        boundary: "public"
      )

    post
  end

  defp events, do: Event |> Repo.all() |> Repo.preload([:post_content, :created, :extra_info])

  # a quote is a tag of the post that points at the object
  defp quoted?(post, event),
    do:
      Repo.exists?(
        from(t in Bonfire.Tag.Tagged, where: t.id == ^post.id and t.tag_id == ^event.id)
      )

  test "a post with the link of an event page quotes an event made by the service actor, with no link media saved",
       %{me: me} do
    post = post!(me, @wgt)

    assert [event] = events()
    assert event.post_content.name =~ "Late Night Lyrics Xmas Session"

    service_actor = Bonfire.Federate.ActivityPub.AdapterUtils.get_or_create_service_character()
    assert event.created.creator_id == service_actor.id
    refute event.created.creator_id == me.id

    assert quoted?(post, event)
    assert {:error, :not_found} = Media.get_by_url(@wgt)
  end

  test "a second post with the same link, by someone else, quotes the same event", %{
    me: me,
    account: account
  } do
    first = post!(me, @wgt)
    second = post!(fake_user!(account), @wgt)

    assert [event] = events()
    assert quoted?(first, event)
    assert quoted?(second, event)
  end

  test "the event's card has its ticket link and no RSVP box", %{me: me, account: account} do
    post!(me, @wgt)
    assert [event] = events()

    conn(user: fake_user!(account), account: account)
    |> visit("/discussion/#{event.id}")
    |> wait_async()
    |> assert_has("[data-role=event_register][href='#{@ticket_link}']")
    |> refute_has("[data-role=event_rsvp]")
    |> refute_has("[data-role=rsvp_interested]")
    |> refute_has("[data-role=rsvp_not_going]")
  end

  test "control: a page with no event is saved as link media, as before", %{me: me} do
    post!(me, @no_event)

    assert [] = events()
    assert {:ok, %Media{}} = Media.get_by_url(@no_event)
  end

  test "control: a page with two events is saved as link media, as before", %{me: me} do
    post!(me, @meetup)

    assert [] = events()
    assert {:ok, %Media{}} = Media.get_by_url(@meetup)
  end
end
