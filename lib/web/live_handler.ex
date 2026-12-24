defmodule Bonfire.Gatherings.LiveHandler do
  @moduledoc "`create_event` from the composer, as `Bonfire.Poll.LiveHandler` handles `create_poll`."
  use Bonfire.UI.Common.Web, :live_handler

  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.RSVPs
  alias Bonfire.Gatherings.Web.NewEventButtonLive

  # the answers a button may send, by name (never turn a client string into an atom)
  @answers %{"going" => :going, "interested" => :interested, "not_going" => :not_going}

  # a click on an item of the event page's "Add to calendar" menu (`Bonfire.Gatherings.Web.AddToCalendarLive`, stateless, so the page's socket): moves it to the top of the member's own menu order, with one settings write unless it is already first
  def handle_event("calendar_used", %{"id" => provider_id}, socket) do
    case Bonfire.Gatherings.Calendar.move_to_top(provider_id, assigns(socket)[:__context__]) do
      :ok -> {:noreply, socket}
      {:error, error} -> {:noreply, assign_error(socket, error)}
    end
  end

  # from the event page's RSVP block (`Bonfire.Gatherings.Web.EventRSVPLive`, a stateful component, so the socket is its own)
  def handle_event("rsvp", %{"answer" => answer}, socket) when is_map_key(@answers, answer) do
    current_user = current_user_required!(socket)
    event = event_to_answer(socket)

    # answering interested or not going while a request is pending takes it back, here and at the event's host
    RSVPs.answer(current_user, event, Map.fetch!(@answers, answer))
    |> after_answer(socket, current_user, event)
  end

  def handle_event("rsvp_withdraw", _params, socket) do
    current_user = current_user_required!(socket)
    event = event_to_answer(socket)

    # only a request sent to another instance has to be withdrawn there too
    result =
      RSVPs.withdraw_request(current_user, event,
        skip_federation: Bonfire.Social.is_local?(event)
      )

    {:noreply, socket} = after_answer(result, socket, current_user, event)

    {:noreply, maybe_say_approved(socket, result)}
  end

  # Disabled: the list of requests on the event's page decides them with `Bonfire.UI.Social.Activity.JoinRequestActionsLive` (event `Bonfire.Social.Requests:review`), so nothing sends this any more. Delete once that has settled.
  # def handle_event("rsvp_decide", %{"request_id" => request_id, "decision" => decision}, socket)
  #     when decision in ["accept", "decline"] do
  #   current_user = current_user_required!(socket)
  #   event = e(assigns(socket), :object, nil)
  #
  #   with {:ok, requests} <- RSVPs.list_requests_for_organiser(current_user, event),
  #        %{request: request} <- Enum.find(requests, &(&1.request.id == request_id)),
  #        {:ok, _} <-
  #          if(decision == "accept",
  #            do: RSVPs.accept_request(current_user, request),
  #            else: RSVPs.decline_request(current_user, request)
  #          ) do
  #     {:noreply,
  #      assign(socket,
  #        counts: RSVPs.counts(event),
  #        answers_list: organiser_list(current_user, event),
  #        requests_list: requests_list(current_user, event)
  #      )}
  #   else
  #     other ->
  #       error(other, "Could not decide the request")
  #       {:noreply, assign_error(socket, l("Could not save your decision"))}
  #   end
  # end

  # Change, in place of the buttons once the viewer answered: brings them back
  def handle_event("rsvp_change", _params, socket),
    do: {:noreply, assign(socket, editing: true, acted: true)}

  # from the invite picker (`Bonfire.Gatherings.Web.InvitePickerLive`): the people picked, and the members of the circles picked (only those the inviter may see), each invited with `RSVPs.invite/4`, which refuses where the inviter may not
  def handle_event("invite", %{"event" => event_id} = params, socket) do
    current_user = current_user_required!(socket)

    with {:ok, event} <- Bonfire.Common.Needles.get(event_id, current_user: current_user),
         {invited, failures} when invited > 0 or failures != [] <-
           invite_all(current_user, event, params) do
      socket =
        if invited > 0, do: assign_flash(socket, :info, invited_text(invited)), else: socket

      {:noreply, flash_failures(socket, failures)}
    else
      {0, []} ->
        {:noreply, assign_error(socket, l("Pick who to invite"))}

      other ->
        error(other, "Could not find the event to invite to")
        {:noreply, assign_error(socket, l("Could not invite them"))}
    end
  end

  def handle_event("create_event", %{"post" => post_params} = params, socket) do
    handle_event("create_event", Map.merge(Map.drop(params, ["post"]), post_params), socket)
  end

  def handle_event("create_event", params, socket) do
    current_user = current_user_required!(socket)

    {to_circles, verb_grants} =
      maybe_apply(Bonfire.Posts.LiveHandler, :transform_circles_for_backend, [params],
        fallback_return: {[], []}
      )

    with true <-
           NewEventButtonLive.local_creation?() ||
             {:error, l("Creating events is not enabled on this instance")},
         {:ok, event_attrs} <- event_attrs(params),
         # an upload placed in the description gets its stored URL there
         {event_attrs, uploaded_media} when is_map(event_attrs) <-
           Bonfire.UI.Common.live_upload_files_into(
             event_attrs,
             current_user,
             params["upload_metadata"],
             socket
           ),
         # {event_attrs, place} =
         #   event_attrs
         #   |> Map.put(:uploaded_media, uploaded_media)
         #   |> maybe_put_place(trimmed(params["place"]), current_user),
         # the place is made by the epic, with the event
         event_attrs =
           event_attrs
           |> Map.put(:uploaded_media, uploaded_media)
           |> Map.put(:place, trimmed(params["place"])),
         {:ok, event} <-
           Events.create(
             current_user: current_user,
             event_attrs: event_attrs,
             boundary: e(params, "to_boundaries", nil) |> List.wrap() |> List.first(),
             to_circles: to_circles,
             verb_grants: verb_grants,
             context_id: e(params, "context_id", nil),
             membership: attendance_slug(params, current_user),
             # who may invite people to it, if it is invite only: the form's `policy_who_can_invite`, else the person's default
             who_can_invite:
               Bonfire.Gatherings.WhoCanInvite.cast(e(params, "policy_who_can_invite", nil))
           ) do
      # |> drop_place_on_error(place) do
      # the people picked in the form are invited once the event exists (its grants are in place), and those who cannot be are told, without failing the event
      {invited, failures} = invite_all(current_user, event, params)

      {:noreply,
       socket
       |> Bonfire.UI.Common.SmartInput.LiveHandler.reset_input()
       |> assign_flash(
         :info,
         "<span>#{l("Posted!")}#{if invited > 0, do: " " <> invited_text(invited)}</span> <a href='#{path(event)}' target='_top' class='ml-2 link link-hover font-medium text-primary'>#{l("Show")} →</a>"
       )
       |> flash_failures(failures)}
    else
      {:error, message} when is_binary(message) ->
        {:noreply, assign_error(socket, message)}

      other ->
        error(other, "Could not create the event")
        {:noreply, assign_error(socket, l("Could not create your event"))}
    end
  end

  # invites the people picked, and the members of the circles picked, one by one: `{how many were invited, [{name, reason}] for those who could not be}`
  defp invite_all(current_user, event, params) do
    {invitees, unavailable} = invitees(current_user, params)

    results =
      for invitee <- invitees do
        {invitee, RSVPs.invite(current_user, invitee, event, [])}
      end

    {Enum.count(results, &match?({_, {:ok, _}}, &1)),
     for({invitee, {:error, reason}} <- results, do: {invitee_name(invitee), error_text(reason)}) ++
       for(_id <- unavailable, do: {l("someone"), l("not available")})}
  end

  defp invitee_name(invitee),
    do: e(invitee, :profile, :name, nil) || e(invitee, :character, :username, nil) || l("someone")

  defp error_text(reason) when is_binary(reason), do: reason
  defp error_text(:event_ended), do: l("This event has ended")
  defp error_text(_reason), do: l("not possible")

  defp invited_text(invited),
    do: lp("%{count} person invited", "%{count} people invited", invited, count: invited)

  defp flash_failures(socket, []), do: socket

  defp flash_failures(socket, failures) do
    assign_error(
      socket,
      l("Could not invite %{people}",
        people: Enum.map_join(failures, ", ", fn {name, reason} -> "#{name} (#{reason})" end)
      )
    )
  end

  # the contact picker sends the ids picked comma-separated
  defp ids_param(ids) when is_binary(ids), do: String.split(ids, ",", trim: true)
  defp ids_param(ids), do: List.wrap(ids)

  # the picked people and the members of the picked circles, once each, without the inviter: `{people loaded, ids of those that could not be}`
  defp invitees(current_user, params) do
    circle_members =
      for circle_id <- ids_param(params["circles"] || params["invite_circle_ids"]),
          circle_id != "",
          member <-
            Bonfire.Boundaries.Circles.list_members(circle_id,
              current_user: current_user,
              paginate: false
            )
            |> List.wrap(),
          do: member.subject_id

    (ids_param(params["people"] || params["invite_ids"]) ++ circle_members)
    |> Enum.reject(&(&1 in [nil, "", id(current_user)]))
    |> Enum.uniq()
    |> case do
      [] ->
        {[], []}

      ids ->
        # the character's peered tells a remote invitee from a local one
        loaded =
          ids
          |> Bonfire.Common.Needles.list!(current_user: current_user)
          |> repo().maybe_preload([:profile, character: [:peered]])

        # someone the inviter may not see (one who blocked them, say) is not loaded
        {loaded, ids -- Enum.map(loaded, &id/1)}
    end
  end

  @doc "Batch preload for the RSVP blocks on a page (one per event shown as the page's main object): the viewer's answer for all of them in one query, the counts for all in one query, and, only for the main object's own organiser, the list of answers."
  def update_many(assigns_sockets, opts \\ []) do
    update_many_async(
      assigns_sockets,
      opts ++
        [
          assigns_to_params_fn: &rsvp_assigns_to_params/1,
          preload_fn: &rsvp_preload/3,
          id: assigns_sockets |> List.first() |> elem(0) |> id()
        ]
    )
  end

  defp rsvp_assigns_to_params(assigns) do
    object = e(assigns, :object, nil)

    %{
      component_id: assigns.id,
      object: object,
      object_id: uid(object),
      object_boundary: e(assigns, :object_boundary, nil),
      viewing_main_object: e(assigns, :viewing_main_object, false),
      previous_my_answer: e(assigns, :my_answer, nil),
      previous_my_request: e(assigns, :my_request, nil),
      previous_counts: e(assigns, :counts, nil)
    }
  end

  # the membership ACL ids the card's boundary was loaded with, else one query for the event's own
  defp event_membership_slug(object, component) do
    case e(component, :object_boundary, :membership_acl_ids, nil) do
      %MapSet{} = acl_ids -> Bonfire.Boundaries.Presets.membership_slug_from_acl_ids(acl_ids)
      _ -> Bonfire.Boundaries.Presets.membership_slug(object)
    end
  end

  defp rsvp_preload(components, ids, current_user) do
    my_answers = if current_user, do: RSVPs.my_answers(current_user, ids), else: %{}
    counts = RSVPs.counts(Enum.map(components, & &1.object))
    requested = RSVPs.requested_ids(current_user, ids)

    Map.new(components, fn component ->
      # the creator's character and peered are what `is_local?` reads, and the time span what `Events.ended?/2` does
      object =
        repo().maybe_preload(component.object, [
          :time_span,
          created: [creator: [character: :peered]]
        ])

      may_join? = may?(current_user, :join, object, component)

      # an event that the viewer may not join but may ask to
      ask_to_attend? = not may_join? and may?(current_user, :request, object, component)

      # read only for someone who holds neither verb, to tell a guest what they could do and anyone else why they can't
      membership =
        if not (may_join? or ask_to_attend?), do: event_membership_slug(object, component)

      # a guest holds no verb, so what a person on another instance could do is read from the membership the event was given: open takes a join and on request takes a request, while for local members only and invite only the host would refuse
      remote_may_attend? = is_nil(current_user) and membership in ["open", "on_request"]

      rsvp_enabled? = may_join? or ask_to_attend? or remote_may_attend?

      organiser? =
        component.viewing_main_object && current_user &&
          id(current_user) == e(object, :created, :creator_id, nil)

      {component.component_id,
       %{
         rsvp_enabled: rsvp_enabled?,
         blocked: if(!rsvp_enabled?, do: blocked_reason(object, membership)),
         ask_to_attend: ask_to_attend?,
         ended: Events.ended?(object),
         # `:requested`, as `listen_for_request_answers/2` reads it
         my_request:
           if(
             MapSet.member?(requested, component.object_id) or
               component.previous_my_request == :requested,
             do: :requested,
             else: false
           ),
         my_answer: Map.get(my_answers, component.object_id) || component.previous_my_answer,
         counts: Map.get(counts, component.object_id) || component.previous_counts,
         answers_list: if(organiser?, do: organiser_list(current_user, object)),
         requests_list: if(organiser?, do: requests_list(current_user, object))
       }}
    end)
  end

  # nil where the membership isn't what stops them (eg. someone the organiser blocked), as saying otherwise would be wrong
  defp blocked_reason(object, membership) do
    cond do
      not Bonfire.Social.is_local?(object) -> :hosted_elsewhere
      membership == "invite_only" -> :invite_only
      membership == "local:members" -> :local_members
      true -> nil
    end
  end

  # whether the viewer holds the verb on the event: read from the boundary the page already loaded, else asked of the event
  defp may?(current_user, verb, _object, %{object_boundary: %{} = object_boundary}),
    do: Bonfire.Boundaries.can?(current_user, verb, object_boundary)

  defp may?(current_user, verb, object, _component),
    do: Bonfire.Boundaries.can?(current_user, verb, object)

  @doc "Reloads the counts and the organiser's lists on an event's RSVP block, after a request to attend is approved."
  def refresh_lists(socket) do
    current_user = current_user(socket)
    event = e(assigns(socket), :object, nil)

    assign(socket,
      counts: RSVPs.counts(event),
      answers_list: organiser_list(current_user, event),
      requests_list: requests_list(current_user, event)
    )
  end

  @doc "Reloads the viewer's answer and the counts on an event's RSVP block, once the organiser elsewhere answered their request to attend. Three queries per block."
  def refresh_answered(socket) do
    current_user = current_user(socket)
    event = e(assigns(socket), :object, nil)

    assign(socket,
      my_request: false,
      # the viewer did nothing here, and may be typing elsewhere on the page, so what this brings in must not take the focus
      acted: false,
      my_answer: RSVPs.my_answer(current_user, event),
      counts: RSVPs.counts(event)
    )
  end

  # nothing was pending any more, on a page left open while the organiser approved the request
  defp maybe_say_approved(socket, {:ok, nil}) do
    if e(assigns(socket), :my_answer, nil) == :going,
      do:
        assign_flash(
          socket,
          :info,
          l("The organiser had already approved your request, so you're going.")
        ),
      else: socket
  end

  defp maybe_say_approved(socket, _result), do: socket

  defp event_to_answer(socket) do
    e(assigns(socket), :object, nil)
    |> repo().maybe_preload([:time_span, created: [creator: [character: :peered]]])
  end

  defp after_answer(result, socket, current_user, event) do
    case result do
      # going, on an event people ask to attend: sent to the organiser, whose decision records the answer
      {:ok, :requested} ->
        socket = assign(socket, my_request: :requested, editing: false, acted: true)
        Bonfire.UI.Common.listen_for_request_answers([socket], :my_request)
        {:noreply, socket}

      {:ok, _answer} ->
        {:noreply,
         socket
         |> assign(
           # a recorded answer leaves no request pending
           my_request: false,
           editing: false,
           acted: true,
           my_answer: RSVPs.my_answer(current_user, event),
           counts: RSVPs.counts(event),
           answers_list:
             if(e(assigns(socket), :answers_list, nil), do: organiser_list(current_user, event))
         )}

      # a page left open past the event's end: expected, so nothing is logged
      {:error, :event_ended} ->
        {:noreply, assign_error(socket, error_text(:event_ended))}

      {:error, message} when is_binary(message) ->
        {:noreply, assign_error(socket, message)}

      other ->
        error(other, "Could not save the answer")
        {:noreply, assign_error(socket, l("Could not save your answer"))}
    end
  end

  defp requests_list(user, event) do
    case RSVPs.list_requests_for_organiser(user, event) do
      {:ok, list} -> list
      _ -> nil
    end
  end

  defp organiser_list(user, event) do
    case RSVPs.list_for_organiser(user, event) do
      {:ok, list} -> list
      _ -> nil
    end
  end

  # who can attend, from the composer's preset (`policy_choice`) or its modal section (`policy_membership`), which `Events.create/1` applies to the new event before it is sent; a form without either leaves what creating the event sets
  defp attendance_slug(params, current_user) do
    choice = e(params, "policy_choice", nil)
    membership = e(params, "policy_membership", nil)

    if choice || membership,
      do:
        Bonfire.Gatherings.EventPresets.membership_for(choice, membership,
          current_user: current_user
        )
  end

  defp event_attrs(params) do
    name = params |> e("post_content", "name", nil) |> trimmed()
    starts = Bonfire.Common.DatesTimes.to_date_time(trimmed(params["starts_at"]))
    ends = Bonfire.Common.DatesTimes.to_date_time(trimmed(params["ends_at"]))

    cond do
      is_nil(name) ->
        {:error, l("Give the event a name")}

      is_nil(starts) ->
        {:error, l("Pick when the event starts")}

      ends && DateTime.compare(ends, starts) == :lt ->
        {:error, l("The event cannot end before it starts")}

      true ->
        {:ok,
         %{
           post_content: %{name: name, html_body: e(params, "post_content", "html_body", nil)},
           time_span: %{
             has_beginning: starts,
             has_end: ends,
             timezone: Events.known_timezone(trimmed(params["timezone"]))
           }
         }}
    end
  end

  # a link typed as the place is the event's online address, with no place made (so it is not geocoded); anything else is the place
  # defp maybe_put_place(attrs, nil, _user), do: {attrs, nil}

  # defp maybe_put_place(attrs, place, user) do
  #   case maybe_apply(Bonfire.Geolocate.Geolocations, :create, [
  #          user,
  #          %{name: place, mappable_address: place}
  #        ]) do
  #     {:ok, geo} -> {Map.put(attrs, :primary_geolocation, %{geolocation_id: geo.id}), geo}
  #     _ -> {attrs, nil}
  #   end
  # end

  # # the epic runs its acts in tasks, so it cannot share a transaction with the place: a place made for an event that failed is removed instead
  # defp drop_place_on_error({:error, _} = error, %{} = place) do
  #   maybe_apply(Bonfire.Geolocate.Geolocations, :soft_delete, [place, []])
  #   error
  # end

  # defp drop_place_on_error(result, _place), do: result

  defp trimmed(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  defp trimmed(_), do: nil
end
