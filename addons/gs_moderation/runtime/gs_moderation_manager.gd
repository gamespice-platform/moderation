@tool
class_name GSModerationManager
extends GSSimModerationManager

## Issues, revokes and answers questions about punishments.
##
## [codeblock]
## var mod := GSModerationManager.new()
## mod.store = GSPunishmentStoreFile.new("user://moderation.json")
## add_child(mod)
## await mod.load_all()
##
## await mod.issue(GSPunishment.Kind.VOICE_MUTE, "uid:1234", "mic spam", "admin:sarah", 3600)
## mod.is_voice_muted_key("uid:1234")   # true, and still true after they reconnect
## [/codeblock]
##
## [b]The reason this exists next to GameSpice Server's ban manager, which already bans.[/b]
## GameSpice Server's bans are durable and its mutes are not: `GSClientSession.silence()` sets
## two booleans on a session object, and a session is destroyed when its player
## disconnects. So a muted player reconnects and can talk, which is the first thing
## anybody who has been muted tries, and it is the most common complaint on any community
## server. Bans persisting and mutes not is not a design, it is an accident of where the
## state happened to live.
##
## Here a mute is the same kind of record a ban is: stored, expiring, scoped, revocable
## and on the player's history. GameSpice Server keeps its own ban list and nothing about it
## changes; this is what a deployment adds when it wants a mute to mean something.
##
## [b]It publishes itself as [code]gs_mute_source[/code][/b], which is the name
## [GSVoiceRouter] looks up. That is the whole integration: neither addon imports the
## other, and a project with only one of them works.

const CHANNEL := "moderation"
const SERVICE := &"gs_moderation"

## The immunity an automatic guard issues with. It passes every rank and is recorded as 0, so a
## moderator or the console can lift what it did.
const SYSTEM_IMMUNITY := 0x7FFFFFFF

## The registry name GameSpice Voice's router asks for. Answering it is the integration.
const MUTE_SERVICE := &"gs_mute_source"

## The registry name GameSpice Server's admission check looks for.
##
## Same shape as [constant MUTE_SERVICE] and for the same reason: GameSpice Server asks whether
## a connecting client may be admitted, this answers, and neither addon names the other.
## What is registered here answers
## [code]check_admission(uid: String, address: String) -> GSResult[/code].
const BAN_SERVICE := &"gs_ban_source"

## Where GameSpice Server registers itself; see [method is_chat_muted].
const SERVER_SERVICE := &"gs_server"

## A punishment was issued.
signal punished(punishment: GSPunishment)

## A punishment was lifted early.
signal revoked(punishment: GSPunishment, by: String)

## A punishment ran out. Emitted once, when a read first notices, not on a timer.
signal expired(punishment: GSPunishment)

@export_group("Scope")

## What this server calls itself, matched against [member GSPunishment.scope].
##
## Empty means every punishment applies here, which is what one server wants. A community
## running a surf server and a deathmatch server sets it so a mute on one need not be a
## mute on the other.
@export var server_scope: String = ""

@export_group("Limits")

## Longest punishment a caller with no explicit allowance may issue, in seconds.
##
## 0 removes the ceiling. It exists because "permanent" is a decision a community makes
## deliberately and a junior moderator's first week is not the moment to make it by
## typing a zero.
@export var max_duration_sec: int = 0

## Whether equal immunity may act on equal immunity.
##
## Off, which is the rule every admin system converges on: two moderators at the
## same level
## muting each other in a loop has no correct resolution, so it is forbidden rather than
## raced.
@export var equal_immunity_may_act: bool = false

@export_group("Service")

## Publish under [constant MUTE_SERVICE] so GameSpice Voice finds this without importing it.
@export var register_mute_source: bool = true

