defmodule VeejrWeb.Api.V1.CapabilitiesController do
  use VeejrWeb, :controller

  def show(conn, _params) do
    extensions =
      Map.merge(%{calls: 1, receipts: 1, people_search: 1}, Veejr.Calls.Machine.extensions())

    extensions =
      if Veejr.Calls.Machine.inbox?(),
        do: Map.put(extensions, :voicemail_inbox, 1),
        else: extensions

    json(conn, %{
      api_versions: [1],
      payload_versions: [1],
      max_blob_bytes: Veejr.Messaging.max_blob_size(),
      message_kinds: Veejr.Messaging.Envelope.kinds() -- Veejr.Messaging.Envelope.private_kinds(),
      instance_mode: Veejr.instance_mode(),
      android_push: Veejr.Push.AndroidPush.enabled?(),
      extensions: extensions,
      add_ons: Enum.map(Veejr.AddOns.enabled_ids(), &to_string/1)
    })
  end
end
