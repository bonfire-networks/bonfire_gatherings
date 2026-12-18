defmodule Bonfire.Gatherings.ImportSubscriptionsUITest do
  @moduledoc "The import page lists the links a person keeps in sync, with when each was last fetched and how much came from it, lets them change how often it is fetched, and stop it (what was imported stays)."
  use Bonfire.Gatherings.ConnCase, async: false
  use Oban.Testing, repo: Bonfire.Common.Repo

  alias Bonfire.Common.Import
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.Test.ICalFixtures
  alias Bonfire.Social.Import.Subscriptions

  @link "https://totnescinema.co.uk/03/events/list/?ical=1"

  setup do
    # the archive import types are offered only when federating
    Process.put(:federating, true)

    Tesla.Mock.mock_global(fn _ ->
      %Tesla.Env{
        status: 200,
        headers: [{"content-type", "text/calendar"}],
        body: File.read!(ICalFixtures.totnes_path())
      }
    end)

    account = fake_account!()
    me = fake_user!(account)
    {:ok, conn: conn(user: me, account: account), me: me}
  end

  defp keep!(user, link \\ @link) do
    assert {:ok, staged} = Import.stage_archive(:ical, {:url, link})
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert {:ok, _job} = Import.queue_import(user, staged, [:events], ["keep_importing"])
    ICalFixtures.run_jobs(staged.dir)
    Subscriptions.get_by_link(user, link)
  end

  test "the page lists the person's kept link, not fetched yet, with what came from it", %{
    conn: conn,
    me: me
  } do
    keep!(me)
    other = fake_user!(fake_account!())
    keep!(other, "https://other.example.local/theirs.ics")

    {:ok, view, _html} = live(conn, "/settings/user/import")

    assert has_element?(view, "[data-role=kept_link]", @link)
    refute has_element?(view, "[data-role=kept_link]", "other.example.local")
    assert has_element?(view, "[data-role=kept_status]", "Not fetched yet")
    assert has_element?(view, "[data-role=kept_status]", "3 items imported")
  end

  # how many times the row's text has `text`
  defp occurrences(view, text) do
    view
    |> render()
    |> Floki.parse_document!()
    |> Floki.find("[data-role=kept]")
    |> Floki.text()
    |> String.split(text)
    |> length()
    |> Kernel.-(1)
  end

  test "a kept feed with a name shows the name, and its link once", %{conn: conn, me: me} do
    keep!(me)

    {:ok, view, _html} = live(conn, "/settings/user/import")

    assert has_element?(view, "[data-role=kept]", "Totnes Cinema")
    assert has_element?(view, "[data-role=kept_link]", @link)
    assert occurrences(view, @link) == 1
  end

  test "a kept link with no name shows the link once", %{conn: conn, me: me} do
    link = "https://venue.local/nameless.ics"
    assert {:ok, _} = Subscriptions.subscribe(me, %{link: link, source: :ical, keys: [:events]})

    {:ok, view, _html} = live(conn, "/settings/user/import")

    assert has_element?(view, "[data-role=kept]", link)
    assert occurrences(view, link) == 1
  end

  test "Sync now makes the link due and queues the tick, and its sync updates the last fetched time",
       %{
         conn: conn,
         me: me
       } do
    subscription = keep!(me)
    {:ok, view, _html} = live(conn, "/settings/user/import")
    assert has_element?(view, "[data-role=kept_status]", "Not fetched yet")
    assert Subscriptions.due() == []

    view |> element("[data-role=sync_now]") |> render_click()

    assert render(view) =~ "Sync started"
    assert [%{id: id}] = Subscriptions.due()
    assert id == subscription.id
    assert_enqueued(worker: Bonfire.Social.Import.SubscriptionsTick)

    # the tick queues the sync of what is due, and the sync fetches the feed
    assert :ok = perform_job(Bonfire.Social.Import.SubscriptionsTick, %{})

    for job <- all_enqueued(worker: Bonfire.Social.Import.SubscriptionSync) do
      assert :ok = perform_job(Bonfire.Social.Import.SubscriptionSync, job.args)
    end

    {:ok, view, _html} = live(conn, "/settings/user/import")
    refute has_element?(view, "[data-role=kept_status]", "Not fetched yet")
    assert has_element?(view, "[data-role=kept_status]", "Last fetched")
  end

  test "no kept link, no list", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/settings/user/import")
    refute has_element?(view, "[data-role=kept_link]")
  end

  test "the interval is picked from the list, and the next fetch follows it", %{
    conn: conn,
    me: me
  } do
    subscription = keep!(me)
    {:ok, view, _html} = live(conn, "/settings/user/import")

    # the feed's own PT1H is in the list
    assert has_element?(view, "[data-role=kept_interval] option[selected][value='60']")

    view |> form("[data-role=kept_interval_form]", %{"interval" => "720"}) |> render_change()

    changed = Subscriptions.get_by_link(me, @link)
    assert Subscriptions.data(changed)["interval"] == 720

    assert abs(
             DateTime.diff(
               changed.time_span.has_beginning,
               DateTime.add(DateTime.utc_now(), 720 * 60, :second),
               :second
             )
           ) <= 5

    assert subscription.id == changed.id
    assert has_element?(view, "[data-role=kept_interval] option[selected][value='720']")
  end

  test "a feed's own interval that isn't in the list is offered as the feed's own", %{
    conn: conn,
    me: me
  } do
    Tesla.Mock.mock_global(fn _ ->
      %Tesla.Env{
        status: 200,
        headers: [{"content-type", "text/calendar"}],
        body:
          ICalFixtures.totnes_path()
          |> File.read!()
          |> String.replace(
            "REFRESH-INTERVAL;VALUE=DURATION:PT1H",
            "REFRESH-INTERVAL;VALUE=DURATION:PT3H"
          )
          |> String.replace("X-PUBLISHED-TTL:PT1H", "X-PUBLISHED-TTL:PT3H")
      }
    end)

    keep!(me)
    {:ok, view, _html} = live(conn, "/settings/user/import")

    assert has_element?(
             view,
             "[data-role=kept_interval] option[selected][value='180']",
             "Feed's own (every 3 hours)"
           )
  end

  test "Stop syncing removes the link from the list, and the events stay", %{conn: conn, me: me} do
    keep!(me)
    before = length(Bonfire.Common.Repo.all(Event))
    assert before == 3

    {:ok, view, _html} = live(conn, "/settings/user/import")
    view |> element("[data-role=stop_syncing]") |> render_click()

    refute has_element?(view, "[data-role=kept_link]")
    assert Subscriptions.list(me) == []
    assert length(Bonfire.Common.Repo.all(Event)) == before
  end
end
