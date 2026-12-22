@tool
class_name GSPunishmentStoreLayered
extends GSPunishmentStore

## This server's own list with a shared one over it: a local store that is always there and a remote
## one that may not be.
##
## [b]Why not the remote store alone.[/b] A server that keeps its bans only on a website moderates
## nobody while the website is down. Here a write lands locally first and is then offered to the
## remote; a read merges the two, and a remote failure leaves what the remote last said in force.
##
## The two sides may spell a person differently (`uid:tmc:abc` here, `uid:backbone:abc` there), and
## a ban whose subject never matches fails silently, so [member to_remote] and [member to_local]
## translate at this one place.
##
## What the remote last said, and what it has not taken yet, are kept in [member cache_path], so a
## restart while the remote is down forgets neither its bans nor the writes owed to it.

## Kept on this machine. Its result decides whether a write succeeded.
var local: GSPunishmentStore = null

## The shared list. Best effort.
var remote: GSPunishmentStore = null

## Local subject -> remote subject; "" for one the remote cannot hold (an address, a guest), which
## stays local. Unset sends every subject as it is.
var to_remote: Callable = Callable()

## Remote subject -> local subject. Unset keeps it.
var to_local: Callable = Callable()

## Ids the remote issues itself. They are lifted where they were issued, never from here.
var remote_id_prefix: String = "site-"

## The file the remote's last list and the owed writes are kept in. Empty puts it beside a file
## [member local] (`x.json` -> `x.shared.json`), or at `user://moderation.shared.json` otherwise.
var cache_path: String = ""

## Whether the last read of the remote succeeded.
var remote_ok: bool = false
var remote_failures: int = 0

## id -> GSPunishment, the remote's list as it last arrived, in local spelling.
var _remote: Dictionary = {}

## id -> GSPunishment, writes the remote has not taken yet. Retried on the next good read.
var _pending: Dictionary = {}

var _restored: bool = false
## The cache file's contents as last read or written, so an unchanged list is not rewritten.
var _saved: String = ""


func _init(p_local: GSPunishmentStore = null, p_remote: GSPunishmentStore = null) -> void:
	local = p_local
	remote = p_remote


func store_name() -> String:
	return "layered"


func is_writable() -> bool:
	return local != null and local.is_writable()


## The merged list. Fails only when the local store does: a remote failure is logged and the
## remote's last list is used.
func load_all() -> GSResult:
	if local == null:
		return GSResult.fail(GSError.CODE_STATE, "A layered punishment store needs a local one.")

	_restore()
	await _load_remote()
	var mine: GSResult = await local.load_all()
	if not mine.ok:
		return mine

	var merged := _remote.duplicate()
	for entry in (mine.value as Array):
		var punishment := entry as GSPunishment
		var shared: GSPunishment = merged.get(punishment.id)
		# The remote's copy wins, since it may have been lifted there; except over a lift made
		# here that the remote has not heard about, which would undo a moderator's action.
		if shared == null or (punishment.revoked and not shared.revoked):
			merged[punishment.id] = punishment

	var out: Array[GSPunishment] = []
	for id: String in merged:
		out.append(merged[id])
	return GSResult.success(out)


func _load_remote() -> void:
	if remote == null:
		return
	var theirs: GSResult = await remote.load_all()
	remote_ok = theirs.ok
	if not theirs.ok:
		remote_failures += 1
		GSLog.warn(CHANNEL, "the shared punishment list is unavailable; keeping what it last said", {
			"why": theirs.error.message, "in_force": _remote.size()
		})
		return

	_remote.clear()
	for entry in (theirs.value as Array):
		var punishment := entry as GSPunishment
		if to_local.is_valid():
			punishment.subject = str(to_local.call(punishment.subject))
		_remote[punishment.id] = punishment

	for id: String in _pending.keys():
		# Removed here while an earlier offer was on the wire.
		if _pending.has(id):
			await _offer(_pending[id])
	_save()


func put(punishment: GSPunishment) -> GSResult:
	if punishment == null:
		return GSResult.fail(GSError.CODE_INVALID, "No punishment to store.")
	if _is_remote_only(punishment.id):
		return _refuse()
	if local == null:
		return GSResult.fail(GSError.CODE_STATE, "A layered punishment store needs a local one.")

	_restore()
	var stored: GSResult = await local.put(punishment)
	if stored.ok:
		await _offer(punishment)
		_save()
	return stored


