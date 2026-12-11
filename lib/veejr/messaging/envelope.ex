defmodule Veejr.Messaging.Envelope do
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(message location note self_note self_doc self_diary self_link)

  # Owner-only kinds: exactly one copy, addressed to the sender, never
  # notified or federated. `self_doc` carries its document type (spreadsheet,
  # page) *inside* the encrypted payload, so adding a document format does not
  # add a kind — and the server cannot tell one document type from another.
  @self_kinds ~w(self_note self_doc self_diary self_link)

  # Owner-only kinds that belong to an add-on page rather than to messaging:
  # never listed in conversations, history, or the workspace, never sent
  # through `send_batch`, and not advertised to clients as message kinds.
  @private_kinds ~w(self_diary self_link)

  schema "envelopes" do
    field :public_id, :string
    field :batch_id, :string
    field :kind, :string
    field :ciphertext, :string
    field :nonce, :string
    field :delivered_at, :utc_datetime
    field :read_at, :utc_datetime
    field :edited_at, :utc_datetime
    field :expires_at, :utc_datetime
    field :max_displays, :integer
    field :display_count, :integer, default: 0
    # the sender's public key at send time — decryption survives rotation
    field :sender_public_key, :string
    # re-encrypted to the recipient's own key during their rotation
    field :resealed, :boolean, default: false
    # conversation identity, materialized at insert so threads are queryable:
    # the stable key of `participants` (a JSON-encoded sorted handle list),
    # rewritten to an instance key when the viewer archives the conversation
    field :thread_key, :string
    field :participants, :string
    # opaque, client-computed idempotency token for imported self-notes; NULL for
    # everything else. Unique per recipient so re-importing skips existing notes.
    field :dedup_key, :string
    # opaque content fingerprint of an imported note, so a re-import can tell a
    # changed note (update) from an unchanged one (skip).
    field :dedup_version, :string
    # Scheduled send. The ciphertext is stored at compose time and withheld
    # until `deliver_at`; `released_at` marks the scheduler's decision (once),
    # and `release_error` records a refusal such as a rotated recipient key.
    field :deliver_at, :utc_datetime
    field :released_at, :utc_datetime
    field :release_error, :string
    # The recipient key this copy was sealed to, so release can detect a
    # rotation that happened while the message waited. See the migration.
    field :recipient_public_key, :string
    # One-shot reminder for an owner-only self note or document.
    field :remind_at, :utc_datetime
    field :reminded_at, :utc_datetime
    field :reminder_repeat, :string, default: "once"
    field :reminder_day, :integer
    field :reminder_anchor_at, :utc_datetime
    # False for copies sent before delivery and read receipts existed, whose
    # `read_at`/`delivered_at` were never recorded faithfully (see the
    # migration). Senders see no receipt for them rather than a wrong one.
    field :tracks_receipts, :boolean, default: true

    belongs_to :sender, Veejr.Accounts.User
    belongs_to :recipient, Veejr.Accounts.User
    has_one :notification, Veejr.Messaging.Notification

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds

  @doc """
  When the envelope belongs in a conversation: a scheduled copy at its
  delivery time, everything else when it was stored. Threads are ordered and
  time-stamped by this, so a scheduled message appears where it arrived, not
  where it was written.
  """
  def shown_at(%__MODULE__{deliver_at: %DateTime{} = at}), do: at
  def shown_at(%__MODULE__{inserted_at: at}), do: at

  @doc "Kinds that must be a single owner-addressed copy with no notification."
  def self_kinds, do: @self_kinds

  @doc "True for the owner-only kinds."
  def self_kind?(kind), do: kind in @self_kinds

  @doc "Owner-only kinds kept out of every messaging surface (see `@private_kinds`)."
  def private_kinds, do: @private_kinds

  @doc "True for kinds that only their add-on page may list or write."
  def private_kind?(kind), do: kind in @private_kinds

  def changeset(envelope, attrs) do
    envelope
    |> cast(attrs, [
      :recipient_id,
      :kind,
      :ciphertext,
      :nonce,
      :expires_at,
      :max_displays,
      :dedup_key,
      :dedup_version
    ])
    |> validate_required([:recipient_id, :kind, :ciphertext, :nonce])
    |> validate_inclusion(:kind, @kinds)
    |> validate_number(:max_displays, greater_than: 0, less_than_or_equal_to: 100)
    # ~256 KB of base64 keeps envelope bodies light; bulk data goes in blobs.
    |> validate_length(:ciphertext, max: 350_000)
    |> unique_constraint(:public_id)
    |> unique_constraint([:batch_id, :recipient_id])
    |> unique_constraint([:recipient_id, :dedup_key])
  end
end
