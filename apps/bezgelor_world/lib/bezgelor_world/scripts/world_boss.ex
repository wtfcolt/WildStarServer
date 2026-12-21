defmodule BezgelorWorld.Scripts.WorldBoss do
  @moduledoc """
  An open-world boss's lifecycle, as a map script bound by the registry to
  the boss's world for every world boss with a `script` block in
  `world-bosses.json` (its args are the boss spec, see
  `BezgelorWorld.Script.EncounterSpec.load_world_bosses/0`). The fight itself
  is the boss's encounter script (`BezgelorWorld.Script.Encounter`).

  States (**guess**, built from the public event's objective types as the
  research doc proposes; docs/world-bosses/kraggar.md):

    * `:idle` - waiting for the natural respawn (uniformly 24-48 h after the
      zone starts or the last kill: "1-2 days", reference) or a summon;
    * `:arriving` - the public event starts and the arrival countdown runs
      (the timer objective, 120 s for Kraggar: "... is reforming!", derived);
    * `:active` - the boss is spawned at its WorldLocation2 anchor;
    * a wipe: the encounter despawns the boss on reset and signals
      `boss_reset`; the countdown runs again ("reforming") and the boss returns
      at full health;
    * the kill: the kill objective advances, the public event completes
      (success), and the natural respawn timer starts again.

  An arrival can also wait on **plates** (`world_boss.plates` in the data; Mechathorn's objective 2654,
  "Stand on all 6 pressure plates"): while the boss is arriving the script checks once a second whether a
  live player stands on every plate, and then the boss arrives at once, as the Data Cache would bring him
  (designed: the plates are a way to skip the wait; the positions are a guess).

  Signals (the portal's "trigger hook" and the `/c script` GM command):
  `:summon` (start the arrival now), `:spawn_now` (skip the countdown),
  `:despawn` (remove the boss, back to idle), each for one boss of the world (`mine?/2`). The Data Cache summon (75
  Progenitor Access Particles, derived) needs item use on the cache and comes
  with the public events feature.
  """
  use BezgelorWorld.Script

  alias BezgelorProtocol.Packets.World.Chat.ServerChat

  require Logger

  @hour_ms 3_600_000
  @plate_check_ms 1_000

  @impl true
  def on_load(ctx) do
    boss = args(ctx)
    {[natural_respawn(boss)], %{phase: :idle, since: now(ctx)}}
  end

  # Several bosses can share a world (Kraggar, Metal Maw Prime and Grendelus in Eastern, Metal Maw,
  # Dreamspore and King Honeygrave in Western, Scorchwing and Gargantua in Blighthaven's): a signal is for
  # one of them. `data.boss` names it (a slug); a GM's command carries his `position` and goes to the
  # boss whose anchor is nearest; a signal with neither (the portal's trigger) goes to the world's default
  # boss (`world_boss.default_in_world` in the data), else the first by slug.
  @impl true
  def on_signal(name, data, ctx) when name in [:summon, "summon"] do
    cond do
      not mine?(data, ctx) -> :ok
      not BezgelorWorld.ContentPhases.world_boss_open?(args(ctx).slug) -> :ok # reckless: content phases
      state(ctx).phase in [:idle, :defeated] -> arrive(ctx)
      true -> :ok
    end
  end

  def on_signal(name, data, ctx) when name in [:spawn_now, "spawn_now"] do
    cond do
      not mine?(data, ctx) -> :ok
      state(ctx).phase == :active -> :ok
      true -> spawn_boss(ctx, [{:public_event, :start, args(ctx).public_event_id}, {:cancel_timer, :arrive}])
    end
  end

  def on_signal(name, data, ctx) when name in [:boss_reset, "boss_reset"] do
    if mine?(data, ctx) and state(ctx).phase == :active do
      Logger.info("[Script] #{args(ctx).name} is reforming after a wipe", zone_id: ctx.world_id)
      arrive(ctx, "#{args(ctx).name} is reforming!")
    else
      :ok
    end
  end

  def on_signal(name, data, ctx) when name in [:despawn, "despawn"] do
    if mine?(data, ctx) do
      {[{:despawn, {:spawned, :boss}}, {:cancel_timer, :arrive}, {:cancel_timer, :plates}, natural_respawn(args(ctx))],
       %{state(ctx) | phase: :idle, since: now(ctx)}}
    else
      :ok
    end
  end

  def on_signal(_name, _data, _ctx), do: :ok

  @doc """
  Is a signal for this boss? (see above). With one boss in the world every signal is.
  """
  def mine?(data, ctx) do
    boss = args(ctx)

    siblings =
      BezgelorWorld.Script.Registry.world_bosses()
      |> Map.values()
      |> Enum.filter(&(&1.world_id == boss.world_id))
      |> Enum.sort_by(& &1.slug)

    case {field(data, :boss), field(data, :position), siblings} do
      {_, _, [_]} -> true
      {slug, _, _} when is_binary(slug) -> slug == boss.slug
      {_, {_, _, _} = position, _} -> nearest(siblings, position).slug == boss.slug
      _ -> (Enum.find(siblings, & &1.default) || hd(siblings)).slug == boss.slug
    end
  end

  defp field(%{} = data, key), do: Map.get(data, key) || Map.get(data, Atom.to_string(key))
  defp field(_data, _key), do: nil

  defp nearest(bosses, position),
    do: Enum.min_by(bosses, &BezgelorWorld.Script.Context.distance(&1.position, position))

  @impl true
  def on_timer(:natural_spawn, _data, ctx) do
    # reckless: content phases (a boss of a closed phase stays idle and looks again in an hour)
    if BezgelorWorld.ContentPhases.world_boss_open?(args(ctx).slug),
      do: if(state(ctx).phase in [:idle, :defeated], do: arrive(ctx), else: :ok),
      else: {[{:timer, :natural_spawn, 3_600_000}], state(ctx)}
  end

  def on_timer(:arrive, _data, ctx) do
    if state(ctx).phase == :arriving, do: spawn_boss(ctx, []), else: :ok
  end

  # The plates: once every plate has a player on it the wait is over.
  def on_timer(:plates, _data, ctx) do
    boss = args(ctx)

    cond do
      state(ctx).phase != :arriving or boss.plates == nil ->
        :ok

      plates_covered?(ctx, boss.plates) ->
        Logger.info("[Script] #{boss.name}: all #{length(boss.plates.positions)} plates are held, the wait is over", zone_id: ctx.world_id)
        BezgelorWorld.Scripts.BossKit.mechanic(boss.name, "pressure_plates", "bypassed")
        spawn_boss(ctx, [{:cancel_timer, :arrive}])

      true ->
        [{:timer, :plates, @plate_check_ms}]
    end
  end

  def on_timer(_name, _data, _ctx), do: :ok

  @impl true
  def on_unit_death(%{type: :creature, creature_id: id}, _killer, ctx) do
    boss = args(ctx)

    if id == boss.creature_id and state(ctx).phase == :active do
      advance =
        if boss.kill_objective_id,
          do: [{:public_event, :advance, boss.public_event_id, boss.kill_objective_id, 1}],
          else: []

      {advance ++
         [
           {:public_event, :complete, boss.public_event_id, :success},
           announce("#{boss.name} has been defeated!"),
           natural_respawn(boss)
         ], %{state(ctx) | phase: :defeated, since: now(ctx)}}
    else
      :ok
    end
  end

  def on_unit_death(_unit, _killer, _ctx), do: :ok

  # -- steps ---------------------------------------------------------------------------

  defp arrive(ctx, text \\ nil) do
    boss = args(ctx)

    countdown =
      if boss.countdown_objective_id,
        do: [{:public_event, :activate, boss.public_event_id, {boss.countdown_objective_id, 1}}],
        else: []

    plates =
      if boss.plates,
        do: [
          {:public_event, :activate, boss.public_event_id, {boss.plates.objective_id, length(boss.plates.positions)}},
          {:timer, :plates, @plate_check_ms}
        ],
        else: []

    {[
       {:public_event, :start, boss.public_event_id}
     ] ++
       countdown ++
       plates ++
       [
         announce(text || "#{boss.name} is coming!"),
         {:timer, :arrive, boss.arrival_ms}
       ], %{state(ctx) | phase: :arriving, since: now(ctx)}}
  end

  defp spawn_boss(ctx, extra) do
    boss = args(ctx)
    Logger.info("[Script] #{boss.name} spawns at #{inspect(boss.position)}", zone_id: ctx.world_id)

    kill =
      if boss.kill_objective_id,
        do: [{:public_event, :activate, boss.public_event_id, boss.kill_objective_id}],
        else: []

    # The wait is over (the plates were held, or the defence system has run down): the plates objective is done.
    plates =
      if boss.plates,
        do: [
          {:cancel_timer, :plates},
          {:public_event, :advance, boss.public_event_id, boss.plates.objective_id, length(boss.plates.positions)}
        ],
        else: []

    {extra ++
       plates ++
       kill ++
       [
         {:spawn, boss.creature_id, boss.position, [tag: :boss, yaw: boss.yaw] ++ if(boss.level, do: [level: boss.level], else: [])},
         announce("#{boss.name} has arrived!")
       ], %{state(ctx) | phase: :active, since: now(ctx)}}
  end

  # Is there a live player on every plate? (2D distance: the plates stand on the ground, players at their own height.)
  defp plates_covered?(ctx, %{positions: positions, radius: radius}) do
    players = ctx |> BezgelorWorld.Script.Context.players() |> Enum.filter(& &1.alive?)

    Enum.all?(positions, fn {px, _py, pz} ->
      Enum.any?(players, fn %{position: {x, _y, z}} -> :math.sqrt((x - px) * (x - px) + (z - pz) * (z - pz)) <= radius end)
    end)
  end

  # Uniformly between the min and max natural respawn (designed; "1-2 days").
  defp natural_respawn(boss) do
    {min_h, max_h} = boss.respawn_hours
    ms = min_h * @hour_ms + :rand.uniform(max((max_h - min_h) * @hour_ms, 1))
    {:timer, :natural_spawn, ms}
  end

  # A system line to everyone in the zone (the public event's tracker shows
  # the countdown and the kill objective: BezgelorWorld.Zone.PublicEvents).
  defp announce(text), do: {:packet, :players, ServerChat.system(text)}
end