## Publish under [constant BAN_SERVICE] so GameSpice Server enforces these bans at connect.
##
## [b]On by default, and it is the difference between a ban and a note about one.[/b]
## Nothing in this addon can refuse a connection — there is no session list here and no
## socket — so a [constant GSPunishment.Kind.BAN] recorded with nobody registered is a
## row in a file that stops nothing. A deployment keeping its bans in GameSpice Server's own
## [code]GSBanManager[/code] instead should turn this off rather than run two lists.
@export var register_ban_source: bool = true

## Where punishments are kept. A file store is created if unset.
var store: GSPunishmentStore = null

## Turns a transport peer id into the durable key a punishment is against.
##
## [b]This is the seam, and getting it wrong is silent.[/b] GameSpice Voice's router asks
## `is_voice_muted(peer)` because a peer id is all a transport knows. A punishment is
## against a durable subject, because a peer id is reused within minutes and means
## nothing after a disconnect. Something has to map one to the other and only the host
## knows how: it is GameSpice User's pseudonymous id on one deployment, an account uid on
## another, a device id for a guest on a third.
##
## Left unset, the mapping is `str(peer)`, which is [b]correct only for a single-process
## test[/b] and is wrong on a real server in a way that enforces nothing and reports
## nothing. [method describe_lines] says so out loud, and so does a warning on the first
## lookup.
var key_for_peer: Callable = Callable()

## The local viewer's immunity, set by the host from its own permission system. Above 0 the viewer may moderate: a scoreboard's row menu (GameSpice Menu) offers Ban only when [method viewer_may_moderate] says so. It only decides what is [i]offered[/i]; [method issue] still checks immunity itself.
var viewer_immunity: int = 0

## Overrides [member viewer_immunity] when valid: `func() -> bool`, for a host whose answer is a permission ("ban") and not a rank.
var viewer_permission_fn: Callable = Callable()

## id -> GSPunishment, everything known.
var _records: Dictionary = {}
var _empty_records: Array[GSPunishment] = []
## subject -> Array[String] of ids, so a lookup does not walk every record.
var _by_subject: Dictionary = {}

# id -> the expires_at already announced by [signal expired].
var _announced_expired: Dictionary[String, int] = {}
## How many [method load_all] calls are waiting on the store, and what was issued or lifted
## meanwhile (id -> GSPunishment): their answer may predate it.
var _loading: int = 0
var _changed_while_loading: Dictionary[String, GSPunishment] = {}
var _registered: bool = false
var _registered_bans: bool = false
var _warned_about_mapping: bool = false


func _ready() -> void:
	if Engine.is_editor_hint():
		return

	if store == null:
		store = GSPunishmentStoreFile.new()

	GSRegistry.register(SERVICE, self)

	if register_mute_source:
		GSRegistry.register(MUTE_SERVICE, self)
		_registered = true

	if register_ban_source:
		GSRegistry.register(BAN_SERVICE, self)
		_registered_bans = true


func _exit_tree() -> void:
	GSRegistry.unregister_instance(SERVICE, self)
	if _registered:
		GSRegistry.unregister_instance(MUTE_SERVICE, self)
	if _registered_bans:
		GSRegistry.unregister_instance(BAN_SERVICE, self)


# --- Loading ---------------------------------------------------------------

## Reads the store. A failure keeps whatever is already in force.
func load_all() -> GSResult:
	if store == null:
		return GSResult.fail(GSError.CODE_STATE, "No punishment store.")

	_loading += 1
	var loaded: GSResult = await store.load_all()
	_loading -= 1
	var changed := _changed_while_loading.values()
	if _loading == 0:
		_changed_while_loading.clear()

	if not loaded.ok:
		# Kept, not cleared. Starting with an empty list on a read error readmits
		# everybody who was ever removed, silently, which is the worst of both.
		GSLog.error(CHANNEL, "could not load punishments; keeping what is in force", {
			"why": loaded.error.message, "in_force": _records.size()
		})
		return loaded

	var before := _records.size()
	_records.clear()
	_by_subject.clear()

	for punishment in (loaded.value as Array):
		_index(punishment as GSPunishment)
	for punishment in changed:
		_index(punishment as GSPunishment)

	# A shared list is read every minute, so an unchanged count is not news.
	var level := GSLog.Level.DEBUG if _records.size() == before else GSLog.Level.INFO
	GSLog.at(level, CHANNEL, "punishments loaded", {
		"records": _records.size(), "store": store.store_name()
	})

	return GSResult.success(_records.size())


