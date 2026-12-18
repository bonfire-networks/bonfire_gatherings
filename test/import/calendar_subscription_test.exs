defmodule Bonfire.Gatherings.Import.CalendarSubscriptionTest do
  @moduledoc "An import from a link can be kept: with \"Regularly check and import updates\" ticked, the importer gets a subscription to the link, which holds what is needed to fetch it again."
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Common.Import
  alias Bonfire.Gatherings.Import.ICal, as: ICalImport
  alias Bonfire.Gatherings.Test.ICalFixtures
  alias Bonfire.Social.Import.Subscriptions

  @link "https://totnescinema.co.uk/03/events/list/?ical=1"

  setup do
    Tesla.Mock.mock_global(fn _ ->
      %Tesla.Env{
        status: 200,
        headers: [{"content-type", "text/calendar"}, {"etag", ~s("v1")}],
        body: File.read!(ICalFixtures.totnes_path())
      }
    end)

    {:ok, user: fake_user!(fake_account!())}
  end

  defp stage_link!(link \\ @link) do
    assert {:ok, staged} = Import.stage_archive(:ical, {:url, link})
    on_exit(fn -> File.rm_rf(staged.dir) end)
    staged
  end

  defp import!(user, staged, ticked) do
    assert {:ok, _job} = Import.queue_import(user, staged, [:events], ticked)
    ICalFixtures.run_jobs(staged.dir)
  end

  test "ticked, the importer has one subscription, with the link, the source, the interval and the headers",
       %{user: user} do
    import!(user, stage_link!(), ["keep_importing"])

    assert [subscription] = Subscriptions.list(user)

    assert %{
             "link" => @link,
             "source" => "ical",
             "keys" => ["events"],
             "etag" => ~s("v1"),
             # the feed says PT1H
             "interval" => 60
           } = Subscriptions.data(subscription)

    assert subscription.created.creator_id == user.id
    # next due after one interval
    assert DateTime.compare(subscription.time_span.has_beginning, DateTime.utc_now()) == :gt
  end

  test "the feed's name is saved with the subscription", %{user: user} do
    import!(user, stage_link!(), ["keep_importing"])

    assert [subscription] = Subscriptions.list(user)
    assert %{"name" => "Totnes Cinema"} = Subscriptions.data(subscription)
  end

  test "a source with no name saves none", %{user: user} do
    assert {:ok, _} =
             Subscriptions.subscribe(user, %{
               link: "https://venue.local/nameless.ics",
               source: :ical,
               keys: [:events]
             })

    assert [subscription] = Subscriptions.list(user)
    refute Map.has_key?(Subscriptions.data(subscription), "name")
  end

  test "a feed that doesn't say how often it changes is fetched daily", %{user: user} do
    Tesla.Mock.mock_global(fn _ ->
      %Tesla.Env{
        status: 200,
        headers: [{"content-type", "text/calendar"}],
        body: File.read!(ICalFixtures.import_path())
      }
    end)

    import!(user, stage_link!("https://example.local/one.ics"), ["keep_importing"])

    assert [subscription] = Subscriptions.list(user)
    assert Subscriptions.data(subscription)["interval"] == 24 * 60
  end

  test "a feed that says how often it changes is fetched that often", %{user: user} do
    Tesla.Mock.mock_global(fn _ ->
      %Tesla.Env{
        status: 200,
        headers: [{"content-type", "text/calendar"}],
        body: File.read!(ICalFixtures.facebook_path())
      }
    end)

    import!(user, stage_link!("https://example.local/one.ics"), ["keep_importing"])

    assert [subscription] = Subscriptions.list(user)
    assert Subscriptions.data(subscription)["interval"] == 12 * 60
  end

  test "the same link subscribed twice by the same person is still one, and another person has their own",
       %{user: user} do
    import!(user, stage_link!(), ["keep_importing"])
    import!(user, stage_link!(), ["keep_importing"])
    assert [_] = Subscriptions.list(user)

    other = fake_user!(fake_account!())
    import!(other, stage_link!(), ["keep_importing"])
    assert [_] = Subscriptions.list(other)
    assert [_] = Subscriptions.list(user)
  end

  describe "a link pasted with no type" do
    @page "https://totnescinema.co.uk/03/events/list/"
    @feed "https://totnescinema.co.uk/03?ical=1"

    setup do
      page = File.read!(Path.expand("../fixtures/totnes_cinema_list.html", __DIR__))

      Tesla.Mock.mock_global(fn
        %{url: @page} ->
          %Tesla.Env{status: 200, headers: [{"content-type", "text/html"}], body: page}

        %{url: @feed} ->
          %Tesla.Env{
            status: 200,
            headers: [{"content-type", "text/calendar"}, {"etag", ~s("v1")}],
            body: File.read!(ICalFixtures.totnes_path())
          }
      end)

      :ok
    end

    defp stage_detected!() do
      assert {:ok, %{staged: [%{source: ICalImport} = ical, _web_page]}} =
               Import.stage_detected(@page)

      on_exit(fn -> File.rm_rf(ical.dir) end)
      ical
    end

    test "ticking Keep importing on its calendar keeps one subscription: the page is its link, the feed is its source's",
         %{user: user} do
      import!(user, stage_detected!(), ["keep_importing"])

      assert [subscription] = Subscriptions.list(user)
      data = Subscriptions.data(subscription)
      assert data["link"] == @page

      assert [%{"source" => "ical", "link" => @feed, "keys" => ["events"], "etag" => ~s("v1")}] =
               data["sources"]
    end

    test "ticking it again for another source of the same page adds a source, not a subscription",
         %{user: user} do
      ical = stage_detected!()
      import!(user, ical, ["keep_importing"])

      assert {:ok, %{staged: [_, %{source: web_page} = staged]}} = Import.stage_detected(@page)
      on_exit(fn -> File.rm_rf(staged.dir) end)
      assert {:ok, _job} = Import.queue_import(user, staged, [:events], ["keep_importing"])
      ICalFixtures.run_jobs(staged.dir)

      assert [subscription] = Subscriptions.list(user)

      assert [%{"source" => "ical"}, %{"source" => "web_page", "link" => @page}] =
               Subscriptions.data(subscription)["sources"]

      assert web_page == Bonfire.Gatherings.Import.WebPage
    end
  end

  test "not ticked, there is no subscription", %{user: user} do
    import!(user, stage_link!(), [])
    assert Subscriptions.list(user) == []
  end

  test "the option is offered for a link, and not for an uploaded file" do
    assert [%{options: options}] = stage_link!().items
    assert Enum.any?(options, &(&1.key == :keep_importing and &1.default == false))

    assert {:ok, staged} = ICalImport.stage(ICalFixtures.totnes_path())
    on_exit(fn -> File.rm_rf(staged.dir) end)
    refute Enum.any?(hd(staged.items).options, &(&1.key == :keep_importing))
  end
end
