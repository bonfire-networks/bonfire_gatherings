defmodule Bonfire.Gatherings.Web.EventsCalendarGuardTest do
  # widgets render inside the page's process, so a load that failed (eg. a query that timed out) shows as an empty widget, not a crash. The month's days are not cached, so a raise is reported and the calendar has no dots
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  setup do
    account = fake_account!()
    me = fake_user!(account)
    {:ok, conn: conn(user: me, account: account), me: me}
  end

  test "when the month's days fail to load, the calendar shows with no dots", %{conn: conn} do
    # the positive first: the calendar is there
    conn
    |> visit("/events")
    |> wait_async()
    |> assert_has("[data-role=calendar_day]")

    Repatch.patch(Bonfire.Gatherings.Events, :start_days, [mode: :shared], fn _month,
                                                                              _filters,
                                                                              _opts ->
      raise "the query timed out"
    end)

    conn
    |> visit("/events")
    |> wait_async()
    |> assert_has("[data-role=calendar_day]")
    |> refute_has("[data-role=calendar_dot]")
  end
end