# --- Issuing ---------------------------------------------------------------

## Records a punishment and persists it before it takes effect here.
##
## Awaited, and the write happens first: a store that refuses must not leave a punishment
## that exists on one server and nowhere else, which is exactly the split-brain a shared
## store is bought to avoid.
# hot-script: rules runs per typed command or moderation action. Per-tick work here: WRITE IT IN RUST.
func issue(
	kind: GSPunishment.Kind,
	subject: String,
	reason: String,
	issuer: String = "console",
	duration_sec: int = 0,
	issuer_immunity: int = 0,
	evidence: Dictionary = {}
) -> GSResult:
	var prepared: GSResult = _prepare_issue(kind, subject, reason, issuer, duration_sec, issuer_immunity, evidence)
	if not prepared.ok:
		return prepared
	var punishment: GSPunishment = prepared.value

	if store != null and store.is_writable():
		var stored: GSResult = await store.put(punishment)
		if not stored.ok:
			return stored.wrap("The punishment was not recorded, so it was not applied.")
	elif store != null:
		# A legitimate configuration: a server enforcing a centrally managed list. Said
		# plainly rather than appearing to work and vanishing on the next refresh.
		return GSResult.fail(
			GSError.CODE_FORBIDDEN,
			"This server's punishment store is read only.",
			"issued centrally; this server enforces rather than adds"
		)

	_install_issue(punishment)

	GSLog.info(CHANNEL, "punished", {
		"kind": GSPunishment.kind_name(kind),
		"subject": subject,
		"by": issuer,
		"for": "permanent" if duration_sec <= 0
			else GSPunishment.format_duration(duration_sec),
	})

	return GSResult.success(punishment)


## Lifts a punishment early, keeping the record.
# hot-script: rules runs per typed command or moderation action. Per-tick work here: WRITE IT IN RUST.
func revoke(
	id: String, by: String = "console", reason: String = "", by_immunity: int = 0
) -> GSResult:
	var punishment: Variant = _records.get(id)

	if punishment == null:
		return GSResult.fail(
			GSError.CODE_IO, "No punishment with that id.", id
		)

	var typed: GSPunishment = punishment

	if typed.revoked:
		return GSResult.fail(
			GSError.CODE_STATE, "That punishment has already been lifted."
		)

	# A junior cannot undo a senior's decision, which is the other half of what immunity
	# is for and the half that usually gets left out.
	#
	# [b]Only when the issuer actually had rank.[/b] Requiring strictly greater immunity
	# unconditionally meant a punishment issued at the default of 0 could never be lifted
	# by a caller at the default of 0, which is every ordinary `unmute` on a server that
	# has not configured immunity at all. Zero means "no immunity to respect", not "the
	# highest rank there is".
	var rank := typed.issuer_immunity if typed.issuer_immunity < SYSTEM_IMMUNITY else 0
	if rank > 0 and not _may_act_on(by_immunity, rank):
		return GSResult.fail(
			GSError.CODE_FORBIDDEN,
			"That was issued by somebody with higher immunity than you.",
			"theirs %d, yours %d" % [typed.issuer_immunity, by_immunity]
		)

	typed.revoked = true
	typed.revoked_by = by
	typed.revoked_at = int(Time.get_unix_time_from_system())
	typed.revoke_reason = reason

	if store != null and store.is_writable():
		var stored: GSResult = await store.update(typed)
		if not stored.ok:
			# Rolled back, so what is in memory matches what is on disk. A revoke that
			# only happened locally comes back on the next load and looks like the
			# moderator's action was ignored.
			typed.revoked = false
			typed.revoked_by = ""
			typed.revoked_at = 0
			typed.revoke_reason = ""
			return stored.wrap("The lift was not recorded, so it was not applied.")

	# Again: a load that finished during the write replaced the record with an older one.
	_index_change(typed)
	revoked.emit(typed, by)

	GSLog.info(CHANNEL, "punishment lifted", {"id": id, "by": by})

	return GSResult.success(typed)


