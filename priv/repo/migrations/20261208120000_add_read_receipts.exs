defmodule Veejr.Repo.Migrations.AddReadReceipts do
  use Ecto.Migration

  # Receipts are reported only for copies sent after this migration. Every
  # older copy has a `read_at` that 20260723110221 stamped at migration time
  # rather than when anyone read it, and no web read ever set `delivered_at`,
  # so showing their receipts would show false "Read" and missing "Delivered".
  def up do
    alter table(:users) do
      add :read_receipts, :boolean, null: false, default: true
    end

    alter table(:envelopes) do
      add :tracks_receipts, :boolean, null: false, default: true
    end

    execute("UPDATE envelopes SET tracks_receipts = false")
  end

  def down do
    alter table(:envelopes) do
      remove :tracks_receipts
    end

    alter table(:users) do
      remove :read_receipts
    end
  end
end
