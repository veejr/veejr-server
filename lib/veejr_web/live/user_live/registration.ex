defmodule VeejrWeb.UserLive.Registration do
  use VeejrWeb, :live_view

  alias Veejr.Accounts
  alias Veejr.Accounts.User

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-sm">
        <div class="text-center">
          <div
            :if={@invitation}
            id="invitation-introduction"
            class="mb-6 rounded-lg border border-primary/30 bg-primary/10 p-4 text-left"
          >
            <p class="text-sm font-semibold text-primary">You have been invited</p>
            <p class="mt-1 text-sm">
              <strong>
                {@invitation.inviter.display_name || "@#{@invitation.inviter.username}"}
              </strong>
              invited you to join <strong>{Veejr.instance_name()}</strong>
              on veejr.
            </p>
            <p class="mt-2 text-xs opacity-70">
              Register below and you will be connected as friends automatically.
            </p>
          </div>
          <.header>
            Register for an account
            <:subtitle>
              Already registered?
              <.link navigate={~p"/users/log-in"} class="font-semibold text-brand hover:underline">
                Log in
              </.link>
              to your account now.
            </:subtitle>
          </.header>
        </div>

        <.form for={@form} id="registration_form" phx-submit="save" phx-change="validate">
          <.input
            field={@form[:email]}
            type="email"
            label="Email"
            autocomplete="username"
            spellcheck="false"
            required
            phx-mounted={JS.focus()}
          />

          <.input
            field={@form[:username]}
            type="text"
            label="Username"
            placeholder="lowercase letters, digits, underscore"
            spellcheck="false"
            required
          />

          <.input field={@form[:display_name]} type="text" label="Display name (optional)" />

          <.button phx-disable-with="Creating account..." class="btn btn-primary w-full">
            Create an account
          </.button>
        </.form>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, %{assigns: %{current_scope: %{user: user}}} = socket)
      when not is_nil(user) do
    {:ok, redirect(socket, to: VeejrWeb.UserAuth.signed_in_path(socket))}
  end

  def mount(params, _session, socket) do
    invitation = Accounts.get_open_invitation(params["invite"])

    attrs =
      case {invitation, params["email"]} do
        {%Accounts.Invitation{}, email} when is_binary(email) -> %{"email" => email}
        _ -> %{}
      end

    changeset = Accounts.change_user_registration(%User{}, attrs, validate_unique: false)

    {:ok,
     socket
     |> assign(:invite, params["invite"])
     |> assign(:invitation, invitation)
     |> assign_form(changeset), temporary_assigns: [form: nil]}
  end

  @impl true
  def handle_event("save", %{"user" => user_params}, socket) do
    # Registration is LiveView-only, so it is budgeted here rather than in the
    # router. Applied to the completed submission, not "validate", so live form
    # feedback stays unthrottled.
    case Veejr.RateLimiter.check(:registration, socket.assigns.client_ip) do
      :ok -> do_register(socket, user_params)
      {:error, retry_after} -> {:noreply, registration_throttled(socket, retry_after)}
    end
  end

  def handle_event("validate", %{"user" => user_params}, socket) do
    changeset = Accounts.change_user_registration(%User{}, user_params, validate_unique: false)
    {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}
  end

  defp do_register(socket, user_params) do
    case Accounts.register_user(user_params, socket.assigns.invite) do
      {:ok, user} ->
        # The account exists either way. A mail failure is already recorded for
        # the admin by UserNotifier; tell the person how to finish later rather
        # than crashing the LiveView.
        case Accounts.deliver_login_instructions(user, &url(~p"/users/log-in/#{&1}")) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(
               :info,
               "An email was sent to #{user.email}, please access it to confirm your account."
             )
             |> push_navigate(to: ~p"/users/log-in")}

          {:error, _reason} ->
            {:noreply,
             socket
             |> put_flash(
               :error,
               "Your account was created, but the confirmation email could not be sent. " <>
                 "Try \"Email me a one-time link\" below in a few minutes. " <>
                 "If it still fails, contact the administrator of this instance."
             )
             |> push_navigate(to: ~p"/users/log-in")}
        end

      {:error, :registration_closed} ->
        {:noreply,
         socket
         |> put_flash(:error, "This is a personal veejr instance — registration is closed.")
         |> push_navigate(to: ~p"/users/log-in")}

      {:error, :invite_unavailable} ->
        {:noreply,
         socket
         |> put_flash(:error, "That invitation has expired or has already been used.")
         |> push_navigate(to: ~p"/users/log-in")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  defp registration_throttled(socket, retry_after) do
    put_flash(
      socket,
      :error,
      "Too many registration attempts. Try again in #{retry_after} seconds."
    )
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    form = to_form(changeset, as: "user")
    assign(socket, form: form)
  end
end