## Lifts every active punishment of a kind against a subject. What `unmute` calls.
# hot-script: rules runs per typed command or moderation action. Per-tick work here: WRITE IT IN RUST.
func revoke_all(
	subject: String,
	kind: GSPunishment.Kind,
	by: String = "console",
	by_immunity: int = 0
) -> GSResult:
	var lifted := 0

	for punishment in active_for(subject):
		if punishment.kind != kind:
			continue
		var result: GSResult = await revoke(punishment.id, by, "", by_immunity)
		if result.ok:
			lifted += 1

	if lifted == 0:
		return GSResult.fail(
			GSError.CODE_STATE,
			"There is nothing of that kind to lift against them.",
			subject
		)

	return GSResult.success(lifted)


# --- Asking ----------------------------------------------------------------

# A voice router reads this ~50 times a second per speaker; a listener is told once.
## Everything ever recorded against a subject, newest first. The history is the point.
func history_for(subject: String) -> Array[GSPunishment]:
	var out: Array[GSPunishment] = []
	var ids: Variant = _by_subject.get(subject)

	if ids == null:
		return out

	for id in (ids as PackedStringArray):
		var punishment: GSPunishment = _records.get(id)
		if punishment != null:
			out.append(punishment)

	out.sort_custom(
		func(a: GSPunishment, b: GSPunishment) -> bool: return a.issued_at > b.issued_at
	)

	return out


## Bans an address, with the port and any decoration stripped off it.
##
## [b]The blunt instrument, and it is here because the precise one does not always
## exist.[/b] An account ban is exact and survives a reconnect — and only works on a
## player who has an account. A guest comes back as a different guest, which is most of
## the people a server actually has to remove. An address ban catches everybody behind it,
## including a household and everybody behind one NAT, and is defeated by a router reboot.
## Neither is sufficient alone, which is why both exist.
# hot-script: rules runs per typed command or moderation action. Per-tick work here: WRITE IT IN RUST.
func ban_address(
	address: String,
	reason: String,
	issuer: String = "console",
	duration_sec: int = 0,
	issuer_immunity: int = 0
) -> GSResult:
	var subject := GSPunishmentSubject.for_address(address)

	if subject == "":
		return GSResult.fail(GSError.CODE_INVALID, "No address given.")

	return await issue(
		GSPunishment.Kind.BAN, subject, reason, issuer, duration_sec, issuer_immunity
	)


## Bans a durable person id, whatever a deployment keys people on.
# hot-script: rules runs per typed command or moderation action. Per-tick work here: WRITE IT IN RUST.
func ban_uid(
	uid: String,
	reason: String,
	issuer: String = "console",
	duration_sec: int = 0,
	issuer_immunity: int = 0
) -> GSResult:
	var subject := GSPunishmentSubject.for_uid(uid)

	if subject == "":
		return GSResult.fail(GSError.CODE_INVALID, "No account id given.")

	return await issue(
		GSPunishment.Kind.BAN, subject, reason, issuer, duration_sec, issuer_immunity
	)


func is_banned_address(address: String) -> bool:
	var subject := GSPunishmentSubject.for_address(address)
	return subject != "" and is_banned_key(subject)


# --- What GameSpice Voice and GameSpice Server call ------------------------------------

## Whether somebody connecting as [param uid] from [param address] may be admitted.
##
## [b]The method GameSpice Server calls on whatever is registered as
## [code]gs_ban_source[/code][/b], and the only way a ban recorded here stops anybody:
## this addon has no session list and no socket, so a ban it enforces itself is a ban
## nobody is refused by.
##
## Either argument may be empty. GameSpice Server asks twice — once on the address before a
## client has said who it is, and again with both once it has — because a ban that is only
## checked after authentication admits the connection, runs the whole handshake and then
## drops it, and an address ban exists precisely to avoid doing that work.
##