## Offers one record to the remote. A refusal is logged, never returned: the record is in force here
## and the moderator's action succeeded.
func _offer(punishment: GSPunishment) -> void:
	if remote == null or not remote.is_writable():
		return
	var subject := punishment.subject
	if to_remote.is_valid():
		subject = str(to_remote.call(subject))
	if subject == "":
		_pending.erase(punishment.id)
		return

	var copy := GSPunishment.from_dictionary(punishment.to_dictionary())
	copy.subject = subject
	var sent: GSResult = await remote.put(copy)
	if sent.ok:
		_pending.erase(punishment.id)
		_remote[punishment.id] = punishment
		return

	remote_failures += 1
	_pending[punishment.id] = punishment
	GSLog.warn(CHANNEL, "a punishment was kept here but the shared list did not take it", {
		"id": punishment.id, "why": sent.error.message
	})


func remove(id: String) -> GSResult:
	if _is_remote_only(id):
		return _refuse()
	if local == null:
		return GSResult.fail(GSError.CODE_STATE, "A layered punishment store needs a local one.")

	_restore()
	var removed: GSResult = await local.remove(id)
	if not removed.ok:
		return removed
	_pending.erase(id)
	if _remote.has(id) and remote != null and remote.is_writable():
		var gone: GSResult = await remote.remove(id)
		if gone.ok:
			_remote.erase(id)
		else:
			remote_failures += 1
			GSLog.warn(CHANNEL, "the shared list still holds a record removed here", {
				"id": id, "why": gone.error.message
			})
	_save()
	return removed


func _cache_file() -> String:
	if cache_path != "":
		return cache_path
	if local is GSPunishmentStoreFile:
		return (local as GSPunishmentStoreFile).path.get_basename() + ".shared.json"
	return "user://moderation.shared.json"


## Reads the cache once, before anything can write over it.
func _restore() -> void:
	if _restored or remote == null:
		return
	_restored = true
	var file := _cache_file()
	if not FileAccess.file_exists(file):
		return
	var read := GSPaths.read_text(file)
	var parsed: Variant = JSON.parse_string(str(read.value)) if read.ok else null
	if not (parsed is Dictionary):
		GSLog.warn(CHANNEL, "the kept copy of the shared list is unreadable", {"path": file})
		return
	_read_records((parsed as Dictionary).get("remote"), _remote)
	_read_records((parsed as Dictionary).get("pending"), _pending)
	_saved = _cache_text()


func _read_records(entries: Variant, into: Dictionary) -> void:
	if not (entries is Array):
		return
	for entry in (entries as Array):
		if not (entry is Dictionary):
			continue
		var punishment := GSPunishment.from_dictionary(entry as Dictionary)
		if punishment.validate().ok:
			into[punishment.id] = punishment


func _cache_text() -> String:
	var lists := {"remote": [], "pending": []}
	for punishment: GSPunishment in _remote.values():
		(lists["remote"] as Array).append(punishment.to_dictionary())
	for punishment: GSPunishment in _pending.values():
		(lists["pending"] as Array).append(punishment.to_dictionary())
	return JSON.stringify(lists, "  ")


func _save() -> void:
	if not _restored:
		return
	var text := _cache_text()
	if text == _saved:
		return
	var written := GSPaths.write_text(_cache_file(), text)
	if not written.ok:
		GSLog.warn(CHANNEL, "the shared list could not be kept for the next start", {
			"why": written.error.message
		})
		return
	_saved = text
	GSWeb.sync_filesystem()


func _is_remote_only(id: String) -> bool:
	return remote_id_prefix != "" and id.begins_with(remote_id_prefix)


func _refuse() -> GSResult:
	return GSResult.fail(
		GSError.CODE_FORBIDDEN, "That was issued on the shared list, so it is changed there."
	)


func describe() -> Dictionary:
	return {
		"store": store_name(),
		"writable": is_writable(),
		"local": local.describe() if local != null else {},
		"remote": remote.describe() if remote != null else {},
		"remote_ok": remote_ok,
		"remote_records": _remote.size(),
		"pending": _pending.size(),
		"remote_failures": remote_failures,
	}
