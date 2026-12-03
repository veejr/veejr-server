defmodule Veejr.Repo.Migrations.AddPersonalAddOns do
  use Ecto.Migration

  def change do
    alter table(:instance_settings) do
      add :gmail_enabled, :boolean, null: false, default: false
      add :google_calendar_enabled, :boolean, null: false, default: false
      add :diary_enabled, :boolean, null: false, default: false
    end
  end
end