## Whether a peer may use voice. The method [GSVoiceRouter] duck-types against.
##
# hot-script: rules runs per typed command or moderation action. Per-tick work here: WRITE IT IN RUST.
func _warn_mapping() -> void:
	GSLog.warn(
		CHANNEL,
		"no key_for_peer is set, so punishments are keyed on transport peer ids",
		{"why": "a peer id is reused within minutes and means nothing after a disconnect"}
	)


# --- Immunity --------------------------------------------------------------

## Whether the local viewer holds the permission or the immunity to punish: false until the host sets [member viewer_immunity] or [member viewer_permission_fn].
func viewer_may_moderate() -> bool:
	if viewer_permission_fn.is_valid():
		return bool(viewer_permission_fn.call())  # perf-lint: allow dynamic_call the host's hook, asked when a row menu opens
	return viewer_immunity > 0


## The active punishment protecting a subject, if their issuer outranks this actor.
##
# --- Reporting -------------------------------------------------------------

func count() -> int:
	return _records.size()


func active_count() -> int:
	var now := int(Time.get_unix_time_from_system())
	var total := 0
	for key in _records.keys():
		var punishment: GSPunishment = _records[key]
		if punishment.is_active(now) and punishment.applies_to(server_scope):
			total += 1
	return total


## Records whose subject or reason contains [param query].
func search(query: String) -> Array[GSPunishment]:
	var needle := query.strip_edges().to_lower()
	var out: Array[GSPunishment] = []

	if needle == "":
		return out

	for key in _records.keys():
		var punishment: GSPunishment = _records[key]
		if punishment.subject.to_lower().contains(needle) \
			or punishment.reason.to_lower().contains(needle) \
			or punishment.id.begins_with(needle):
			out.append(punishment)

	return out


## Bans in force here, which is what makes an unregistered ban source worth warning about.
func _active_bans() -> int:
	var now := int(Time.get_unix_time_from_system())
	var total := 0

	for key in _records.keys():
		var punishment: GSPunishment = _records[key]
		if punishment.kind == GSPunishment.Kind.BAN \
			and punishment.is_active(now) and punishment.applies_to(server_scope):
			total += 1

	return total


func describe() -> Dictionary:
	return {
		"records": _records.size(),
		"active": active_count(),
		"subjects": _by_subject.size(),
		"scope": server_scope if server_scope != "" else "(all)",
		"store": store.describe() if store != null else {},
		"peer_mapping": "host" if key_for_peer.is_valid() else "peer id (NOT for a server)",
		"mute_source": _registered,
		"ban_source": _registered_bans,
	}


func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()

	out.append("records   %d (%d in force)" % [_records.size(), active_count()])
	out.append("scope     %s" % (server_scope if server_scope != "" else "(all servers)"))
	out.append("store     %s%s" % [
		store.store_name() if store != null else "none",
		"" if store != null and store.is_writable() else " (read only)"
	])

	if not _registered_bans and _active_bans() > 0:
		# A ban here refuses nobody by itself: there is no session list in this addon and
		# no socket. Unregistered, the records are a note about a ban rather than a ban,
		# and the moderator who issued one has no way to tell the difference.
		out.append("WARNING   %d ban(s) in force and nothing is enforcing them:"
			% _active_bans())
		out.append("          register_ban_source is off, so gs-server never asks")

	if not key_for_peer.is_valid():
		# Surfaced where an operator looks, not only in a log line at boot. A mapping
		# nobody set is a moderation system enforcing nothing against the right people.
		out.append("WARNING   no key_for_peer: punishments are keyed on peer ids,")
		out.append("          which are reused and mean nothing after a disconnect")

	return out
