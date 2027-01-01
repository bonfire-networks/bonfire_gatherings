defmodule Bonfire.Gatherings.Events do
  @moduledoc "Creating, reading and listing native events (`Bonfire.Gatherings.Event`)."
  use Bonfire.Common.Utils
  use Bonfire.Common.Repo
  import Bonfire.Boundaries.Queries

  alias Bonfire.Data.Edges.Edge
  alias Bonfire.Gatherings.Event
  alias Bonfire.Gatherings.RSVP.{Going, Interested}
  alias Bonfire.Gatherings.RSVPs
  alias Bonfire.Social.FeedLoader
  alias Bonfire.Social.Graph.Follows
  alias Bonfire.Social.Objects

  @behaviour Bonfire.Common.QueryModule
  @behaviour Bonfire.Common.ContextModule
  def schema_module, do: Event
  def query_module, do: __MODULE__

  # the audience of FEP-1cbd's `canAttend` that means everyone
  @public_uri "https://www.w3.org/ns/activitystreams#Public"

  # an event made here is built by `ap_publish_activity/4`; a C2S event goes out as the client's own document, which the epic's Federate act finds already stored
  @behaviour Bonfire.Federate.ActivityPub.FederationModules
  def federation_module, do: ["Event", {"Create", "Event"}, {"Update", "Event"}]

  @doc """
  Creates an event by running the `:create` epic configured in `Bonfire.Gatherings.RuntimeConfig`.

  Options: `current_user`, `event_attrs` (`post_content`, `time_span`, optionally `primary_geolocation`), `boundary`, and `membership` (who may attend, a slug of the membership dimension, applied in the transaction that stores the event, so a refused one leaves no event, and before it is sent, as what it says of taking answers is read from it; without one, the creator's default event preset applies, and `false` applies nothing).
  """
  def create(options \\ []) do
    options =
      case options[:event_attrs] do
        nil -> options
        attrs -> Keyword.put(options, :event_attrs, place_or_online_address(attrs))
      end

    # the Federate act sends an event made here through `ap_publish_activity/4`; one made from an AP object is not built again: a C2S event goes out as the client's document (the act finds it stored, as `ap_object`), and an incoming one has a remote creator, so nothing is sent
    run_epic(:create, options)
    |> tap(fn
      {:ok, _} -> forget_upcoming_embed()
      _ -> nil
    end)
  end

  # a place given as a link is where the event happens online: it is kept as its online address, and no place is made (or geocoded) from it
  defp place_or_online_address(%{place: place} = attrs) when is_binary(place) do
    case Bonfire.Common.URIs.web_link(place) do
      nil ->
        attrs

      url ->
        attrs
        |> Map.delete(:place)
        |> Map.update(:extra_info, %{info: %{"online_address" => url}}, fn extra_info ->
          Map.update(
            extra_info,
            :info,
            %{"online_address" => url},
            &Map.put(&1, "online_address", url)
          )
        end)
    end
  end

  defp place_or_online_address(attrs), do: attrs

  # what the upcoming events embed lists may have changed, so its saved copies go (an event passing is not a change: a daily job busts them too, `Bonfire.Gatherings.Workers.BustUpcomingEmbed`)
  defp forget_upcoming_embed,
    do:
      maybe_apply(Bonfire.UI.Common.Widgets, :bust_embed, [:upcoming_events],
        fallback_return: nil
      )

  defp run_epic(type, options, module \\ __MODULE__, on \\ :event) do
    # settings: acts read the user's settings (eg. to check which modules are enabled for them)
    options = repo().maybe_preload_in_opts(options, :current_user, :settings)

    Bonfire.Epics.run_epic(module, type, Keyword.put(options, :on, on))
  end

  @doc "The event's own changeset (its mixins); the epic adds post content, thread, boundaries, activity and creator."
  def base_changeset(event \\ %Event{}, attrs), do: Event.changeset(event, attrs)

  @doc "Reads one event, checking that the viewer may read it."
  def read(id, opts_or_socket_or_current_user \\ []) when is_binary(id) do
    # one object is opened, so `[:read]` unless the caller asks for more; checked once, in `query/2`, as `Bonfire.Poll.Questions.read/2` does
    opts =
      to_options(opts_or_socket_or_current_user)
      |> Keyword.put_new(:verbs, [:read])

    query([id: id], opts)
    |> Objects.read(Keyword.put(opts, :skip_boundary_check, true))
  end

  @doc "Lists events the viewer may see, a page at a time."
  def list_paginated(filters, opts \\ [])

  def list_paginated(filters, opts) when is_list(filters) or is_struct(filters) do
    filters
    |> query_paginated(opts)
    |> Objects.list_paginated(opts)
  end

  @doc """
  The `tags` filter of a list of events by a category and/or a tag (a label), as the events page and its calendar feed (`Bonfire.Gatherings.CalendarFeed`) both use it: `{:ok, %{category: category, tag: tag, tags: groups}}`, where `groups` is a list of lists of ids (an event must be tagged with one of each list: the category and its direct subtopics, and the tag alone), or `[]` when there is neither.

  `category_ref` and `tag_ref` are a username or an id, or `nil`. Each is found with the viewer's read boundary (`current_user` in `opts`), so one they may not read is `{:error, :not_found}` like one that does not exist. Limitations: one level of subtopics (as a group's page lists), the tag has none; needs `bonfire_classify`, else `{:error, :not_found}`.

  Cost: one query for each of `category_ref` and `tag_ref` given, one more for the category's subtopics.
  """
  def tag_groups(category_ref, tag_ref, opts \\ []) do
    opts = to_options(opts)

    with {:ok, category} <- find_category(category_ref, opts),
         {:ok, tag} <- find_category(tag_ref, opts) do
      {:ok,
       %{
         category: category,
         tag: tag,
         tags:
           Enum.reject(
             [
               category && [category.id | subtopic_ids(category, opts)],
               tag && [tag.id]
             ],
             &is_nil/1
           )
       }}
    end
  end

  defp find_category(nil, _opts), do: {:ok, nil}

  defp find_category(ref, opts) do
    case maybe_apply(
           Bonfire.Classify.Categories,
           :get,
           [ref, [[:default], current_user: current_user(opts)]],
           fallback_return: {:error, :not_found}
         ) do
      {:ok, category} -> {:ok, category}
      _ -> {:error, :not_found}
    end
  end

  # the direct subtopics the viewer may see, as a group's page lists them (one level, as there)
  defp subtopic_ids(category, opts) do
    maybe_apply(
      Bonfire.Classify.Categories,
      :list_tree,
      [[:default, parent_category: id(category)], [current_user: current_user(opts)]],
      fallback_return: %{edges: []}
    )
    |> e(:edges, [])
    |> Enums.ids()
  end

  @doc """
  Lists events through the feed loader (`Bonfire.Social.FeedLoader`), so the feed filters apply (`time_span`, `happening_from`, `happening_until`, `sort_by: :starts_at`, `nearby`, `tags`, `time_limit`, ...), a page at a time, as `%{edges: events, page_info: page_info}`: the events are the objects of the activities the feed returns.

  `time` (`:upcoming` or `:past`) sets the defaults, which `filters` override: the side of now, and the order of the start dates (earliest first for upcoming, latest first for past). Options: those of the feed loader (`current_user`, `after`, ...), `feed_name` (`:explore` for Discover by default, `:following` for events posted or boosted by accounts the viewer follows, `:my_events` for events they organise or answered Going or Interested), and `ids` to keep to those events only (eg. a search's hits, `search/2`; none when the list is empty).
  """
  def list_by_feed(time, filters \\ %{}, opts \\ []) when time in [:upcoming, :past] do
    opts = to_options(opts)
    {ids, opts} = Keyword.pop(opts, :ids)

    # the feed reads an empty list of objects as no filter at all, so a search with no hits is answered here
    if ids == [],
      do: %{edges: [], page_info: %Paginator.PageInfo{}},
      else: list_by_feed_ids(time, filters, ids, opts)
  end

  defp list_by_feed_ids(time, filters, ids, opts) do
    filters =
      Map.merge(
        %{
          object_types: ["Event"],
          time_span: if(time == :upcoming, do: :current_and_upcoming, else: :past),
          sort_by: :starts_at,
          sort_order: if(time == :upcoming, do: :asc, else: :desc)
        },
        Map.new(filters)
      )
      |> maybe_put_objects(ids)

    {feed_name, opts} = Keyword.pop(opts, :feed_name, :explore)

    %{edges: edges} = page = event_feed(feed_name, filters, opts)

    %{page | edges: activities_to_events(edges)}
  end

  # Use the same scope for pagination, category counts and calendar dots.
  defp event_feed(:following, filters, opts) do
    with %{} = user <- current_user(opts),
         [_ | _] = outboxes <- followed_outboxes(user) do
      FeedLoader.feed(:custom, Map.put(filters, :feed_ids, outboxes), opts)
    else
      _ -> empty_feed(filters, opts)
    end
  end

  defp event_feed(:my_events, filters, opts) do
    if current_user(opts),
      do: FeedLoader.feed(:my_events, filters, opts),
      else: empty_feed(filters, opts)
  end

  defp event_feed(feed_name, filters, opts), do: FeedLoader.feed(feed_name, filters, opts)

  # The social :my feed also includes notifications and the viewer's own outbox.
  defp followed_outboxes(user) do
    with follows when not is_nil(follows) <- maybe_module(Follows) do
      follows.all_followed_outboxes(user,
        include_followed_categories:
          Bonfire.Common.Settings.get(
            [Bonfire.Social.Feeds, :include, :followed_categories],
            true,
            current_user: user
          ),
        skip_boundary_check: true
      )
    end
  end

  # An empty feed_ids filter means unrestricted. Keep a query for counts and dots too.
  defp empty_feed(filters, opts) do
    empty = fn opts -> where(Bonfire.Social.FeedActivities.base_query(opts), false) end
    FeedLoader.feed(:custom, filters, Keyword.put(opts, :base_query_fun, empty))
  end

  @doc false
  def my_events_query(opts) do
    query = Bonfire.Social.FeedActivities.base_query(opts)
    user_id = current_user_id(opts)
    answers = [Going.__pointers__(:table_id), Interested.__pointers__(:table_id)]

    attending =
      from(e in Edge,
        where: e.subject_id == ^user_id and e.table_id in ^answers,
        select: e.object_id
      )

    # A boost or invitation by the viewer does not make them the organiser.
    where(
      query,
      [activity: a],
      a.id == a.object_id and (a.subject_id == ^user_id or a.object_id in subquery(attending))
    )
  end

  # the feed's objects are pointers to the events, and an event is a virtual with no columns of its own (just its id), so each is made from its pointer's id, in the feed's order; the mixins load by that id (the feed has already left out deleted ones and checked the viewer's boundaries)
  defp activities_to_events(edges) do
    for edge <- edges, id = e(edge, :activity, :object_id, nil), do: %Event{id: id}
  end

  defp maybe_put_objects(filters, ids) when is_list(ids), do: Map.put(filters, :objects, ids)
  defp maybe_put_objects(filters, _), do: filters

  @doc """
  Up to `limit` upcoming events created by the members of `circle` that the viewer (`current_user`) may `:see`, or with no circle every upcoming event whose poster they may `:see`, so someone undiscoverable is left out either way (as `Bonfire.Boundaries.Circles.list_members/2` leaves them out). `preload:` is what to load on them.

  Returns `{:ok, circle, events}` (circle nil without one), or `{:error, :not_found}` when the circle can't be read, has no one to show, or there are no events: a circle the viewer can't read isn't told apart from one that doesn't exist.
  """
  def list_upcoming_by_circle(circle, opts \\ []) do
    opts = to_options(opts)
    {preloads, opts} = Keyword.pop(opts, :preload, [])

    with {:ok, circle, filters} <- circle_filters(circle, opts),
         [_ | _] = events <- list_by_feed(:upcoming, filters, opts) |> e(:edges, []) do
      {:ok, circle, repo().maybe_preload(events, preloads)}
    else
      _ -> {:error, :not_found}
    end
  end

  defp circle_filters(circle, _opts) when circle in [nil, ""],
    do: {:ok, nil, %{subjects: :visible}}

  defp circle_filters(circle, opts) do
    with id when is_binary(id) <- Bonfire.Common.Types.uid(circle),
         {:ok, circle} <- Bonfire.Boundaries.Circles.get(id, opts),
         # the feed reads an empty list of creators as no filter at all, so a circle with no one to show stops here
         [_ | _] = member_ids <- Bonfire.Boundaries.Circles.visible_member_ids(circle, opts) do
      {:ok, circle, %{creators: member_ids}}
    end
  end

  @doc """
  Lists the events the viewer may see that have not ended yet (happening now included: an end still ahead, or with no end the end of the day it starts still ahead), earliest start first, a page at a time.

  The time span is inner-joined (every event has one), so the order can use the index on `has_beginning`.
  """
  def list_upcoming(opts \\ []), do: list_by_time(:upcoming, opts)

  @doc "Lists the events the viewer may see that have ended (the opposite of `list_upcoming/1`: an end passed, or with no end the end of the day it starts passed), most recent start first, a page at a time."
  def list_past(opts \\ []), do: list_by_time(:past, opts)

  # called by `Bonfire.Invite.Links.Invitations`, which finds the context module from the event
  defdelegate invite(inviter, person, event, opts), to: RSVPs

  @doc """
  Invites someone who used an invite link to the event that `inviter` made (`Bonfire.Invite.Links.use_link/2`), as `Bonfire.Gatherings.RSVPs.invite/4` does by name, with the same checks. They then answer it themselves.

  Returns `{:ok, %{invited: true}}`, with `already: true` for someone who was invited or has answered. Refused for an event hosted elsewhere, as only its host offers invitations.
  """
  def accept_invite_link(person, event, inviter, opts \\ [])

  def accept_invite_link(%{} = person, %{} = event, %{} = inviter, opts) do
    event = repo().maybe_preload(event, created: [creator: [character: :peered]])

    if Bonfire.Social.is_local?(event) do
      # read before inviting, which makes it true
      already? = RSVPs.invited_or_answered?(person, event)

      with {:ok, _} <- RSVPs.invite(inviter, person, event, opts),
           do: {:ok, if(already?, do: %{invited: true, already: true}, else: %{invited: true})}
    else
      {:error, :hosted_elsewhere}
    end
  end

  def accept_invite_link(_person, _event, _inviter, _opts), do: {:error, :not_permitted}

  @doc "What an invite link to the event says about it (`Bonfire.Invite.Links.invitation/2`): its name, and whether the person organises it, was invited or has answered. Checks no boundary, as whoever holds the link may read the event."
  def invite_link_preview(event, person) do
    event = repo().maybe_preload(event, [:post_content, :created])

    %{
      type: :event,
      object: event,
      name: e(event, :post_content, :name, nil),
      already:
        not is_nil(person) and
          (e(event, :created, :creator_id, nil) == id(person) or
             RSVPs.invited_or_answered?(person, event)),
      # a private event too, as it is sent inside the invitation
      remote: true
    }
  end

  @doc """
  Whether the event has ended at `now`, by the rule `list_past/1` uses: its end has passed, or with no end the day it starts is over, in the event's time zone (UTC when it has none, or one that is not known).

  Reads the event's loaded `time_span` and queries nothing, so preload it first: it raises on an association that is not loaded. An event with no time span has not ended. For a list of events from the database, filter with `list_past/1` or `list_upcoming/1` instead.
  """
  def ended?(event, now \\ DateTime.utc_now())

  def ended?(%{time_span: %Ecto.Association.NotLoaded{}}, _now),
    do: raise(ArgumentError, "Events.ended?/2 needs the event's time_span preloaded")

  def ended?(%{time_span: %{has_end: %DateTime{} = has_end}}, now),
    do: DateTime.before?(has_end, now)

  def ended?(%{time_span: %{has_beginning: %DateTime{} = has_beginning} = time_span}, now) do
    zone = known_timezone(Map.get(time_span, :timezone)) || "Etc/UTC"

    next_day =
      has_beginning
      |> DateTime.shift_zone!(zone, Tzdata.TimeZoneDatabase)
      |> DateTime.to_date()
      |> Date.add(1)

    # a midnight the zone skips or repeats on a clock change: the later reading
    midnight =
      case DateTime.new(next_day, ~T[00:00:00], zone, Tzdata.TimeZoneDatabase) do
        {:ok, midnight} -> midnight
        {_gap_or_ambiguous, _, later} -> later
      end

    DateTime.before?(midnight, now)
  end

  def ended?(_event, _now), do: false

  # the two differ only in which side of now, and in which direction the start date is walked (the same index either way)
  defp list_by_time(time, opts) do
    opts = to_options(opts)
    dir = if time == :upcoming, do: :asc, else: :desc

    query_base()
    |> join(:inner, [main_object: e], ts in assoc(e, :time_span), as: :object_time_span)
    |> where_time(time, DateTime.utc_now())
    |> maybe_tagged_with(opts[:tags])
    |> maybe_with_ids(opts[:ids])
    |> order_by([object_time_span: ts, main_object: e], [{^dir, ts.has_beginning}, {^dir, e.id}])
    # loaded with the event, which the cursor on the start date reads
    |> preload([object_time_span: ts], time_span: ts)
    # as `paginate:`, which the feed loader's own order options (by id, for a list with no sort) don't replace
    |> Objects.list_paginated(
      Keyword.put(
        opts,
        :paginate,
        Keyword.merge(repo().pagination_opts(opts),
          cursor_fields: [{{:object_time_span, :has_beginning}, dir}, {:id, dir}],
          fetch_cursor_value_fun: &cursor_value/2
        )
      )
    )
  end

  defp cursor_value(event, {:object_time_span, :has_beginning}),
    do: e(event, :time_span, :has_beginning, nil)

  defp cursor_value(event, field), do: Paginator.default_fetch_cursor_value(event, field)

  # only these events (eg. a search's hits, `search/2`); none when the list is empty
  defp maybe_with_ids(query, ids) when is_list(ids),
    do: where(query, [main_object: e], e.id in ^ids)

  defp maybe_with_ids(query, _), do: query

  # the same conditions as the feed's time span filters (`Objects.time_span_where/2`): an event with no end lasts until the end of the day it starts
  defp where_time(query, :upcoming, now),
    do: where(query, ^Objects.time_span_where(:current_and_upcoming, now))

  defp where_time(query, :past, now), do: where(query, ^Objects.time_span_where(:past, now))

  @doc """
  The ids of the categories (topics, groups, labels; not hashtags) that tag the events of a list (`:upcoming` for now), most used first, at most `limit`: the facets of that list, as a search shows only the filters found in its results.

  Counted over every event of the list with no boundary check, and cached instance-wide (`cache: :reset` or `:refresh` to recompute), so a page filters them for its viewer (they may not see every category).
  """
  def category_facets(time \\ :upcoming, opts \\ []) do
    Bonfire.Common.Cache.maybe_apply_cached(
      &category_facets_without_cache/2,
      [time, opts[:limit] || 20],
      Keyword.merge(
        [
          cache_key: "Bonfire.Gatherings.Events.category_facets:#{time}",
          # expire:
          #   Bonfire.Common.Config.get(
          #     [__MODULE__, :category_facets_expire],
          #     to_timeout(minute: 5),
          #     name: l("Event category filters"),
          #     description: l("How long the categories offered as filters on the events page are kept before being counted again.")
          #   )
          expire: category_facets_expire(time)
        ],
        Keyword.take(opts, [:cache])
      )
    )
  end

  # the past changes slowly, so its categories are counted again less often
  defp category_facets_expire(:past),
    do:
      Bonfire.Common.Config.get(
        [__MODULE__, :category_facets_past_expire],
        to_timeout(hour: 1),
        name: l("Past event category filters"),
        description:
          l(
            "How long the categories offered as filters on the past events page are kept before being counted again."
          )
      )

  defp category_facets_expire(_upcoming),
    do:
      Bonfire.Common.Config.get(
        [__MODULE__, :category_facets_expire],
        to_timeout(minute: 5),
        name: l("Event category filters"),
        description:
          l(
            "How long the categories offered as filters on the events page are kept before being counted again."
          )
      )

  @doc """
  As `category_facets/2`, but counted and cached per user and feed (`:my_events` by default, or `feed_name: :following`).

  One counting query per user and feed scope per expiry: the feed's query gives the ids of the events, which are grouped by category in the database.
  """
  def category_facets_my(user, time \\ :upcoming, opts \\ []) do
    feed_name = opts[:feed_name] || :my_events

    # Following can change when the viewer toggles followed categories, even without a new follow.
    scope =
      if feed_name == :following and not is_nil(user),
        do: "following:#{:erlang.phash2(followed_outboxes(user))}",
        else: feed_name

    Bonfire.Common.Cache.maybe_apply_cached(
      &category_facets_my_without_cache/4,
      [user, time, opts[:limit] || 20, feed_name],
      Keyword.merge(
        [
          cache_key: "Bonfire.Gatherings.Events.category_facets:#{scope}:#{id(user)}:#{time}",
          expire: category_facets_expire(time)
        ],
        Keyword.take(opts, [:cache])
      )
    )
  end

  @doc false
  def category_facets_my_without_cache(user, time, limit, feed_name \\ :my_events) do
    event_ids =
      feed_event_ids(
        feed_name,
        %{time_span: if(time == :upcoming, do: :current_and_upcoming, else: :past)},
        user
      )

    from(main_object in Event, as: :main_object)
    |> join(:inner, [main_object: e], f in ^event_ids, on: f.id == e.id, as: :my_events)
    |> count_category_facets(time, limit)
  end

  # the feed's own query, so counts and dots follow the same filters, follows and boundaries as the list
  defp feed_event_ids(feed_name, filters, user) do
    event_feed(
      feed_name,
      Map.merge(%{object_types: ["Event"]}, filters),
      current_user: user,
      return: :query,
      query_with_deferred_join: false,
      # the paginator returns its query when given the option itself (not the page limit, which is dropped below)
      paginate: [limit: 1, return: :query]
    )
    |> exclude(:limit)
    |> exclude(:order_by)
    |> exclude(:select)
    |> exclude(:preload)
    |> select([activity: a], %{id: a.object_id})
    |> subquery()
  end

  @doc """
  The days of `month` on which events start, in `time_zone` (UTC when it is not a known zone), as `Date`s in order: the dots of the events page's calendar (`Bonfire.Gatherings.Web.WidgetEventsCalendarLive`).

  Counted through the feed loader as the list is (`list_by_feed/3`), with the list's own `filters` (its category or label `tags`, `nearby`, …), from the feed `feed_name` (`:explore`, `:following` or `:my_events`), within the viewer's boundaries (`current_user`), so the day of an event they may not see gets no dot. Ended events count too. The list's side of now, dates and order are left out: the month replaces them.

  Not cached: a cached month kept the dots of events created, edited, deleted or hidden since, and deletes and boundary changes happen outside this module, so no cache key could be cleared on every write. It is one query per month shown, on the indexed `has_beginning`.
  """
  def start_days(%Date{} = month, filters \\ %{}, opts \\ []) do
    opts = to_options(opts)
    first = Date.beginning_of_month(month)
    time_zone = Bonfire.Social.FeedFilters.known_time_zone(opts[:time_zone])
    feed_name = opts[:feed_name] || :explore
    user = current_user(opts)

    filters =
      filters
      |> Map.new()
      |> Map.drop([:happening_from, :happening_until, :time_span, :sort_by, :sort_order])

    month =
      Bonfire.Social.FeedFilters.happening_dates(first, Date.end_of_month(first), time_zone)

    event_ids = feed_event_ids(feed_name, Map.merge(filters, month), user)

    # the feed keeps events that overlap the month; a dot is the day an event starts, so only those starting in it
    from(main_object in Event, as: :main_object)
    |> join(:inner, [main_object: e], f in ^event_ids, on: f.id == e.id)
    |> join(:inner, [main_object: e], ts in assoc(e, :time_span), as: :object_time_span)
    |> where(
      [object_time_span: ts],
      ts.has_beginning >= ^month.happening_from and ts.has_beginning < ^month.happening_until
    )
    |> select([object_time_span: ts], ts.has_beginning)
    |> repo().all()
    # shifted in Elixir, not with `AT TIME ZONE`: Postgres may not know a zone Tzdata does
    |> Enum.map(
      &(&1
        |> DateTime.shift_zone!(time_zone, Tzdata.TimeZoneDatabase)
        |> DateTime.to_date())
    )
    |> Enum.uniq()
    |> Enum.sort(Date)
  end

  @doc false
  def category_facets_without_cache(time, limit),
    do: count_category_facets(from(main_object in Event, as: :main_object), time, limit)

  defp count_category_facets(events_query, time, limit) do
    category_table = Bonfire.Common.Types.table_id(Bonfire.Classify.Category)

    events_query
    |> join(:inner, [main_object: e], ts in assoc(e, :time_span), as: :object_time_span)
    |> where_time(time, DateTime.utc_now())
    |> join(:inner, [main_object: e], t in Bonfire.Tag.Tagged, on: t.id == e.id, as: :tagged)
    |> join(:inner, [tagged: t], p in Needle.Pointer,
      on: p.id == t.tag_id and p.table_id == ^category_table and is_nil(p.deleted_at),
      as: :tag
    )
    # |> group_by([tagged: t], t.tag_id)
    # |> order_by([tagged: t], desc: count(t.id), asc: t.tag_id)
    # |> limit(^limit)
    # |> select([tagged: t], t.tag_id)
    # |> repo().all()
    # `limit` of each type (labels apart from topics and groups, as they are shown apart), ranked in the same query
    # |> join(:inner, [tagged: t], c in Bonfire.Classify.Category, on: c.id == t.tag_id, as: :category)
    # |> group_by([tagged: t, category: c], [t.tag_id, c.type])
    # |> select([tagged: t, category: c], %{
    #   id: t.tag_id,
    #   uses: count(t.id),
    #   rank:
    #     over(row_number(),
    #       partition_by: fragment("? = 3", c.type),
    #       order_by: [desc: count(t.id), asc: t.tag_id]
    #     )
    # })
    # each tagged category and its ancestors (its tree `path`), so a parent counts the events of its subtopics, each event once
    |> join(:left, [tagged: t], tr in Bonfire.Classify.Tree, on: tr.id == t.tag_id, as: :tree)
    |> join(
      :inner_lateral,
      [tagged: t, tree: tr],
      a in fragment(
        "SELECT unnest(array_append(coalesce(?, ARRAY[]::uuid[]), ?)) AS id",
        tr.path,
        t.tag_id
      ),
      on: true,
      as: :counted
    )
    |> join(:inner, [counted: a], c in Bonfire.Classify.Category, on: c.id == a.id, as: :category)
    # by the category's own id, typed by its schema (`type(…, Needle.UID)` is not a query type)
    |> group_by([category: c], [c.id, c.type])
    |> select([main_object: e, category: c], %{
      id: c.id,
      uses: count(e.id, :distinct),
      rank:
        over(row_number(),
          partition_by: fragment("? = 3", c.type),
          order_by: [desc: count(e.id, :distinct), asc: c.id]
        )
    })
    |> subquery()
    |> where([f], f.rank <= ^limit)
    |> order_by([f], desc: f.uses, asc: f.id)
    |> select([f], f.id)
    |> repo().all()
  end

  # only the events tagged with one of `tags` (ids or tags, eg. a topic): an `exists` on the tagged rows, so an event with several of them is listed once
  # groups of tags (eg. a category with its subtopics, and a label): tagged with one of each group
  defp maybe_tagged_with(query, [first | _] = groups) when is_list(first),
    do: Enum.reduce(groups, query, &maybe_tagged_with(&2, &1))

  defp maybe_tagged_with(query, tags) when is_list(tags) and tags != [] do
    # as UUIDs, the table's column type (a table source has no schema to cast them)
    tag_uuids =
      for id <- Enums.ids(tags), {:ok, bin} = Needle.UID.dump(id), do: Ecto.UUID.cast!(bin)

    where(
      query,
      [],
      exists(
        from(t in "bonfire_tagged",
          where:
            t.id == parent_as(:main_object).id and
              t.tag_id in type(^tag_uuids, {:array, Ecto.UUID}),
          select: 1
        )
      )
    )
  end

  defp maybe_tagged_with(query, _), do: query

  @doc "The query behind `list_paginated/2`."
  def query_paginated(filters, opts \\ [])

  def query_paginated([], opts), do: query_paginated(query_base(), opts)

  def query_paginated(filters, opts) when is_list(filters) or is_struct(filters),
    do: Objects.list_query(filters, opts)

  def query(filters \\ [], opts \\ nil)

  def query(filters, opts) when is_list(filters) or is_tuple(filters) do
    query_base()
    |> query_filter(filters, nil, nil)
    |> boundarise(main_object.id, opts)
  end

  defp query_base do
    from(main_object in Event, as: :main_object)
    |> proload([:post_content])
  end

  @doc """
  Updates an event's name, summary and body, its time span, its place, and its hashtags and categories.

  `attrs` as for `create/1`'s `event_attrs`, plus `hashtags` (a map, as `Bonfire.Tag.ap_receive_hashtags/1` gives) and `tags`.

  Once saved, an `Update` is sent out for an event made here, unless `skip_federation` is given in `opts`: an update that arrived as an ActivityPub activity (from a remote server, or a C2S client, whose own activity goes out) is not built again.
  """
  def update(creator, %Event{} = event, attrs, opts \\ []) do
    # `tags` too: `Bonfire.Tag.maybe_update_tags/3` compares the new tags with these to know which to remove
    event = repo().preload(event, [:post_content, :time_span, :tags])

    repo().transact_with(fn ->
      with {:ok, _} <- update_post_content(event, attrs[:post_content]),
           {:ok, _} <- update_time_span(event, attrs[:time_span]),
           {:ok, _} <- update_place(event, attrs[:primary_geolocation]),
           {:ok, _} <- update_extra_info(event, attrs[:extra_info]),
           {:ok, event} <-
             Bonfire.Tag.maybe_update_tags(creator, event, Map.take(attrs, [:hashtags, :tags])) do
        {:ok, event}
      end
    end)
    # indexed again once saved, with what it holds now (the index its boundary decides)
    |> tap(fn
      {:ok, event} ->
        # the content, time span, links and place loaded above are from before the update
        event =
          repo().preload(
            event,
            [:post_content, :time_span, :extra_info, primary_geolocation: :geolocation],
            force: true
          )

        maybe_apply(Bonfire.Search, :maybe_index, [event, nil, [current_user: creator]],
          fallback_return: nil
        )

        if !opts[:skip_federation] and Bonfire.Social.federate_outgoing?(creator),
          do: Bonfire.Social.maybe_federate(creator, :edit, event, nil)

        forget_upcoming_embed()

      _ ->
        nil
    end)
  end

  defp update_post_content(_event, nil), do: {:ok, nil}

  defp update_post_content(%{post_content: %{} = content}, attrs),
    do:
      content
      |> Bonfire.Data.Social.PostContent.changeset(sanitise_post_content(attrs))
      |> repo().update()

  defp update_post_content(event, attrs),
    # built at runtime: `bonfire_data_social` is not one of this extension's dependencies, so its struct cannot be expanded when this compiles
    do:
      struct(Bonfire.Data.Social.PostContent, id: event.id)
      |> Bonfire.Data.Social.PostContent.changeset(sanitise_post_content(attrs))
      |> repo().insert()

  # the same sanitising an edited post's content gets, as these attrs reach the changeset as they came
  defp sanitise_post_content(attrs),
    do: Bonfire.Social.PostContents.sanitise_edit(attrs)

  defp update_time_span(_event, nil), do: {:ok, nil}

  defp update_time_span(%{time_span: %{} = span}, attrs),
    do: span |> Bonfire.Data.Time.TimeSpan.changeset(attrs) |> repo().update()

  defp update_time_span(event, attrs),
    do:
      %Bonfire.Data.Time.TimeSpan{id: event.id}
      |> Bonfire.Data.Time.TimeSpan.changeset(attrs)
      |> repo().insert()

  # the links given replace the ones kept (a link not given is removed), and any other key of `info` stays; no attrs leave it as it is
  defp update_extra_info(_event, nil), do: {:ok, nil}

  defp update_extra_info(event, %{info: info}) do
    event = repo().preload(event, :extra_info)
    existing = e(event, :extra_info, :info, nil) || %{}
    new_info = existing |> Map.drop(Event.url_keys()) |> Map.merge(Event.web_urls(info))

    case {event.extra_info, new_info} do
      {nil, empty} when empty == %{} ->
        {:ok, nil}

      {nil, _} ->
        %Bonfire.Data.Identity.ExtraInfo{id: event.id}
        |> Bonfire.Data.Identity.ExtraInfo.changeset(%{info: new_info})
        |> repo().insert()

      {extra_info, _} ->
        extra_info
        |> Bonfire.Data.Identity.ExtraInfo.changeset(%{info: new_info})
        |> repo().update()
    end
  end

  # a place no longer named is removed; the geolocation itself stays
  defp update_place(event, %{geolocation_id: geolocation_id}),
    do: Bonfire.Geolocate.PrimaryGeolocations.set(event, geolocation_id)

  defp update_place(event, _), do: Bonfire.Geolocate.PrimaryGeolocations.remove(event)

  ## search index

  @doc "Whether there is a search index to ask (else `search/2` returns nil and the page offers no search)."
  def search_available? do
    module_enabled?(Bonfire.Search.Indexer) and
      maybe_apply(Bonfire.Search, :adapter, [], fallback_return: nil) not in [nil, false]
  end

  @doc """
  The ids of the events the search index finds for `term`, at most `search_limit` (config, default 100) from each index read, to pass as `ids:` to `list_upcoming/1`, which keeps its own filters, order, paging and the viewer's boundaries. Reads the public index, and the closed one too for a signed-in viewer. Returns nil when there is no search index (the page then offers no search), as `Bonfire.Classify.Categories.search_groups/2` does.
  """
  def search(term, opts \\ []) when is_binary(term) do
    opts = to_options(opts)
    limit = Bonfire.Common.Config.get([__MODULE__, :search_limit], 100)
    indexes = if current_user_id(opts), do: ["public", "closed"], else: ["public"]

    if module_enabled?(Bonfire.Search.Indexer) do
      Enum.reduce_while(indexes, [], fn index, ids ->
        case maybe_apply(
               Bonfire.Search,
               :search,
               [
                 term,
                 %{index: index, raw: true, limit: limit},
                 [],
                 # %{"index_type" => Types.module_to_str(Event)}
                 [index_type: Event]
               ],
               fallback_return: nil
             ) do
          %{} = result -> {:cont, ids ++ (result |> e(:hits, []) |> List.wrap() |> Enums.ids())}
          _ -> {:halt, nil}
        end
      end)
      |> then(&(&1 && Enum.uniq(&1)))
    end
  end

  @doc "The document `Bonfire.Search` indexes for an event, under its own type: its name, summary and body, its creator, and its place. Loads only what isn't loaded yet; given a bare pointer, loads the event first, as a pointer has no place mixin."
  def indexing_object_format(%Needle.Pointer{id: id}) when is_binary(id) do
    case repo().get(Event, id) do
      %Event{} = event -> indexing_object_format(event)
      _ -> nil
    end
  end

  def indexing_object_format(%{id: _} = event) do
    event =
      repo().maybe_preload(
        event,
        [
          :post_content,
          created: [creator: [:profile, :character]],
          primary_geolocation: :geolocation
        ],
        false
      )

    geo = e(event, :primary_geolocation, :geolocation, nil)

    %{
      "id" => id(event),
      "index_type" => Types.module_to_str(Event),
      "post_content" =>
        maybe_apply(Bonfire.Social.PostContents, :indexing_object_format, [
          e(event, :post_content, nil)
        ]),
      "created" =>
        maybe_apply(Bonfire.Me.Integration, :indexing_format_created, [event],
          fallback_return: nil
        ),
      "place" =>
        if(geo,
          do: %{
            "name" => e(geo, :name, nil),
            "mappable_address" => e(geo, :mappable_address, nil)
          }
        )
    }
  end

  def indexing_object_format(_), do: nil

  ## outgoing ActivityPub

  @doc """
  Builds the activity that sends an event made here: its `Create`, or an `Update` for the verbs `:update` and `:edit`, with the event as an FEP-8a8e `Event`.

  The recipients, content, media, interaction policy and addressing are those of a post (`Bonfire.Federate.ActivityPub.AdapterUtils.ap_build_outgoing_object/5`); the event adds `startTime` and `endTime`, `timezone`, `location` (a `Place` for its primary geolocation, and a `VirtualLocation` for its online address), `externalParticipationUrl` and how it takes answers (`with_attendance/1`).
  """
  def ap_publish_activity(subject, verb, event, opts \\ []) do
    id = uid!(event)

    event =
      event
      |> repo().maybe_preload([
        :post_content,
        # with the cover flag of each media (`Bonfire.Files.media_preloader/0`), for the outgoing `image`
        {:media, maybe_apply(Bonfire.Files, :media_preloader, [], fallback_return: [])},
        :created,
        :sensitive,
        :time_span,
        :extra_info,
        primary_geolocation: :geolocation,
        replied: [thread: [:created], reply_to: [:created]],
        tags: [:character]
      ])
      |> Bonfire.Social.Activities.object_preload_create_activity()

    subject = Bonfire.Federate.ActivityPub.AdapterUtils.ap_outgoing_subject(subject, event)

    with {:ok, params} <-
           Bonfire.Federate.ActivityPub.AdapterUtils.ap_build_outgoing_object(
             subject,
             verb,
             event,
             fn object, _context ->
               {object
                |> Map.merge(ap_event_fields(event))
                |> Map.put("id", ap_event_id(verb, event)),
                %{published: DatesTimes.date_from_pointer(id) |> DateTime.to_iso8601()}}
             end,
             recipients_opts: [cc: opts[:cc], verb: verb]
           ),
         # after the policy is merged in, so `canAttend` goes beside the `canReply` and the others it holds
         params =
           Map.update!(
             params,
             :object,
             &with_attendance(&1, Bonfire.Boundaries.Presets.membership_slug(event))
           ) do
      ap_create_or_update(verb, params, Keyword.take(opts, [:skip_delivery]))
    end
  end

  # an edit refers to the event by the id its Create went out with, as for a post
  defp ap_event_id(verb, event) when verb in [:edit, :update],
    do: Bonfire.Federate.ActivityPub.AdapterUtils.federated_object_id(event)

  defp ap_event_id(_verb, event), do: URIs.canonical_url(event)

  defp ap_create_or_update(verb, params, opts) when verb in [:edit, :update],
    do: ActivityPub.update(params, opts)

  defp ap_create_or_update(_verb, params, opts), do: ActivityPub.create(params, opts)

  # what the event adds to the post-like object: the fields `ap_event_attrs/5` reads back
  defp ap_event_fields(event) do
    span = e(event, :time_span, nil)
    info = e(event, :extra_info, :info, nil) || %{}

    # TODO: mark the cover as the event's banner (FEP-8a8e isBannerImage)
    # TODO: event categories (FEP-2fa1 and the legacy category string)
    %{"type" => "Event"}
    |> Enums.maybe_put("startTime", DatesTimes.to_iso8601(e(span, :has_beginning, nil)))
    |> Enums.maybe_put("endTime", DatesTimes.to_iso8601(e(span, :has_end, nil)))
    |> Enums.maybe_put("timezone", e(span, :timezone, nil))
    |> Enums.maybe_put("location", ap_locations(event, info))
    |> Enums.maybe_put("externalParticipationUrl", info["external_participation_url"])
  end

  # a `Place` first (ingest reads the first), then a `VirtualLocation`; none when the event has neither
  defp ap_locations(event, info) do
    case Enum.reject(
           [
             ap_place_json(e(event, :primary_geolocation, :geolocation, nil)),
             ap_virtual_location_json(info["online_address"])
           ],
           &is_nil/1
         ) do
      [] -> nil
      locations -> locations
    end
  end

  defp ap_place_json(%{} = geolocation) do
    geolocation = Bonfire.Geolocate.Geolocations.populate_coordinates(geolocation)

    %{"type" => "Place"}
    |> Enums.maybe_put("name", e(geolocation, :name, nil))
    |> Enums.maybe_put("address", e(geolocation, :mappable_address, nil))
    |> Enums.maybe_put("latitude", e(geolocation, :lat, nil))
    |> Enums.maybe_put("longitude", e(geolocation, :long, nil))
  end

  defp ap_place_json(_), do: nil

  defp ap_virtual_location_json(url) when is_binary(url) and url != "",
    do: %{"type" => "VirtualLocation", "url" => url}

  defp ap_virtual_location_json(_), do: nil

  ## incoming ActivityPub

  def ap_receive_activity(creator, activity, object, extra_opts \\ [])

  # the `ActivityPub.Object` is carried in `extra_opts`, so the Federate act can tie it to the event (and over C2S, send it)
  def ap_receive_activity(creator, activity, %{data: %{}} = ap_object, extra_opts) do
    {ap_object, membership} = fill_attendance(creator, ap_object)

    ap_receive_activity(
      creator,
      activity,
      ap_object.data,
      extra_opts
      |> Keyword.put_new(:ap_object, ap_object)
      |> Keyword.put(:membership, membership)
    )
  end

  # a bare `Event` with no `Create` wrapper: the activity is the object
  def ap_receive_activity(
        creator,
        %{data: %{"type" => "Event"} = data} = activity,
        nil,
        extra_opts
      ),
      do:
        ap_receive_activity(
          creator,
          activity,
          data,
          Keyword.put_new(extra_opts, :ap_object, activity)
        )

  def ap_receive_activity(creator, activity, %{"id" => ap_id} = data, extra_opts) do
    # settings: creating the event and boosting it into its categories both read the creator's settings
    creator = repo().maybe_preload(creator, :settings)
    opts = ap_receive_opts(creator, activity, data, extra_opts)

    case {e(activity, :data, "type", nil), existing_event(ap_id)} do
      {"Update", %Event{} = event} ->
        # qualified, as a bare `update/3` is `Ecto.Query.update/3`, imported by `use Bonfire.Common.Repo`
        with {:ok, event} <-
               __MODULE__.update(creator, event, opts[:event_attrs], skip_federation: true) do
          apply_attendance(creator, event, data, extra_opts[:membership], replace: true)
          {:ok, event}
        end

      _ ->
        with {:ok, event} <- create(opts) do
          apply_attendance(creator, event, data, extra_opts[:membership])

          # into the feeds of the categories it was tagged with, as far as the creator may `:tag` them (as `Bonfire.Social.APActivities` did for events)
          Bonfire.Common.Utils.maybe_apply(
            Bonfire.Tag,
            :maybe_boost_tagged,
            [creator, event, [ap_object: opts[:ap_object]]],
            fallback_return: nil
          )

          # into the feeds of the topics of its FEP-8a8e categories, whoever posted it: the value is the poster's own claim, as a hashtag is, so no `:tag` permission is asked. Only a local event's boost is sent out to the topic's followers elsewhere
          if opts[:category_mirrors] not in [nil, []],
            do:
              Bonfire.Common.Utils.maybe_apply(
                Bonfire.Social.Tags,
                :auto_boost,
                [
                  opts[:category_mirrors],
                  event,
                  [skip_federation: not Bonfire.Social.is_local?(creator)]
                ],
                fallback_return: nil
              )

          {:ok, event}
        end
    end
  end

  # TODO: an event a local client posted can be made bookable too (seat types, tiers), once bookings exist, with our booking form then winning over a client's `externalParticipationUrl`
  # who may join (or ask to join) an event that came in as an AP object, as a membership slug applied to it (`Bonfire.Boundaries.Dimensions`): for a remote event from what its host says of it; for one a local client posted, the slug `fill_attendance/2` settled on (none when the event is sent to an external page). An Update replaces the membership the event had, so a change of `joinMode` takes effect
  defp apply_attendance(creator, event, data, local_slug, opts \\ []) do
    local? = Bonfire.Social.is_local?(creator)
    slug = if local?, do: local_slug, else: remote_membership_slug(data)

    applied =
      if slug,
        do:
          Bonfire.Boundaries.Dimensions.apply_membership(event, slug,
            skip_boundary_check: true,
            # a public event carries the grant to ask (what the public boundary gives, and all that `on_request` is), which invite only must take away for nobody to be let in or to ask
            replace: opts[:replace] == true or slug == "invite_only"
          ),
        else: :ok

    with :ok <- applied do
      cond do
        # whoever can see it may invite to it, one sent to an external page (no slug) included
        slug != "invite_only" -> Bonfire.Gatherings.WhoCanInvite.grant_viewers(event)
        # a local client's invite-only event takes the poster's default of who can invite, as one made in the composer does
        local? -> Bonfire.Gatherings.WhoCanInvite.set_up(event, creator)
        true -> :ok
      end
    end
  end

  @doc """
  The ActivityPub ids of those who organise an event hosted elsewhere, from its stored AP document and what is already held here (nothing is fetched):

    * every actor in its `attributedTo`
    * for one of those that is a group, also the people held as its moderators
    * the actors held here that its FEP-8a8e `organizers` name by id. An entry with only a name and a page (as Lauti sends) is not one

  Empty for an event with no stored document. Limitation: it can only know what was stored, so an `attributedTo` that was reduced to one actor when the event arrived names only that one. Not for an event hosted here, whose organiser is its creator.
  """
  def remote_organisers(event) do
    with {:ok, %{data: data}} <- ActivityPub.Object.get_cached(pointer: event) do
      # the object itself, or embedded in the activity that brought it
      document = if is_map(data["object"]), do: data["object"], else: data

      attributed =
        document["attributedTo"]
        |> List.wrap()
        |> Enum.map(&ActivityPub.Object.get_ap_id/1)
        |> Enum.filter(&is_binary/1)

      Enum.uniq(
        attributed ++
          Enum.flat_map(attributed, &group_moderator_ids/1) ++
          held_organizer_ids(document["organizers"])
      )
    else
      _ -> []
    end
  end

  defp group_moderator_ids(ap_id) do
    with {:ok, %{data: %{"type" => "Group"}, pointer_id: group_id}} when is_binary(group_id) <-
           ActivityPub.Actor.get_cached(ap_id: ap_id) do
      Bonfire.Common.Utils.maybe_apply(Bonfire.Classify.Categories, :moderators, [group_id],
        fallback_return: []
      )
      |> Enum.flat_map(fn moderator ->
        case ActivityPub.Actor.get_cached(pointer: moderator) do
          {:ok, %{ap_id: moderator_ap_id}} -> [moderator_ap_id]
          _ -> []
        end
      end)
    else
      _ -> []
    end
  end

  # a list of entries, or a collection of them
  defp held_organizer_ids(%{"items" => items}), do: held_organizer_ids(items)
  defp held_organizer_ids(%{"orderedItems" => items}), do: held_organizer_ids(items)

  defp held_organizer_ids(entries) do
    entries
    |> List.wrap()
    |> Enum.flat_map(fn
      %{"id" => id} when is_binary(id) -> [id]
      id when is_binary(id) -> [id]
      _ -> []
    end)
    |> Enum.filter(&match?({:ok, _}, ActivityPub.Actor.get_cached(ap_id: &1)))
  end

  @doc """
  The membership slug an event hosted elsewhere gets from what its host's document (the map of an AP `Event`) says of who may attend: `open`, `on_request` or `invite_only`, never nil.

  `joinMode` first (Mobilizon's: `free`, `restricted`, `external`; an absent one is read as `free`), else FEP-1cbd's `canAttend`; a value we do not know grants nothing (`invite_only`). Not for an event hosted here: what its membership is was chosen here (`Bonfire.Boundaries.Presets.membership_slug/1`).
  """
  def remote_membership_slug(%{"joinMode" => mode}) when is_binary(mode) and mode != "" do
    case mode do
      "free" -> "open"
      "restricted" -> "on_request"
      _ -> "invite_only"
    end
  end

  def remote_membership_slug(%{"interactionPolicy" => %{"canAttend" => %{} = can_attend}}) do
    cond do
      present?(can_attend["automaticApproval"]) -> "open"
      present?(can_attend["manualApproval"]) -> "on_request"
      true -> "open"
    end
  end

  def remote_membership_slug(_), do: "open"

  defp present?(value), do: value not in [nil, "", []]

  # An event a local client (C2S) posted says how it takes answers, as a client usually leaves that out and other servers then read "no answers" (Mobilizon reads `joinMode`, FEP-1cbd software `interactionPolicy.canAttend`). Written to the stored AP object before the Federate act sends it, so a later fetch returns the same. Returns the object and the membership slug the event is to be given (nil for none).
  #
  # What the client said of it decides, else the default event preset of the person posting: a client that sends `joinMode: "none"`, or no `joinMode` and no `canAttend`, gets the preset's membership and what it says on the wire; with no such preset, the event starts as "Ask to attend" (`on_request`). A `joinMode` or `canAttend` the client did set is kept, and the event gets the membership it asks for. An `externalParticipationUrl` makes it `external`, with no membership.
  # TODO: let a client's explicit joinMode/canAttend override the account's default
  defp fill_attendance(creator, %{local: true, id: id, data: %{} = data} = ap_object)
       when is_binary(id) do
    {filled, slug} = attendance_of(creator, data)

    with true <- filled != data,
         {:ok, %{data: stored}} <- ActivityPub.Object.update_existing(id, %{data: filled}) do
      {Map.put(ap_object, :data, stored), slug}
    else
      _ -> {ap_object, slug}
    end
  end

  defp fill_attendance(_creator, ap_object), do: {ap_object, nil}

  defp attendance_of(_creator, %{"externalParticipationUrl" => url} = data)
       when url not in [nil, ""],
       do: {with_attendance(data, nil), nil}

  defp attendance_of(creator, data) do
    if data["joinMode"] in [nil, "none"] and
         not present?(get_in(data, ["interactionPolicy", "canAttend"])) do
      # their settings as they are now, which the poster may not have loaded with them
      creator = repo().maybe_preload(creator, :settings, force: true)

      case Bonfire.Gatherings.EventPresets.explicit_key(current_user: creator) do
        # no preset set: a local event posted outside the composer starts as "Ask to attend", so an answer of "going" given before the organiser has set up places or tickets is a request, not a place taken
        nil ->
          {data |> Map.delete("joinMode") |> with_attendance("on_request"), "on_request"}

        key ->
          slug = Bonfire.Gatherings.EventPresets.get(key).membership
          {data |> Map.delete("joinMode") |> with_attendance(slug), slug}
      end
    else
      slug = remote_membership_slug(data)
      {with_attendance(data, slug), slug}
    end
  end

  @doc """
  An event document (the map of an AP `Event`) with how it takes answers, where it says nothing of it, from who may attend it (a slug of the membership dimension, as `Bonfire.Boundaries.Presets.membership_slug/1` reads it off an event): `joinMode`, and who may attend as `interactionPolicy.canAttend`, beside what the policy already holds (eg. `canReply`).

  - `open`: `free`, with the event's audience approved automatically.
  - `on_request`: `restricted`, with the event's audience approved manually.
  - `invite_only`: `invite`, with no one approved.
  - `local:members`: `invite`, with only the event's author (`attributedTo`) approved: people of other instances are not let in, and there is no way to name only the people of this instance on the wire.

  An event that sends people elsewhere to answer is `external`, and states no `canAttend`, whatever its slug.
  """
  def with_attendance(%{"externalParticipationUrl" => url} = data, _slug)
      when url not in [nil, ""],
      do: Map.put_new(data, "joinMode", "external")

  def with_attendance(data, slug) do
    {join_mode, can_attend} = attendance_fields(slug, data)

    data
    |> Map.put_new("joinMode", join_mode)
    |> Map.update("interactionPolicy", %{"canAttend" => can_attend}, fn
      %{} = policy -> Map.put_new(policy, "canAttend", can_attend)
      other -> other
    end)
  end

  defp attendance_fields("open", data), do: {"free", %{"automaticApproval" => audience(data)}}

  defp attendance_fields("on_request", data),
    do: {"restricted", %{"manualApproval" => audience(data)}}

  # people elsewhere are not let in, and FEP-1cbd has no way to name only the people of this instance, so only the author is approved
  defp attendance_fields("local:members", data),
    do: {"invite", %{"automaticApproval" => author(data)}}

  defp attendance_fields(_invite_only, _data), do: {"invite", %{}}

  # the AP id of who made the event
  defp author(%{"attributedTo" => %{"id" => id}}) when is_binary(id), do: [id]
  defp author(%{"attributedTo" => id}) when is_binary(id), do: [id]
  defp author(_data), do: []

  # who the event is addressed to (so everyone only for a public event); an event that names no one is read as public
  defp audience(data) do
    case Enum.uniq(List.wrap(data["to"]) ++ List.wrap(data["cc"])) do
      [] -> [@public_uri]
      audience -> audience
    end
  end

  defp existing_event(ap_id) do
    with {:ok, %{pointer_id: id}} when is_binary(id) <-
           ActivityPub.Object.get_cached(ap_id: ap_id) do
      repo().get(Event, id)
    else
      _ -> nil
    end
  end

  defp ap_receive_opts(creator, activity, data, extra_opts) do
    activity_data = e(activity, :data, nil) || %{}
    adapter = Bonfire.Federate.ActivityPub.AdapterUtils

    is_public? = adapter.is_public?(activity, extra_opts[:ap_object] || activity)
    direct_recipients = adapter.all_known_recipient_characters(activity_data, data)

    {boundary, to_circles} =
      adapter.recipients_boundary_circles(
        direct_recipients,
        activity,
        is_public?,
        data["interactionPolicy"]
      )

    # the mirrors of its FEP-8a8e categories, tagged and then boosted into
    # category_mirrors = fep_8a8e_categories(data, creator)
    # with the topics of the values its `Category` tags are named after (eg. Lauti's "Music"), which then make no topic of their own
    {named_keys, other_tags} = split_value_named_tags(data["tag"], creator)

    category_mirrors =
      fep_8a8e_categories(data, creator, named_keys)

    [
      current_user: creator,
      boundary: boundary,
      to_circles: to_circles,
      # who may attend is settled after the event is made, from what the AP object says of it (`apply_attendance/5`), not from the creator's default
      membership: false,
      category_mirrors: category_mirrors,
      event_attrs:
        ap_event_attrs(
          creator,
          activity_data,
          Map.put(data, "tag", other_tags),
          direct_recipients,
          category_mirrors
        )
        # the id the AP object may already have reserved (a C2S object's id URL carries it), as `Bonfire.Posts` does: `Outgoing` then recognises the object as the event, and over C2S sends the client's own Create instead of asking this module to build one
        |> Enums.maybe_put(:id, e(extra_opts[:ap_object], :pointer_id, nil))
    ]
    |> Keyword.merge(Keyword.take(extra_opts, [:publish_in, :ap_object]))
  end

  # the AS2 / FEP-8a8e fields the event models; the rest stay readable in its cached AP document
  defp ap_event_attrs(creator, activity_data, data, direct_recipients, category_mirrors) do
    attrs =
      Bonfire.Social.PostContents.ap_receive_attrs_prepare(
        creator,
        activity_data,
        data,
        direct_recipients
      )

    attrs
    |> Map.merge(%{
      time_span: %{
        has_beginning: Bonfire.Common.DatesTimes.to_date_time(data["startTime"]),
        has_end: Bonfire.Common.DatesTimes.to_date_time(data["endTime"]),
        # an unknown zone is dropped rather than refusing the event, and one the sender left out or got wrong comes from the offset of the start time
        timezone: known_timezone(data["timezone"]) || offset_timezone(data["startTime"])
      },
      # tags: List.wrap(attrs[:tags]) ++ ap_category_tags(data["tag"], creator),
      tags:
        List.wrap(attrs[:tags]) ++
          ap_category_tags(data["tag"], creator) ++ category_mirrors,
      uploaded_media:
        Bonfire.Files.ap_receive_attachments(creator, attrs[:primary_image], attrs[:attachments])
    })
    # |> Enums.maybe_put(:primary_geolocation, ap_place(data["location"]))
    # |> Enums.maybe_put(:primary_geolocation, ap_place(data["location"], creator))
    # the links, always given (empty when the event has none) so an Update that drops one clears it
    |> Map.put(:extra_info, %{
      info: %{
        "external_participation_url" => data["externalParticipationUrl"],
        "online_address" =>
          data["onlineAddress"] || virtual_location_url(data["location"]) ||
            website_link_url(data["attachment"])
      }
    })
    |> put_ap_place(List.wrap(data["location"]))
  end

  # an event may list several locations (Gancio puts the `VirtualLocation` first): the first stored `Place` among them, else the first one with no `id`
  defp put_ap_place(attrs, locations) do
    case Enum.find_value(locations, &ap_place/1) do
      nil -> Enums.maybe_put(attrs, :place, Enum.find_value(locations, &ap_place_without_id/1))
      geolocation -> Map.put(attrs, :primary_geolocation, geolocation)
    end
  end

  # Mobilizon sends the link set as an event's online address as an `attachment` named "Website", leaving `onlineAddress` null. The library moves a received link's `href` into `url`
  defp website_link_url(attachments) do
    Enum.find_value(List.wrap(attachments), fn
      %{"type" => "Link", "name" => "Website", "url" => [%{"href" => url} | _]} -> url
      %{"type" => "Link", "name" => "Website", "href" => url} -> url
      _ -> nil
    end)
  end

  @doc "The IANA zone if known, else nil."
  def known_timezone(zone) when is_binary(zone),
    do: if(Tzdata.zone_exists?(zone), do: zone)

  def known_timezone(_), do: nil

  @doc "The `Etc/GMT±N` zone of a time's whole-hour offset (its sign is inverted, as in IANA: `+02:00` is `Etc/GMT-2`), else nil: for `Z`, `+00:00`, `-00:00`, an offset with minutes, or no offset."
  def offset_timezone(time) when is_binary(time) do
    with [_, sign, hours, "00"] <- Regex.run(~r/T.*([+-])(\d{2}):?(\d{2})$/, time),
         hours when hours != 0 <- String.to_integer(hours) do
      known_timezone("Etc/GMT#{if sign == "+", do: "-", else: "+"}#{hours}")
    else
      _ -> nil
    end
  end

  def offset_timezone(_), do: nil

  # the link of the first `VirtualLocation` among the event's locations, as FEP-8a8e says where an online event takes place (`onlineAddress` is Mobilizon's own); kept only if it is a web URL, by `Event.web_urls/1`
  defp virtual_location_url(location) do
    Enum.find_value(List.wrap(location), fn
      %{"type" => "VirtualLocation", "url" => url} when is_binary(url) -> url
      _ -> nil
    end)
  end

  # the Geolocation the nested ingest made of the event's `Place` (Geolocate declares "Place"); an id-less Place has none
  defp ap_place(%{"id" => id}), do: ap_place(id)

  # only a stored `Place` (which Geolocate makes a Geolocation): a `location` that is anything else (eg. a Note) leaves the event without a place, rather than refusing it
  defp ap_place(id) when is_binary(id) do
    with {:ok, %{pointer_id: pointer_id, data: %{"type" => "Place"}}} when is_binary(pointer_id) <-
           ActivityPub.Object.get_cached(ap_id: id) do
      %{geolocation_id: pointer_id}
    else
      _ -> nil
    end
  end

  defp ap_place(_), do: nil

  # # the Place of the nested ingest (one with an `id`), else one with no `id`, as a C2S client sends it (eg. Lauti), made a Geolocation here (Geolocate's own reading of a Place: name, summary, latitude and longitude)
  # defp ap_place(location, creator) do
  #   ap_place(location) || ap_place_without_id(List.wrap(location) |> List.first(), creator)
  # end

  # defp ap_place_without_id(%{"type" => "Place"} = place, creator)
  #      when not is_map_key(place, "id") do
  #   if place["name"] || (place["latitude"] && place["longitude"]) do
  #     case Bonfire.Common.Utils.maybe_apply(
  #            Bonfire.Geolocate.Geolocations,
  #            :ap_receive_activity,
  #            [creator, nil, %{data: place}],
  #            fallback_return: nil
  #          ) do
  #       {:ok, %{id: geolocation_id}} -> %{geolocation_id: geolocation_id}
  #       _ -> nil
  #     end
  #   end
  # end

  # a Place with no `id`, as a C2S client sends it (eg. Lauti), read as the attrs of a Geolocation (Geolocate's own reading of a Place: name, summary, latitude and longitude), which the epic's `Bonfire.Geolocate.Acts.PrimaryGeolocation` makes with the event
  defp ap_place_without_id(%{"type" => "Place"} = place) when not is_map_key(place, "id") do
    if place["name"] || (place["latitude"] && place["longitude"]) do
      Bonfire.Common.Utils.maybe_apply(Bonfire.Geolocate.Geolocations, :ap_attrs, [place],
        fallback_return: nil
      )
    end
  end

  defp ap_place_without_id(_), do: nil

  # the event's FEP-8a8e `category` values (known ones only) become tags of the local mirrors of those categories, whoever posted it
  # the values that a local poster's `Category` tags (event types or no scheme; a `…#Topic` one is a label's business) are named after, and the tags left for `ap_category_tags/2`
  defp split_value_named_tags(tags, creator) do
    tags = List.wrap(tags)

    if Bonfire.Social.is_local?(creator) do
      Enum.reduce(tags, {[], []}, fn
        %{"type" => "Category", "name" => name} = item, {keys, rest} ->
          case not topic_scheme?(item) && Bonfire.Gatherings.EventCategories.key_for_name(name) do
            key when is_binary(key) -> {[key | keys], rest}
            _ -> {keys, [item | rest]}
          end

        item, {keys, rest} ->
          {keys, [item | rest]}
      end)
      |> then(fn {keys, rest} -> {Enum.reverse(keys), Enum.reverse(rest)} end)
    else
      {[], tags}
    end
  end

  defp topic_scheme?(%{"inScheme" => scheme}) when is_binary(scheme),
    do: String.ends_with?(scheme, "#Topic")

  defp topic_scheme?(_), do: false

  defp fep_8a8e_categories(data, creator, named_keys) do
    alias Bonfire.Gatherings.EventCategories

    case Enum.uniq(
           Enum.filter(EventCategories.from_object(data), &EventCategories.known?/1) ++ named_keys
         ) do
      [] ->
        []

      # keys -> fep_8a8e_categories(keys, creator, categories_parent(creator))
      # the parent is looked up (or made) only if a category's topic is being made
      keys ->
        value_topics(keys, creator, fn -> categories_parent(creator) end)
    end
  end

  # the topic the category topics are made under, if one is configured (by its username), made the first time it is needed
  defp categories_parent(creator) do
    case Bonfire.Common.Config.get([__MODULE__, :categories_parent], nil,
           name: l("Parent of event category topics"),
           description:
             l(
               "The username of a topic that the topics made for event categories (eg. Music) are put under. None by default."
             )
         ) do
      username when is_binary(username) and username != "" ->
        case Bonfire.Common.Utils.maybe_apply(
               Bonfire.Classify.Categories,
               :get_or_create_topic,
               [%{username: username, name: String.capitalize(username)}, creator],
               fallback_return: nil
             ) do
          {:ok, parent} -> parent
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp value_topics(keys, creator, parent) do
    # alias Bonfire.Gatherings.EventCategories
    #
    # for key <- keys,
    #     {:ok, category} <- [
    #       # Bonfire.Common.Utils.maybe_apply(
    #       #   Bonfire.Classify.Categories,
    #       #   :get_or_create_mirror,
    #       #   [
    #       #     EventCategories.iri(key),
    #       #     %{name: EventCategories.label(key), username: EventCategories.username(key)},
    #       #     creator
    #       #   ],
    #       #   fallback_return: nil
    #       # )
    #       # a local topic per value, as this instance's own events use them too
    #       Bonfire.Common.Utils.maybe_apply(
    #         Bonfire.Classify.Categories,
    #         :get_or_create_topic,
    #         [
    #           %{name: EventCategories.label(key), username: EventCategories.username(key)}
    #           |> Enums.maybe_put(:parent_category, parent),
    #           creator
    #         ],
    #         fallback_return: nil
    #       )
    #     ] do
    #   category
    # end
    for key <- keys, {:ok, category} <- [value_topic(key, creator, parent, [])], do: category
  end

  # a local topic per value, as this instance's own events use them too: under the value the instance groups it under (`EventCategories.parent_key/1`), else under the parent of all of them. The parents are only looked up (or brought back, or made) when this one is being made or brought back
  defp value_topic(key, creator, root_parent, seen) do
    alias Bonfire.Gatherings.EventCategories

    if EventCategories.as_label?(key),
      do: value_label(key, creator),
      else: value_topic_under(key, creator, root_parent, seen)
  end

  # a value the instance makes a label (what an event is about): under the "Events" label, ungrouped
  defp value_label(key, creator) do
    alias Bonfire.Gatherings.EventCategories

    Bonfire.Common.Utils.maybe_apply(
      Bonfire.Classify.Categories,
      :get_or_create_topic,
      [
        %{
          name: EventCategories.label(key),
          username: EventCategories.username(key),
          type: :label,
          parent_category: fn -> EventCategories.events_label() end
        },
        creator,
        # the "Events" label is made by the system, not chosen by the poster, who needs no `:create` on it
        [skip_parent_create_check: true]
      ],
      fallback_return: nil
    )
  end

  defp value_topic_under(key, creator, root_parent, seen) do
    alias Bonfire.Gatherings.EventCategories

    parent =
      case EventCategories.parent_key(key) do
        parent_key when is_binary(parent_key) ->
          # a grouping configured in a loop would never end
          if parent_key in [key | seen],
            do: root_parent,
            else: fn ->
              case value_topic(parent_key, creator, root_parent, [key | seen]) do
                {:ok, parent} -> parent
                _ -> nil
              end
            end

        _ ->
          root_parent
      end

    Bonfire.Common.Utils.maybe_apply(
      Bonfire.Classify.Categories,
      :get_or_create_topic,
      [
        %{name: EventCategories.label(key), username: EventCategories.username(key)}
        |> Enums.maybe_put(:parent_category, parent),
        creator,
        # the parent is the configured one or the value's group, made by the code and not chosen by the poster
        [skip_parent_create_check: true]
      ],
      fallback_return: nil
    )
  end

  # FEP-9b2b `Category` tags become tags of local topics, only when a local user posted it for now (as `Bonfire.Social.APActivities` does)
  defp ap_category_tags(tags, creator) do
    if Bonfire.Social.is_local?(creator),
      do:
        Bonfire.Common.Utils.maybe_apply(
          Bonfire.Classify.Categories,
          :ap_receive_category_tags,
          # [List.wrap(tags), creator],
          # named as the event category topics are, and what an event is about (a `#Topic`, Lauti's "topics") a label under the "Events" label
          [
            List.wrap(tags),
            creator,
            [
              username_suffix: "_events",
              label_schemes: ["#Topic"],
              # the "Events" label is made by the system, not chosen by the poster, who needs no `:create` on it
              skip_parent_create_check: true,
              label_parent: fn -> Bonfire.Gatherings.EventCategories.events_label() end
            ]
          ],
          fallback_return: []
        ),
      else: []
  end
end
