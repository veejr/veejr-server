defmodule Veejr.Repo.Migrations.AddConversationLanguagesToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :translation_target, :string
      add :conversation_languages, {:array, :string}, null: false, default: "[]"
    end
  end
end
