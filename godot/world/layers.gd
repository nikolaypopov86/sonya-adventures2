# Collision layer bit values shared by all world scripts (contract §5).
# Plain script (no class_name) so it can be preloaded without a global class cache.
extends RefCounted

const WORLD_STATIC := 1
const MOVING_PLATFORM := 2
const PLAYER := 4
const PICKUPS := 8
const INTERACTABLES := 16
const DYNAMIC_ITEM := 32
const ICE := 64
const SAND := 128
const LVL_WALL := 256

# Player scans everything solid except pickups/interactables.
const PLAYER_MASK := WORLD_STATIC | MOVING_PLATFORM | DYNAMIC_ITEM | ICE | SAND | LVL_WALL
# Dynamic items scan the world; they do NOT scan the player layer (push is a controlled impulse).
const DYNAMIC_ITEM_MASK := WORLD_STATIC | MOVING_PLATFORM | DYNAMIC_ITEM | ICE | SAND | LVL_WALL
