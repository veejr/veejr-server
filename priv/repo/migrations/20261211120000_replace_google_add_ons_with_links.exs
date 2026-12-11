defmodule Veejr.Repo.Migrations.ReplaceGoogleAddOnsWithLinks do
  use Ecto.Migration

  def change do
    alter table(:instance_settings) do
      remove :gmail_enabled, :boolean, null: false, default: false
      remove :google_calendar_enabled, :boolean, null: false, default: false
      add :links_enabled, :boolean, null: false, default: false
    end
  end
end
