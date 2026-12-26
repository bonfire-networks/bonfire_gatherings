defmodule Bonfire.Gatherings.Web.Routes do
  @behaviour Bonfire.UI.Common.RoutesModule

  defmacro __using__(_) do
    quote do
      # pages anyone can view
      scope "/", Bonfire.Gatherings.Web do
        pipe_through(:browser)

        live("/events", EventsLive, as: :events)
        live("/events/past", EventsLive, :past, as: :events)
        live("/events/category/:category_ref", EventsLive, as: :events)
        live("/events/category/:category_ref/past", EventsLive, :past, as: :events)
        # the upcoming events on a map, filtered as the list is
        live("/events/map", EventsLive, :map, as: :events)
        live("/events/category/:category_ref/map", EventsLive, :map, as: :events)
        live("/events/label/:label_ref/map", EventsLive, :map, as: :events)
        live("/events/category/:category_ref/label/:label_ref/map", EventsLive, :map, as: :events)
        # by a label (what events are about), alone or with a category
        live("/events/label/:label_ref", EventsLive, as: :events)
        live("/events/label/:label_ref/past", EventsLive, :past, as: :events)
        live("/events/category/:category_ref/label/:label_ref", EventsLive, as: :events)

        live("/events/category/:category_ref/label/:label_ref/past", EventsLive, :past,
          as: :events
        )
      end

      # an event's iCalendar file, for whoever may read the event (guests too); the viewer is loaded, so what they may read follows their boundaries
      scope "/", Bonfire.Gatherings.Web do
        pipe_through([:browser, :load_current_user])

        get("/events/:id/calendar.ics", CalendarController, :download)
      end

      # Signed-in tabs keep the same category, label and view when switching between them.
      scope "/", Bonfire.Gatherings.Web do
        pipe_through(:browser)
        pipe_through(:user_required)

        for {path, upcoming, past, map} <- [
              {"/events/my", :my, :my_past, :my_map},
              {"/events/following", :following, :following_past, :following_map}
            ],
            filter <- [
              "",
              "/category/:category_ref",
              "/label/:label_ref",
              "/category/:category_ref/label/:label_ref"
            ] do
          live(path <> filter, EventsLive, upcoming, as: :events)
          live(path <> filter <> "/past", EventsLive, past, as: :events)
          live(path <> filter <> "/map", EventsLive, map, as: :events)
        end
      end

      # pages only guests can view
      scope "/gatherings/", Bonfire.Gatherings.Web do
        pipe_through(:browser)
        pipe_through(:guest_only)
      end

      # pages you need an account to view
      scope "/gatherings/", Bonfire.Gatherings.Web do
        pipe_through(:browser)
        pipe_through(:account_required)
      end

      # pages you need to view as a user
      scope "/gatherings/", Bonfire.Gatherings.Web do
        pipe_through(:browser)
        pipe_through(:user_required)
        # live("/new", NewLive)
      end

      # pages only admins can view
      scope "/gatherings/admin", Bonfire.Gatherings.Web do
        pipe_through(:browser)
        pipe_through(:admin_required)
      end
    end
  end
end
