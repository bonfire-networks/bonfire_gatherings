defmodule Bonfire.Gatherings.Web.UpcomingEventsWidgetGuardTest do
  # widgets render inside the page's process, so a load that failed (eg. a query that timed out) gives a value the template renders as "nothing", not a crash. The cache keeps the failure for a few minutes (see `Bonfire.Common.CacheTest`, "with guard: true"); this checks what the loader gives meanwhile, and that a good load is kept for every viewer who counts as the same circle
  use Bonfire.Gatherings.ConnCase, async: false

  alias Bonfire.Common.Cache
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.Web.WidgetUpcomingEventsLive

  # a limit no widget uses, so the key is this test's own
  @limit 7

  defp hours(n), do: DateTime.add(DateTime.utc_now(), n * 3600, :second)

  defp event!(user, name) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: "public",
        event_attrs: %{
          post_content: %{name: name},
          time_span: %{has_beginning: hours(24), has_end: hours(26)}
        }
      )

    event
  end

  defp clear_on_exit(circle, viewer) do
    on_exit(fn ->
      Cache.remove(WidgetUpcomingEventsLive.cache_key(circle, viewer, @limit), async: false)
    end)
  end

  test "while a failed load is kept in the cache, the widget has nothing to show" do
    viewer = fake_user!()
    clear_on_exit(nil, viewer)

    Cache.put(
      WidgetUpcomingEventsLive.cache_key(nil, viewer, @limit),
      {:error, %RuntimeError{message: "the query timed out"}},
      async: false
    )

    assert WidgetUpcomingEventsLive.load(nil, viewer, @limit) == nil
  end

  test "a load that raises gives nothing to show, and is not run again while the failure is kept" do
    viewer = fake_user!()
    clear_on_exit(nil, viewer)
    parent = self()

    Repatch.patch(Bonfire.Gatherings.Events, :list_upcoming_by_circle, fn _circle, _opts ->
      send(parent, :queried)
      raise "the query timed out"
    end)

    assert WidgetUpcomingEventsLive.load(nil, viewer, @limit) == nil
    assert_received :queried

    assert WidgetUpcomingEventsLive.load(nil, viewer, @limit) == nil
    refute_received :queried
  end

  test "signed-in viewers share one cached list, so it holds no event only one of them may see, and guests have their own" do
    author = fake_user!()
    first = fake_user!()
    second = fake_user!()
    clear_on_exit(nil, first)
    clear_on_exit(nil, nil)

    event!(author, "Shared garden party")

    assert WidgetUpcomingEventsLive.cache_key(nil, first, @limit) ==
             WidgetUpcomingEventsLive.cache_key(nil, second, @limit)

    refute WidgetUpcomingEventsLive.cache_key(nil, first, @limit) ==
             WidgetUpcomingEventsLive.cache_key(nil, nil, @limit)

    # the positive first
    assert {nil, [_ | _]} = WidgetUpcomingEventsLive.load(nil, first, @limit)

    # the second viewer is served the first's load, not another query
    Repatch.patch(Bonfire.Gatherings.Events, :list_upcoming_by_circle, fn _circle, _opts ->
      raise "should have been served from the cache"
    end)

    assert {nil, [_ | _]} = WidgetUpcomingEventsLive.load(nil, second, @limit)
  end

  test "a signed-in viewer's list has local events, a guest's doesn't, and neither has one only its author may see" do
    author = fake_user!()
    viewer = fake_user!()
    clear_on_exit(nil, viewer)
    clear_on_exit(nil, nil)

    names = fn loaded ->
      with {_circle, events} <- loaded, do: Enum.map(events, &Bonfire.Common.Enums.id/1)
    end

    public = event!(author, "Public garden party")

    {:ok, local} =
      Events.create(
        current_user: author,
        boundary: "local",
        event_attrs: %{
          post_content: %{name: "Local garden party"},
          time_span: %{has_beginning: hours(24), has_end: hours(26)}
        }
      )

    {:ok, private} =
      Events.create(
        current_user: author,
        boundary: "mentions",
        event_attrs: %{
          post_content: %{name: "Private garden party"},
          time_span: %{has_beginning: hours(24), has_end: hours(26)}
        }
      )

    signed_in = names.(WidgetUpcomingEventsLive.load(nil, viewer, @limit))
    guest = names.(WidgetUpcomingEventsLive.load(nil, nil, @limit))

    # the positive first
    assert public.id in signed_in
    assert local.id in signed_in
    assert public.id in guest
    refute local.id in guest
    refute private.id in signed_in
    refute private.id in guest
  end

  # a circle someone picked for the widget may be one only they can read, so its list is loaded as them and kept for them alone
  test "with a circle picked, each viewer has their own cached list" do
    first = fake_user!()
    second = fake_user!()
    {:ok, circle} = Bonfire.Boundaries.Circles.create(first, %{named: %{name: "my circle"}})

    {:ok, _} =
      Bonfire.Boundaries.Circles.add_to_circles(second, circle, skip_boundary_check: true)

    event!(second, "Circle garden party")
    clear_on_exit(circle, first)

    refute WidgetUpcomingEventsLive.cache_key(circle, first, @limit) ==
             WidgetUpcomingEventsLive.cache_key(circle, second, @limit)

    assert {%{id: circle_id}, _events} = WidgetUpcomingEventsLive.load(circle, first, @limit)
    assert circle_id == circle.id
  end

  test "it can be cleared by hand" do
    viewer = fake_user!()
    clear_on_exit(nil, viewer)

    Cache.put(
      WidgetUpcomingEventsLive.cache_key(nil, viewer, @limit),
      {:ok, nil, []},
      async: false
    )

    WidgetUpcomingEventsLive.load(nil, viewer, @limit, cache: :reset)

    assert {:ok, nil} = Cache.get(WidgetUpcomingEventsLive.cache_key(nil, viewer, @limit))
  end
end
