defmodule BezgelorDb.Repo.Migrations.CreateContentPhaseSettings do
  use Ecto.Migration

  # Reckless fork: the realm's current content phase (BezgelorWorld.ContentPhases.Settings).
  # A new table only, so it is safe on a running server; rolling back drops it.
  def change do
    create table(:content_phase_settings, primary_key: false) do
      add(:key, :string, primary_key: true)
      add(:phase, :integer, null: false)
      add(:updated_by_account_id, references(:accounts, on_delete: :nilify_all))
      add(:updated_at, :utc_datetime, null: false, default: fragment("now()"))
    end
  end
end
