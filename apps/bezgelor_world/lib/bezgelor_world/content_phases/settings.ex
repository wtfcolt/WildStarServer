defmodule BezgelorWorld.ContentPhases.Settings do
  @moduledoc """
  The realm's current content phase, kept in the database table `content_phase_settings` (one
  row, key `"current"`), so a change survives restarts. `nil` = never set, so the manifest's
  `current_phase` applies. A stored 0 means every gate is open (phases off).
  """

  require Logger

  alias BezgelorDb.Repo

  @doc "The stored phase, or nil (none stored, or the database is not reachable)."
  @spec get() :: non_neg_integer() | nil
  def get do
    case Repo.query("SELECT phase FROM content_phase_settings WHERE key = 'current'", []) do
      {:ok, %{rows: [[phase]]}} -> phase
      _ -> nil
    end
  rescue
    _ -> nil
  catch
    :exit, _ -> nil
  end

  @doc "Store the phase (`account_id` is who set it). `:ok` or `{:error, reason}`."
  @spec put(non_neg_integer(), integer() | nil) :: :ok | {:error, term()}
  def put(phase, account_id) when is_integer(phase) and phase >= 0 do
    sql = """
    INSERT INTO content_phase_settings (key, phase, updated_by_account_id, updated_at)
    VALUES ('current', $1, $2, now())
    ON CONFLICT (key) DO UPDATE
      SET phase = EXCLUDED.phase, updated_by_account_id = EXCLUDED.updated_by_account_id, updated_at = now()
    """

    case Repo.query(sql, [phase, account_id]) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end
end
