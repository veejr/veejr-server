defmodule Veejr.Repo.Migrations.AddAnsweringMachineCallResolution do
  use Ecto.Migration

  def change do
    alter table(:calls) do
      add :ring_mode, :string
      add :ring_deadline, :integer
      add :decision, :string
      add :decided_at, :integer
      add :offer_until, :integer
      add :sync_at, :integer
      add :cancel_requested, :boolean, null: false, default: false
    end

    create index(:calls, [:state, :ring_deadline])
    create index(:calls, [:sync_at])

    create table(:call_cancel_tombstones, primary_key: false) do
      add :authority, :string, null: false
      add :public_id, :string, null: false
      add :expires_at, :integer, null: false
    end

    create unique_index(:call_cancel_tombstones, [:authority, :public_id])
    create index(:call_cancel_tombstones, [:expires_at])

    alter table(:users) do
      add :machine_enabled, :boolean, null: false, default: true
      add :machine_busy, :boolean, null: false, default: true
      add :machine_seconds, :integer, null: false, default: 30
      add :machine_revision, :integer, null: false, default: 0
    end
  end
end
