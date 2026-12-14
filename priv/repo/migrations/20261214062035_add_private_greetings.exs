defmodule Veejr.Repo.Migrations.AddPrivateGreetings do
  use Ecto.Migration

  def up do
    execute("""
    ALTER TABLE users ADD COLUMN greeting_revision INTEGER NOT NULL DEFAULT 0
    """)

    execute("""
    ALTER TABLE users ADD COLUMN greeting_version TEXT
    """)

    execute("ALTER TABLE users ADD COLUMN greeting_recipient_count INTEGER NOT NULL DEFAULT 0")

    execute("""
    CREATE TABLE greeting_versions (
      version TEXT PRIMARY KEY NOT NULL,
      owner_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      owner_key TEXT NOT NULL,
      audio_b64 TEXT NOT NULL CHECK(length(audio_b64) <= 349528),
      ciphertext TEXT NOT NULL,
      nonce TEXT NOT NULL,
      created_at INTEGER NOT NULL DEFAULT (unixepoch())
    )
    """)

    execute("""
    CREATE INDEX greetings_by_owner ON greeting_versions(owner_id)
    """)

    execute("""
    CREATE TABLE greeting_grants (
      version TEXT NOT NULL REFERENCES greeting_versions(version) ON DELETE CASCADE,
      recipient_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      friendship_id INTEGER NOT NULL REFERENCES friendships(id) ON DELETE CASCADE,
      recipient_key TEXT NOT NULL,
      ciphertext TEXT NOT NULL,
      nonce TEXT NOT NULL,
      PRIMARY KEY(version, recipient_id)
    )
    """)

    execute("""
    CREATE INDEX greetings_by_friendship ON greeting_grants(friendship_id)
    """)
  end

  def down do
    drop(table(:greeting_grants))
    drop(table(:greeting_versions))

    alter table(:users) do
      remove(:greeting_recipient_count)
      remove(:greeting_version)
      remove(:greeting_revision)
    end
  end
end
