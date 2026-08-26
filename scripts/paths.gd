extends Node
# =============================================================================
# paths.gd - the one place that knows where the files we do not ship actually
# live.
# =============================================================================
# This project deliberately owns almost no art. Card faces, house sigils,
# counter tokens, board backgrounds and fonts are all read at runtime from a
# local keyteki checkout, and the cardbacks/playmat from a sibling folder of
# personal assets. That keeps proprietary material out of git (keyteki does the
# same - it ships no card images either), but it means half a dozen scripts
# need to agree on where those folders are.
#
# They used to agree by each hardcoding "/home/mikey/dev/keyforge/...", which
# meant the project only ran on one machine, in one directory, and moving the
# checkout broke it in six places at once. Everything now asks here instead.
#
# The defaults assume the layout this project actually has:
#
#   dev/keyforge/
#     godot-client/     <- res:// is here
#     keyteki/          <- the rules engine, and nearly all the art
#     local-assets/     <- cardbacks and the playmat
#
# so nothing needs configuring in the normal case. Both roots can be pointed
# elsewhere with an environment variable, which is what a second checkout or a
# CI run would use.

const ENV_KEYTEKI := "KEYTEKI_ROOT"
const ENV_LOCAL := "KEYFORGE_LOCAL_ASSETS"

## The two roots everything below hangs off.
var keyteki_root: String = ""
var local_assets: String = ""

## keyteki's card scans, populated by its own `npm run fetchdata`.
var card_art_dir: String = ""
## keyteki's client art: house sigils, counter tokens, amber, chains, keys.
var ui_icon_dir: String = ""
## keyteki's board backgrounds - a generic one plus one per house.
var board_bg_dir: String = ""
## keyteki's fonts. Bombardier is KeyForge's own display face.
var font_dir: String = ""
## Our cardbacks, derived from real sleeve art.
var cardback_dir: String = ""
## keyteki's compose file, so a restart needs no working directory.
var compose_file: String = ""


func _ready() -> void:
	# res:// globalized is the project folder itself; its parent is the
	# workspace holding keyteki and local-assets alongside it.
	#
	# simplify_path() first is load-bearing: globalize_path("res://") comes back
	# WITH a trailing slash, and get_base_dir() on ".../godot-client/" returns
	# ".../godot-client" - the project itself, not its parent. That mistake is
	# invisible until something looks for a file, which is exactly what the
	# warnings at the bottom of this function are for.
	var project_dir := ProjectSettings.globalize_path("res://").simplify_path()
	var workspace := project_dir.get_base_dir()

	keyteki_root = _from_env(ENV_KEYTEKI, workspace.path_join("keyteki"))
	local_assets = _from_env(ENV_LOCAL, workspace.path_join("local-assets"))

	card_art_dir = keyteki_root.path_join("public/img/cards")
	ui_icon_dir = keyteki_root.path_join("client/assets/img")
	board_bg_dir = ui_icon_dir.path_join("bgs")
	font_dir = keyteki_root.path_join("client/assets/fonts")
	cardback_dir = local_assets

	compose_file = keyteki_root.path_join("docker-compose.yml")

	# Warn once, loudly, at startup rather than letting it surface later as
	# dozens of "no art for <card>" warnings that name the symptom and not the
	# cause. Missing art is survivable (cards fall back to face-down), so this
	# is a warning and not an error.
	if not DirAccess.dir_exists_absolute(card_art_dir):
		push_warning(("Paths: no card art at %s - set %s to your keyteki checkout, "
				+ "and check it has run `npm run fetchdata`") % [card_art_dir, ENV_KEYTEKI])
	if not DirAccess.dir_exists_absolute(local_assets):
		push_warning("Paths: no local assets at %s - set %s" % [local_assets, ENV_LOCAL])


## An absolute path from the environment, or the default. Trailing separators
## are trimmed so path_join below never produces a doubled slash.
func _from_env(name: String, fallback: String) -> String:
	var value := OS.get_environment(name).strip_edges()
	if value.is_empty():
		return fallback.simplify_path()
	return value.trim_suffix("/").simplify_path()


## Resolves an @export path override against its default.
##
## Every consumer keeps its @export so a single scene can still be pointed at
## something unusual from the Inspector - but the export now defaults to EMPTY,
## meaning "whatever Paths worked out", rather than carrying a copy of an
## absolute path that only exists on one machine.
func resolve(override: String, fallback: String) -> String:
	return fallback if override.strip_edges().is_empty() else override
