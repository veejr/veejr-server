defmodule Veejr.Repo.Migrations.AddDiscoverableToUsers do
  use Ecto.Migration

  # Whether people on this instance can find the account by searching its
  # username or display name. On by default; adding by exact username works
  # either way, as it always has.
  def change do
    alter table(:users) do
      add :discoverable, :boolean, null: false, default: true
    end
  end
end
