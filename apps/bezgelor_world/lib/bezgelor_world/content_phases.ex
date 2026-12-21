defmodule BezgelorWorld.ContentPhases do
  @moduledoc """
  Content phases (Reckless fork): hold back content until the realm reaches its phase, without
  deleting any of it. The gates and loot caps are data (`BezgelorWorld.ContentPhases.Manifest`);
  the current phase is a database setting (`BezgelorWorld.ContentPhases.Settings`) changed by
  `/c phase set <n>` with no restart. Both are cached in `:persistent_term`, since zones ask on
  every teleport, kill and vendor open.

  Upstream files call this module from one marked line each (`# reckless: content phases`), so
  merges from bezgelor rarely conflict. The design: docs/content-phases.md in WildStarLinux.

  Phase `:all` opens every gate and lifts every cap. It is what a stored phase 0 means, and the
  default while ExUnit runs, so bezgelor's own tests see the unphased game; a test of this
  module sets a phase with `put_phase/1`.
  """

  require Logger

  alias BezgelorWorld.ContentPhases.{Manifest, Settings}

  @key {__MODULE__, :state}

  @type phase :: pos_integer() | :all

  # -- state ------------------------------------------------------------------------

  @doc "The current phase: a number, or `:all` (every gate open)."
  @spec current() :: phase()
  def current, do: state().phase

  @doc "The compiled manifest in use."
  @spec manifest() :: Manifest.t()
  def manifest, do: state().manifest

  defp state do
    case :persistent_term.get(@key, nil) do
      nil ->
        s = load()
        :persistent_term.put(@key, s)
        s

      s ->
        s
    end
  end

  defp load do
    manifest =
      case Manifest.load() do
        {:ok, m} ->
          m

        {:error, reason} ->
          Logger.error("[ContentPhases] Manifest #{Manifest.path()} not loaded (#{inspect(reason)}): every gate open")
          %Manifest{default_phase: 0}
      end

    %{manifest: manifest, phase: effective(stored_phase(manifest))}
  end

  defp stored_phase(manifest) do
    cond do
      Application.get_env(:bezgelor_world, :content_phase) != nil -> Application.get_env(:bezgelor_world, :content_phase)
      testing?() -> 0
      true -> Settings.get() || manifest.default_phase
    end
  end

  defp testing?, do: List.keymember?(Application.started_applications(), :ex_unit, 0)

  defp effective(0), do: :all
  defp effective(n) when is_integer(n) and n > 0, do: n
  defp effective(_), do: :all

  @doc "Read the manifest and the stored phase again. `{:ok, phase}` or `{:error, reason}`."
  @spec reload() :: {:ok, phase()} | {:error, term()}
  def reload do
    case Manifest.load() do
      {:ok, m} ->
        phase = effective(stored_phase(m))
        :persistent_term.put(@key, %{manifest: m, phase: phase})
        Logger.info("[ContentPhases] Reloaded #{m.source}: phase #{phase}, #{length(m.gates)} gates")
        {:ok, phase}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Set and store the realm's phase (0 = every gate open). `{:ok, phase}` or `{:error, reason}`."
  @spec set(non_neg_integer(), integer() | nil) :: {:ok, phase()} | {:error, term()}
  def set(phase, account_id) when is_integer(phase) and phase >= 0 do
    old = current()

    with :ok <- Settings.put(phase, account_id) do
      new = effective(phase)
      :persistent_term.put(@key, %{state() | phase: new})
      Logger.info("[ContentPhases] Phase #{old} -> #{new}", account_id: account_id)
      :telemetry.execute([:bezgelor, :content_phases, :set], %{phase: phase}, %{account_id: account_id})
      {:ok, new}
    end
  end

  @doc "For tests: use `phase` (a number, 0 or `:all`) and `manifest` (default: the shipped one) until reset."
  @spec put_phase(phase() | 0, Manifest.t() | nil) :: :ok
  def put_phase(phase, manifest \\ nil) do
    m = manifest || state().manifest
    :persistent_term.put(@key, %{manifest: m, phase: if(phase == :all, do: :all, else: effective(phase))})
    :ok
  end

  @doc "For tests: forget the cached state."
  def reset, do: :persistent_term.erase(@key)

  # -- gates ------------------------------------------------------------------------

  @doc "Is a gate with this unlock phase open now?"
  @spec open_phase?(integer()) :: boolean()
  def open_phase?(unlock), do: open_at?(current(), unlock)

  defp open_at?(:all, _unlock), do: true
  defp open_at?(phase, unlock), do: unlock <= phase

  @doc "Is `id` of `kind` (one of `Manifest.id_kinds/0`, as an atom) held back by a closed gate?"
  @spec closed?(atom(), term()) :: boolean()
  def closed?(kind, id) do
    %{phase: phase, manifest: m} = state()

    phase != :all and
      case m.index |> Map.get(kind, %{}) |> Map.get(id) do
        nil -> false
        gates -> Enum.any?(gates, fn {_gate, unlock} -> not open_at?(phase, unlock) end)
      end
  end

  def world_open?(world_id), do: not closed?(:worlds, world_id)
  def portal_open?(creature_id), do: not closed?(:portal_creatures, creature_id)
  def transport_open?(creature_id), do: not closed?(:transport_creatures, creature_id)
  def quest_open?(quest_id), do: not closed?(:quests, quest_id)
  def item_open?(item_id), do: not closed?(:items, item_id)
  def vendor_open?(creature_id), do: not closed?(:vendor_creatures, creature_id)
  def schematic_open?(schematic_id), do: not closed?(:schematics, schematic_id)
  def reward_track_open?(track_id), do: not closed?(:reward_tracks, track_id)
  def reward_track_row_open?(row_id), do: not closed?(:reward_track_rows, row_id)
  def world_boss_open?(slug), do: not closed?(:world_bosses, to_string(slug))
  def account_currency_open?(currency_id), do: not closed?(:account_currencies, currency_id)
  def matching_game_type_open?(type), do: not closed?(:matching_game_types, type)
  def matching_map_open?(map_id), do: not closed?(:matching_maps, map_id)

  @doc """
  The group finder's maps (`BezgelorWorld.Matching.Data.maps/0`) without those of a closed gate:
  its map ids, game types and worlds.
  """
  @spec filter_maps([map()]) :: [map()]
  def filter_maps(maps) do
    if current() == :all,
      do: maps,
      else:
        Enum.filter(maps, fn m ->
          matching_map_open?(m.id) and matching_game_type_open?(m.game_type_id) and world_open?(m.world_id)
        end)
  end

  @doc "The closed gates, each `%{id, unlock_phase, ...}`."
  @spec closed_gates() :: [map()]
  def closed_gates do
    %{phase: phase, manifest: m} = state()
    Enum.reject(m.gates, &open_at?(phase, &1.unlock_phase))
  end

  @doc "The open gates."
  @spec open_gates() :: [map()]
  def open_gates do
    %{phase: phase, manifest: m} = state()
    Enum.filter(m.gates, &open_at?(phase, &1.unlock_phase))
  end

  @doc "The highest Prime level to offer, given the level the game would offer."
  @spec prime_max(non_neg_integer()) :: non_neg_integer()
  def prime_max(level) do
    closed_gates()
    |> Enum.map(& &1.prime_max_level)
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(level, &min/2)
  end

  @doc "The item-level cap for gear at vendor `creature_id`, or nil."
  @spec vendor_item_level_cap(non_neg_integer()) :: non_neg_integer() | nil
  def vendor_item_level_cap(creature_id) do
    closed_gates()
    |> Enum.map(fn g -> Map.get(g.vendor_caps, creature_id, Map.get(g.vendor_caps, :default)) end)
    |> Enum.reject(&is_nil/1)
    |> Enum.min(fn -> nil end)
  end

  @doc "What the open gates add to vendor `creature_id`: `[%{item_id, costs}]`."
  @spec vendor_additions(non_neg_integer()) :: [map()]
  def vendor_additions(creature_id), do: Enum.flat_map(open_gates(), &Map.get(&1.vendor_additions, creature_id, []))

  @doc """
  The loot cap for a gear roll in `context` (an atom of `Manifest.contexts/0`), veteran or not:
  the table of the highest phase at or below the current one (a later phase lifts a cap by
  listing its own table without it). nil = no cap.
  """
  @spec loot_cap(atom(), boolean()) :: non_neg_integer() | nil
  def loot_cap(context, veteran?) do
    %{phase: phase, manifest: m} = state()

    with n when is_integer(n) <- phase,
         [_ | _] = phases <- m.loot_caps |> Map.keys() |> Enum.filter(&(&1 <= n)),
         %{} = caps <- m.loot_caps |> Map.fetch!(Enum.max(phases)) |> Map.get(context) do
      if veteran?, do: caps.veteran, else: caps.normal
    else
      _ -> nil
    end
  end

  @doc "The gates naming `id` of `kind`, with whether each is open: `[{gate_id, unlock_phase, open?}]`."
  @spec why(atom(), term()) :: [{String.t(), integer(), boolean()}]
  def why(kind, id) do
    state().manifest.index
    |> Map.get(kind, %{})
    |> Map.get(id, [])
    |> Enum.map(fn {gate, unlock} -> {gate, unlock, open_phase?(unlock)} end)
  end
end
