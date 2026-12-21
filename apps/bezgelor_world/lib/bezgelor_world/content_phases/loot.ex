defmodule BezgelorWorld.ContentPhases.Loot do
  @moduledoc """
  Loot under the content phases (Reckless fork).

  **Context.** `with_context/3` (called from `BezgelorWorld.Zone.Loot` before a kill's roll)
  records where the kill happened in the loot config: `{context, veteran?}`, the context one of
  open world, expedition, adventure, dungeon, raid (the zone's instance kind) or world boss (a
  raid-rank boss outside an instance). Public event rewards say `:public_event` (`context/2`).

  **Caps.** `capped/2` (called from `BezgelorWorld.Loot.Roller.gear_item/5`) drops from a random
  gear roll's candidates every item above the context's cap (`ContentPhases.loot_cap/2`) and every
  item a closed gate names. Nothing left means no gear from that roll.

  **Boss tables.** `boss_drops/4` (called after the roll) replaces the random gear of a creature
  with a table in `priv/content_phases/boss_loot.json` by picks from its own list, one for one,
  and adds the table's extra drops (a Complexity Matrix from a veteran final boss). A world boss
  without a table has its legendary gear rolls rolled again as epic. Each table
  names its basis: the boss's archived Jabbithole page, matched by item name to the current client
  items, or the dungeon's item list (item sources 90 to 94) by name.
  """

  alias BezgelorWorld.ContentPhases
  alias BezgelorWorld.ContentPhases.Manifest

  @tables_key {__MODULE__, :boss_tables}
  @ctx :content_phase_context

  # -- context ---------------------------------------------------------------------

  @doc "The loot `config` with the context of a kill in zone `state` of a creature with `profile`."
  @spec with_context(map(), map(), map()) :: map()
  def with_context(config, state, profile), do: Map.put(config, @ctx, kill_context(state, profile))

  @doc "The loot `config` with a fixed context (`:public_event`, ...)."
  @spec context(map(), atom(), boolean()) :: map()
  def context(config, context, veteran? \\ false), do: Map.put(config, @ctx, {context, veteran?})

  @doc "The `{context, veteran?}` of a kill."
  @spec kill_context(map(), map()) :: {atom(), boolean()}
  def kill_context(state, profile) do
    doc = BezgelorData.Instances.for_world(Map.get(state, :zone_id))
    instance = state |> Map.get(:zone_data) |> Kernel.||(%{}) |> Map.get(:instance)
    veteran? = match?(%{difficulty: 1}, instance)

    context =
      case is_map(doc) && doc["kind"] do
        "dungeon" -> :dungeon
        "adventure" -> :adventure
        "expedition" -> :expedition
        "raid" -> :raid
        _ -> if Map.get(profile, :tier) == :raid_boss, do: :world_boss, else: :open_world
      end

    {context, veteran?}
  end

  # -- caps ------------------------------------------------------------------------

  @doc """
  `usable` (a function filtering a gear candidate list, as `Roller.gear_item/5` builds it) with
  the current phase's cap for the config's context and the closed gates applied after it.
  """
  @spec capped((list() -> list()), map()) :: (list() -> list())
  def capped(usable, config) do
    if ContentPhases.current() == :all do
      usable
    else
      {context, veteran?} = Map.get(config, @ctx, {:open_world, false})
      cap = ContentPhases.loot_cap(context, veteran?)
      fn items -> items |> usable.() |> Enum.filter(&allowed?(&1, cap)) end
    end
  end

  defp allowed?(item, cap),
    do: (is_nil(cap) or (Map.get(item, :pl) || 0) <= cap) and ContentPhases.item_open?(item.id)

  # -- boss tables -----------------------------------------------------------------

  @doc """
  A kill's `drops` with the random gear of a creature that has a boss table replaced by picks
  from it (`rand` a 0-arity function giving a float in [0, 1)). With every gate open (phase
  `:all`) the tables are not used.
  """
  @spec boss_drops([map()], map(), map(), (-> float())) :: [map()]
  def boss_drops(drops, profile, config, rand) do
    case ContentPhases.current() != :all && Map.get(tables(), Map.get(profile, :creature_id)) do
      false ->
        drops

      nil ->
        if match?({:world_boss, _}, Map.get(config, @ctx)), do: no_legendaries(drops, profile, config, rand), else: drops

      table ->
        pool = Enum.filter(table.gear, &ContentPhases.item_open?/1)
        {gear, rest} = Enum.split_with(drops, &(&1[:source] == :gear))
        picks = pick_distinct(pool, length(gear) + table.extra_gear, rand)

        extras =
          for %{item_id: id, chance: p, count: n} <- table.extras,
              ContentPhases.item_open?(id),
              p >= 1.0 or rand.() < p,
              do: drop(id, n, :boss_extra)

        rest ++ Enum.map(picks, &drop(&1, 1, :gear)) ++ extras
    end
  end

  # A world boss without a table: a legendary gear roll becomes an epic one (D1: no legendaries).
  defp no_legendaries(drops, profile, config, rand) do
    Enum.flat_map(drops, fn
      %{source: :gear, quality: q} when q > 5 ->
        case BezgelorWorld.Loot.Roller.gear_item(profile, 5, config, [], rand) do
          nil -> []
          item -> [drop(item.id, 1, :gear)]
        end

      d ->
        [d]
    end)
  end

  defp pick_distinct(_pool, n, _rand) when n <= 0, do: []
  defp pick_distinct([], _n, _rand), do: []

  defp pick_distinct(pool, n, rand) do
    i = min(trunc(rand.() * length(pool)), length(pool) - 1)
    {item, left} = List.pop_at(pool, i)
    [item | pick_distinct(left, n - 1, rand)]
  end

  defp drop(id, count, source) do
    quality =
      case BezgelorData.get_item(id) do
        {:ok, i} -> i.quality_id
        _ -> 1
      end

    %{kind: :item, item_id: id, count: count, quality: quality, source: source}
  end

  @doc "The boss tables: `%{creature_id => %{gear: [item_id], extra_gear: n, extras: [...]}}`."
  @spec tables() :: map()
  def tables do
    case :persistent_term.get(@tables_key, nil) do
      nil ->
        t = load_tables()
        :persistent_term.put(@tables_key, t)
        t

      t ->
        t
    end
  end

  @doc "For tests and `/c phase reload`: read the boss tables again."
  def reload_tables, do: :persistent_term.erase(@tables_key)

  defp load_tables do
    with {:ok, body} <- File.read(Path.join(Manifest.priv_dir(), "boss_loot.json")),
         {:ok, %{"creatures" => creatures}} <- Jason.decode(body) do
      for {id, t} <- creatures, into: %{} do
        {String.to_integer(id),
         %{
           gear: Map.get(t, "gear", []),
           extra_gear: Map.get(t, "extra_gear", 0),
           extras:
             for(e <- Map.get(t, "extras", []), do: %{item_id: e["item_id"], chance: e["chance"], count: Map.get(e, "count", 1)})
         }}
      end
    else
      _ -> %{}
    end
  end
end
