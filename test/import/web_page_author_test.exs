defmodule Bonfire.Gatherings.Import.WebPageAuthorTest do
  @moduledoc "Who an event from a web page belongs to: an actor the page's organizer link names, or a user who has verified a link to the page's site, else the fallback (the importer, or the service actor for a link in a post)."
  use Bonfire.Gatherings.ConnCase, async: false

  alias Bonfire.Common.Import
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Test.ICalFixtures
  alias Bonfire.Gatherings.Test.WebPageFixtures
  alias Bonfire.Social.Graph.Aliases

  @wgt WebPageFixtures.wegottickets_link()
  # a page of the same site, which a user can put on their profile as a link
  @profile_page "https://wegottickets.com/venues/clash"
  @unknown_organizer "https://nobody-knows.example.com/organizer"

  setup do
    account = fake_account!()
    {:ok, account: account, me: fake_user!(account)}
  end

  defp with_organizer(html, url) do
    String.replace(
      html,
      ~s("eventStatus"),
      ~s("organizer":{"@type":"Organization","name":"Organizer","url":"#{url}"},"eventStatus"),
      global: false
    )
  end

  # a page that links back to `user`'s profile with rel=me, as one that is theirs does
  defp profile_page(user, rel_me?) do
    link =
      if rel_me?,
        do: ~s(<a rel="me" href="#{Bonfire.Common.URIs.canonical_url(user)}">me</a>),
        else: ""

    ~s(<html><head><title>Dartington CLASH on WeGotTickets</title><meta name="description" content="A venue"></head><body>#{link}</body></html>)
  end

  defp import!(user, link) do
    assert {:ok, staged} = Import.stage_archive(:web_page, {:url, link})
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert {:ok, _job} = Import.queue_import(user, staged, [:events], [])
    assert Enum.all?(ICalFixtures.run_jobs(staged.dir), &match?({:ok, _}, &1))
  end

  defp creator_id do
    assert [event] = Event |> Repo.all() |> Repo.preload(:created)
    event.created.creator_id
  end

  test "an actor known by the organizer's link is the author of an imported event", %{me: me} do
    # the simulated remote actor's own address
    organizer_url = "https://mocked.local/users/karen"

    Tesla.Mock.mock_global(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
    remote = Bonfire.Social.Fake.fake_remote_user!()

    WebPageFixtures.mock_pages(%{
      @wgt => with_organizer(WebPageFixtures.wegottickets_html(), organizer_url)
    })

    import!(me, @wgt)

    assert creator_id() == remote.id
  end

  test "a user with a verified link on the page's site is the author of an imported event", %{
    me: me,
    account: account
  } do
    owner = fake_user!(account)

    WebPageFixtures.mock_pages(%{
      @wgt => WebPageFixtures.wegottickets_html(),
      @profile_page => profile_page(owner, true)
    })

    assert {:ok, _} = Aliases.add(owner, @profile_page)

    import!(me, @wgt)

    assert creator_id() == owner.id
  end

  test "the same link without the page linking back is not verified, so the importer is the author",
       %{me: me, account: account} do
    owner = fake_user!(account)

    WebPageFixtures.mock_pages(%{
      @wgt => WebPageFixtures.wegottickets_html(),
      @profile_page => profile_page(owner, false)
    })

    assert {:ok, _} = Aliases.add(owner, @profile_page)

    import!(me, @wgt)

    assert creator_id() == me.id
  end

  test "an organizer link no one knows is not fetched, and the importer is the author", %{me: me} do
    requests =
      WebPageFixtures.mock_pages(%{
        @wgt => with_organizer(WebPageFixtures.wegottickets_html(), @unknown_organizer)
      })

    import!(me, @wgt)

    assert creator_id() == me.id
    refute Enum.any?(WebPageFixtures.requested(requests), &(&1 =~ "nobody-knows.example.com"))
  end

  test "a link in a post to a page whose site the user has verified makes the event theirs, not the service actor's",
       %{me: me, account: account} do
    owner = fake_user!(account)

    WebPageFixtures.mock_pages(%{
      @wgt => WebPageFixtures.wegottickets_html(),
      @profile_page => profile_page(owner, true)
    })

    assert {:ok, _} = Aliases.add(owner, @profile_page)

    {:ok, _post} =
      Bonfire.Posts.publish(
        current_user: me,
        post_attrs: %{post_content: %{html_body: "Going to #{@wgt} ?"}},
        boundary: "public"
      )

    assert creator_id() == owner.id
  end

  test "another user who aliases the same link afterwards does not become the author", %{
    me: me,
    account: account
  } do
    owner = fake_user!(account)
    other = fake_user!(account)

    WebPageFixtures.mock_pages(%{
      @wgt => WebPageFixtures.wegottickets_html(),
      @profile_page => profile_page(owner, true)
    })

    assert {:ok, _} = Aliases.add(owner, @profile_page)
    assert {:ok, _} = Aliases.add(other, @profile_page)

    import!(me, @wgt)

    assert creator_id() == owner.id
  end

  test "a user left holding a link only someone else verified is not the author, so the importer is",
       %{me: me, account: account} do
    owner = fake_user!(account)
    other = fake_user!(account)

    WebPageFixtures.mock_pages(%{
      @wgt => WebPageFixtures.wegottickets_html(),
      @profile_page => profile_page(owner, true)
    })

    assert {:ok, _} = Aliases.add(owner, @profile_page)
    assert {:ok, _} = Aliases.add(other, @profile_page)
    # the link media stays, since `other` still aliases it
    assert {:ok, media} = Bonfire.Files.Media.get_by_path(@profile_page)
    Aliases.remove(owner, media)

    import!(me, @wgt)

    assert creator_id() == me.id
  end

  test "a user who only aliases a link someone else verified is not the author, so the importer is",
       %{me: me, account: account} do
    other = fake_user!(account)

    WebPageFixtures.mock_pages(%{
      @wgt => WebPageFixtures.wegottickets_html(),
      @profile_page => profile_page(other, false)
    })

    assert {:ok, _} = Aliases.add(other, @profile_page)

    import!(me, @wgt)

    assert creator_id() == me.id
  end

  test "the same link in a post with the alias not verified is made by the service actor", %{
    me: me,
    account: account
  } do
    owner = fake_user!(account)

    WebPageFixtures.mock_pages(%{
      @wgt => WebPageFixtures.wegottickets_html(),
      @profile_page => profile_page(owner, false)
    })

    assert {:ok, _} = Aliases.add(owner, @profile_page)

    {:ok, _post} =
      Bonfire.Posts.publish(
        current_user: me,
        post_attrs: %{post_content: %{html_body: "Going to #{@wgt} ?"}},
        boundary: "public"
      )

    service_actor = Bonfire.Federate.ActivityPub.AdapterUtils.get_or_create_service_character()
    assert creator_id() == service_actor.id
  end
end
