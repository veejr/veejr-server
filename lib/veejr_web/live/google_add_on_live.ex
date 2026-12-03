defmodule VeejrWeb.GoogleAddOnLive do
  use VeejrWeb, :live_view

  alias Veejr.AddOns
  alias Veejr.AddOns.Google

  @impl true
  def mount(_params, _session, socket) do
    service = socket.assigns.live_action

    if AddOns.enabled?(service) do
      add_on = AddOns.get(service)
      scope = socket.assigns.current_scope
      configured? = Google.configured?()

      connected? =
        configured? && Google.connected?(scope, socket.assigns.current_session_id, service)

      socket =
        socket
        |> assign(
          page_title: add_on.name,
          add_on: add_on,
          service: service,
          configured?: configured?,
          connected?: connected?,
          loading?: false,
          error: nil,
          next_page: nil,
          form: to_form(%{}, as: :google_connection)
        )
        |> stream(:google_items, [])

      if connected?(socket) do
        schedule_connection_check()
        {:ok, if(connected?, do: load(socket, nil), else: socket)}
      else
        {:ok, socket}
      end
    else
      {:ok, unavailable(socket)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <section id="google-add-on" class="mx-auto max-w-3xl space-y-6">
        <header class="flex flex-wrap items-center justify-between gap-4 border-b border-base-300 pb-5">
          <div class="flex items-center gap-4">
            <div class="grid size-12 shrink-0 place-items-center rounded-2xl bg-primary/10 text-primary">
              <.icon name={@add_on.icon} class="size-6" />
            </div>
            <div>
              <h1 class="text-2xl font-semibold tracking-tight">{@add_on.name}</h1>
              <p class="text-sm text-base-content/65">{@add_on.summary}</p>
            </div>
          </div>
          <.link
            href={google_home(@service)}
            target="_blank"
            rel="noopener noreferrer"
            class="inline-flex items-center gap-2 rounded-xl border border-base-300 px-4 py-2 text-sm transition hover:bg-base-200"
          >
            Open {@add_on.name} <.icon name="hero-arrow-up-right" class="size-4" />
          </.link>
        </header>

        <article :if={!@connected?} class="space-y-4 rounded-2xl border border-base-300 p-6">
          <h2 class="text-lg font-semibold">Connect your Google account</h2>
          <p class="text-sm text-base-content/70">{@add_on.trust_note}</p>
          <.link
            :if={@service == :gmail}
            id="google-gmail-privacy"
            href={~p"/privacy/gmail"}
            class="inline-block text-sm text-primary underline"
          >
            Gmail privacy policy
          </.link>
          <%= if @configured? do %>
            <p class="text-sm text-base-content/65">
              Access is read-only and expires. You can disconnect from this browser session at any time.
            </p>
            <.form
              for={@form}
              id="google-connect-form"
              action={~p"/add-ons/google/#{Google.slug(@service)}/connect"}
              method="post"
            >
              <button
                id="google-connect"
                class="rounded-xl bg-primary px-4 py-2 text-sm font-medium text-primary-content transition hover:opacity-85"
              >
                Connect Google account
              </button>
            </.form>
          <% else %>
            <p id="google-setup-required" class="text-sm font-medium">
              An instance administrator needs to configure Google OAuth before accounts can connect.
            </p>
          <% end %>
        </article>

        <section :if={@connected?} id="google-results" class="space-y-4" aria-busy={@loading?}>
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h2 class="text-lg font-semibold">{list_title(@service)}</h2>
            <div class="flex items-center gap-2">
              <button
                id="google-refresh"
                type="button"
                phx-click="refresh"
                disabled={@loading?}
                class="inline-flex items-center gap-2 rounded-xl px-3 py-2 text-sm transition hover:bg-base-200 disabled:opacity-50"
              >
                <.icon name="hero-arrow-path" class="size-4" /> Refresh
              </button>
              <.form
                for={@form}
                id="google-disconnect-form"
                action={~p"/add-ons/google/#{Google.slug(@service)}"}
                method="delete"
              >
                <button class="rounded-xl px-3 py-2 text-sm transition hover:bg-base-200">
                  Disconnect
                </button>
              </.form>
            </div>
          </div>

          <p :if={@loading?} role="status" class="text-sm text-base-content/65">
            Loading from Google…
          </p>
          <ul id="google-items" phx-update="stream" class="space-y-2">
            <li
              :if={!@loading? && !@error}
              id="google-empty"
              class="hidden rounded-2xl border border-dashed border-base-300 p-5 text-sm text-base-content/65 only:block"
            >
              {empty_message(@service)}
            </li>
            <li
              :for={{id, item} <- @streams.google_items}
              id={id}
              class="flex flex-wrap items-start justify-between gap-3 rounded-2xl border border-base-300 bg-base-100 px-4 py-3"
            >
              <div class="min-w-0 flex-1">
                <p class="break-words font-medium">
                  <span :if={item[:unread]} class="sr-only">Unread. </span>
                  {item.title}
                </p>
                <p :if={item.detail} class="break-words text-sm text-base-content/65">
                  {item.detail}
                </p>
              </div>
              <time
                :if={item.time && !item.all_day}
                id={"#{id}-time"}
                phx-hook="LocalTime"
                datetime={item.time}
                class="text-xs text-base-content/65 sm:text-sm"
              >
                {item.time}
              </time>
              <time
                :if={item.all_day}
                datetime={item.time}
                class="text-xs text-base-content/65 sm:text-sm"
              >
                {item.time} · All day
              </time>
            </li>
          </ul>
          <button
            :if={@next_page}
            id="google-more"
            type="button"
            phx-click="more"
            disabled={@loading?}
            class="rounded-xl border border-base-300 px-4 py-2 text-sm transition hover:bg-base-200 disabled:opacity-50"
          >
            Load more
          </button>
        </section>
        <p :if={@error} role="alert" class="text-sm text-error">{@error}</p>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("refresh", _params, socket), do: {:noreply, maybe_load(socket, nil)}

  def handle_event("more", _params, socket) do
    page = socket.assigns.next_page
    {:noreply, if(page, do: maybe_load(socket, page), else: socket)}
  end

  @impl true
  def handle_async(:google_items, {:ok, {page, {:ok, rows, cursor}}}, socket) do
    {:noreply,
     socket
     |> assign(loading?: false, next_page: cursor)
     |> stream(:google_items, rows, reset: is_nil(page))}
  end

  def handle_async(:google_items, {:ok, {_, {:error, :disconnected}}}, socket) do
    :ok =
      Google.disconnect(
        socket.assigns.current_scope,
        socket.assigns.current_session_id,
        socket.assigns.service
      )

    {:noreply, disconnected(socket)}
  end

  def handle_async(:google_items, {:ok, {_, {:error, reason}}}, socket),
    do: {:noreply, assign(socket, loading?: false, error: error_message(reason))}

  def handle_async(:google_items, {:exit, _}, %{assigns: %{connected?: false}} = socket),
    do: {:noreply, socket}

  def handle_async(:google_items, {:exit, _}, socket),
    do: {:noreply, assign(socket, loading?: false, error: error_message(:unavailable))}

  @impl true
  def handle_info(:google_check_connection, socket) do
    schedule_connection_check()
    scope = socket.assigns.current_scope
    session = socket.assigns.current_session_id
    service = socket.assigns.service

    cond do
      not AddOns.enabled?(service) ->
        {:noreply, unavailable(socket)}

      socket.assigns.connected? and not Google.connected?(scope, session, service) ->
        {:noreply, socket |> cancel_async(:google_items) |> disconnected()}

      true ->
        {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp disconnected(socket) do
    socket
    |> assign(
      loading?: false,
      connected?: false,
      next_page: nil,
      error: "Google access expired. Connect again to continue."
    )
    |> stream(:google_items, [], reset: true)
  end

  defp maybe_load(socket, page) do
    cond do
      not AddOns.enabled?(socket.assigns.service) -> unavailable(socket)
      socket.assigns.loading? or not socket.assigns.connected? -> socket
      true -> load(socket, page)
    end
  end

  defp load(socket, page) do
    %{current_scope: scope, current_session_id: session, service: service} = socket.assigns

    socket
    |> assign(loading?: true, error: nil)
    |> start_async(:google_items, fn -> {page, Google.list(scope, session, service, page)} end)
  end

  defp unavailable(socket),
    do:
      socket
      |> put_flash(:error, "This instance has disabled that add-on.")
      |> push_navigate(to: ~p"/account")

  defp schedule_connection_check, do: Process.send_after(self(), :google_check_connection, 30_000)

  defp error_message(:forbidden),
    do:
      "Google denied access. Check the consent permissions or ask your administrator to check the Google API setup."

  defp error_message(:rate_limited), do: "Google is limiting requests. Try again shortly."
  defp error_message(_), do: "Couldn't load data from Google. Try refreshing."

  defp google_home(:gmail), do: "https://mail.google.com/mail/"
  defp google_home(:google_calendar), do: "https://calendar.google.com/calendar/"
  defp list_title(:gmail), do: "Inbox"
  defp list_title(:google_calendar), do: "Upcoming events"
  defp empty_message(:gmail), do: "Your inbox is empty."

  defp empty_message(:google_calendar),
    do: "There are no upcoming events on your primary calendar."
end
