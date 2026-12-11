defmodule VeejrWeb.LinksLive do
  use VeejrWeb, :live_view

  alias Veejr.AddOns
  alias Veejr.AddOns.Links

  @impl true
  def mount(_params, _session, socket) do
    if AddOns.enabled?(:links) do
      {:ok, assign(socket, page_title: "Links", form: to_form(%{}, as: :link))}
    else
      {:ok,
       socket
       |> put_flash(:error, "This instance has disabled links.")
       |> push_navigate(to: ~p"/account")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <section
        id="links"
        phx-hook="Links"
        phx-update="ignore"
        data-user-id={@current_scope.user.id}
        data-public-key={@current_scope.user.public_key}
        class="mx-auto max-w-5xl space-y-6"
      >
        <header class="flex flex-wrap items-center gap-4 border-b border-base-300 pb-5">
          <div class="grid size-12 place-items-center rounded-2xl bg-primary/10 text-primary">
            <.icon name="hero-link" class="size-6" />
          </div>
          <div class="flex-1">
            <h1 class="text-2xl font-semibold tracking-tight">Links</h1>
            <p class="text-sm text-base-content/65">
              Your pinned sites. Each link is encrypted in this browser.
            </p>
          </div>
          <span id="links-count" class="text-sm text-base-content/60"></span>
        </header>

        <div id="links-locked" class="rounded-2xl border border-base-300 p-6">
          <button
            id="links-unlock"
            type="button"
            class="rounded-xl bg-primary px-4 py-2 text-sm font-medium text-primary-content transition hover:opacity-85"
          >
            Unlock links
          </button>
        </div>

        <div id="links-unlocked" class="space-y-8" hidden>
          <form
            id="links-form"
            class="rounded-2xl border border-base-300 bg-base-100 p-5 shadow-sm sm:p-6"
          >
            <h2 id="links-editor-title" class="mb-4 text-lg font-semibold">Add a link</h2>
            <div class="flex flex-col gap-5 sm:flex-row sm:items-start">
              <div
                id="links-preview"
                data-state="empty"
                class="links-preview flex w-24 shrink-0 flex-col items-center gap-2 self-center sm:self-start"
                aria-hidden="true"
              >
                <span id="links-preview-icon" class="links-icon"></span>
                <span
                  id="links-preview-label"
                  class="links-label w-full text-base-content/70"
                >
                  Preview
                </span>
              </div>
              <div class="grid min-w-0 flex-1 gap-x-3 sm:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_5.5rem]">
                <.input
                  field={@form[:url]}
                  name={nil}
                  id="links-url"
                  type="text"
                  label="Address"
                  placeholder="example.com"
                  inputmode="url"
                  autocomplete="off"
                  autocapitalize="off"
                  spellcheck="false"
                  maxlength="2000"
                  disabled
                />
                <.input
                  field={@form[:title]}
                  name={nil}
                  id="links-title"
                  label="Name (optional)"
                  maxlength="80"
                  autocomplete="off"
                  disabled
                />
                <.input
                  field={@form[:emoji]}
                  name={nil}
                  id="links-emoji"
                  label="Emoji"
                  placeholder="✨"
                  maxlength="16"
                  autocomplete="off"
                  disabled
                />
              </div>
            </div>
            <div class="mt-2 flex flex-wrap items-center gap-2">
              <button
                id="links-save"
                type="submit"
                disabled
                class="rounded-xl bg-primary px-4 py-2 text-sm font-medium text-primary-content shadow-sm transition hover:-translate-y-px hover:opacity-90 active:translate-y-0 disabled:opacity-50"
              >
                Add link
              </button>
              <button
                id="links-cancel"
                type="button"
                hidden
                class="rounded-xl border border-base-300 px-4 py-2 text-sm transition hover:bg-base-200"
              >
                Cancel
              </button>
              <p class="ml-auto text-xs text-base-content/55">
                Leave the emoji blank to use the site's own icon.
              </p>
            </div>
          </form>

          <section aria-labelledby="links-grid-title" class="space-y-4">
            <h2 id="links-grid-title" class="sr-only">Your links</h2>
            <ul id="links-grid" class="links-grid"></ul>
            <div
              id="links-empty"
              hidden
              class="rounded-2xl border border-dashed border-base-300 px-6 py-12 text-center"
            >
              <.icon name="hero-squares-plus" class="mx-auto size-8 text-base-content/40" />
              <p class="mt-3 font-medium">No links yet</p>
              <p class="mt-1 text-sm text-base-content/60">
                Paste an address above and it appears here as an icon.
              </p>
            </div>
          </section>
        </div>
        <p id="links-status" role="status" class="min-h-5 text-sm text-base-content/70"></p>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("links_list", _params, socket) do
    reply(socket, fn scope -> %{links: Links.list(scope)} end)
  end

  def handle_event("links_save", params, socket) do
    reply(socket, fn scope ->
      case Links.save(scope, params) do
        {:ok, _} -> %{ok: true}
        {:error, :full} -> %{error: "You can keep up to #{Links.max_links()} links."}
        {:error, :stale_keys} -> %{error: "Your privacy key changed. Reload and unlock again."}
        {:error, _} -> %{error: "Couldn't save the link."}
      end
    end)
  end

  def handle_event("links_delete", %{"id" => id}, socket) when is_binary(id) do
    reply(socket, fn scope ->
      case Links.delete(scope, id) do
        :ok -> %{ok: true}
        {:error, _} -> %{error: "Couldn't remove the link."}
      end
    end)
  end

  def handle_event(_event, _params, socket),
    do: {:reply, %{error: "Invalid links request."}, socket}

  @impl true
  def handle_info(_message, socket), do: {:noreply, socket}

  defp reply(socket, function) do
    if AddOns.enabled?(:links) do
      {:reply, function.(socket.assigns.current_scope), socket}
    else
      {:reply, %{error: "This instance has disabled links."}, socket}
    end
  end
end
