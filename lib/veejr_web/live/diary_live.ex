defmodule VeejrWeb.DiaryLive do
  use VeejrWeb, :live_view

  alias Veejr.AddOns
  alias Veejr.AddOns.Diary

  @impl true
  def mount(_params, _session, socket) do
    if AddOns.enabled?(:diary) do
      {:ok, assign(socket, page_title: "Diary", form: to_form(%{}, as: :diary))}
    else
      {:ok,
       socket
       |> put_flash(:error, "This instance has disabled the diary.")
       |> push_navigate(to: ~p"/account")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <section
        id="diary"
        phx-hook="Diary"
        phx-update="ignore"
        data-user-id={@current_scope.user.id}
        data-public-key={@current_scope.user.public_key}
        class="mx-auto max-w-5xl space-y-6"
      >
        <header class="flex flex-wrap items-center gap-4 border-b border-base-300 pb-5">
          <div class="grid size-12 place-items-center rounded-2xl bg-primary/10 text-primary">
            <.icon name="hero-book-open" class="size-6" />
          </div>
          <div>
            <h1 class="text-2xl font-semibold tracking-tight">Diary</h1>
            <p class="text-sm text-base-content/65">Your entries are encrypted in this browser.</p>
          </div>
        </header>

        <div id="diary-locked" class="rounded-2xl border border-base-300 p-6">
          <button
            id="diary-unlock"
            type="button"
            class="rounded-xl bg-primary px-4 py-2 text-sm font-medium text-primary-content transition hover:opacity-85"
          >
            Unlock diary
          </button>
        </div>

        <div id="diary-unlocked" hidden>
          <div class="grid gap-6 lg:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
            <section
              id="diary-editor"
              class="h-fit space-y-4 rounded-2xl border border-base-300 bg-base-100 p-5 sm:p-6"
            >
              <h2 id="diary-editor-title" class="text-lg font-semibold">New entry</h2>
              <.input
                field={@form[:date]}
                name={nil}
                id="diary-date"
                type="date"
                label="Date"
                disabled
              />
              <.input
                field={@form[:title]}
                name={nil}
                id="diary-title"
                label="Title (optional)"
                maxlength="120"
                disabled
              />
              <.input
                field={@form[:body]}
                name={nil}
                id="diary-body"
                type="textarea"
                label="Entry"
                rows="9"
                maxlength="12000"
                disabled
              />
              <div class="flex flex-wrap gap-2">
                <button
                  id="diary-save"
                  type="button"
                  disabled
                  class="rounded-xl bg-primary px-4 py-2 text-sm font-medium text-primary-content transition hover:opacity-85 disabled:opacity-50"
                >
                  Save entry
                </button>
                <button
                  id="diary-cancel"
                  type="button"
                  hidden
                  class="rounded-xl border border-base-300 px-4 py-2 text-sm transition hover:bg-base-200"
                >
                  Cancel edit
                </button>
              </div>
            </section>

            <section aria-labelledby="diary-entries-title" class="min-w-0 space-y-3">
              <h2 id="diary-entries-title" class="text-lg font-semibold">Your entries</h2>
              <ul id="diary-entries" class="space-y-3"></ul>
              <p id="diary-empty" class="text-sm text-base-content/65" hidden>No entries yet.</p>
              <button
                id="diary-more"
                type="button"
                hidden
                class="rounded-xl border border-base-300 px-4 py-2 text-sm transition hover:bg-base-200 disabled:opacity-50"
              >
                Load older entries
              </button>
            </section>
          </div>
        </div>
        <p id="diary-status" role="status" class="min-h-5 text-sm text-base-content/70"></p>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("diary_page", params, socket) do
    reply(socket, fn scope ->
      case Diary.page(scope, params["cursor"]) do
        {:ok, entries, cursor} -> %{entries: entries, cursor: cursor}
        {:error, _} -> %{error: "Couldn't load the diary. Refresh and try again."}
      end
    end)
  end

  def handle_event("diary_save", params, socket) do
    reply(socket, fn scope ->
      case Diary.save(scope, params) do
        {:ok, _} -> %{ok: true}
        {:error, :stale_keys} -> %{error: "Your privacy key changed. Reload and unlock again."}
        {:error, _} -> %{error: "Couldn't save the entry."}
      end
    end)
  end

  def handle_event("diary_delete", %{"id" => id}, socket) when is_binary(id) do
    reply(socket, fn scope ->
      case Diary.delete(scope, id) do
        :ok -> %{ok: true}
        {:error, _} -> %{error: "Couldn't delete the entry."}
      end
    end)
  end

  def handle_event(_event, _params, socket),
    do: {:reply, %{error: "Invalid diary request."}, socket}

  @impl true
  def handle_info(_message, socket), do: {:noreply, socket}

  defp reply(socket, function) do
    if AddOns.enabled?(:diary) do
      {:reply, function.(socket.assigns.current_scope), socket}
    else
      {:reply, %{error: "This instance has disabled the diary."}, socket}
    end
  end
end
