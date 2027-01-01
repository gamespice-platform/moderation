@tool
class_name GSPunishment
extends GSSimPunishment

## One moderation action against one player, as a record rather than as a flag.
##
## [b]A ban, a gag, a voice mute and a warning are the same thing with a different
## kind.[/b] They all have a subject, a reason, somebody who issued them, a moment they
## were issued and a moment they expire, and a server needs the same four questions
## answered about each: is it in force, who did it, why, and when does it end. Modelling
## them separately is how a codebase ends up with bans that persist and mutes that do not,
## which is the single most common complaint on any community server: [i]he just
## reconnects.[/i]
##
## [codeblock]
## var mute := GSPunishment.create(
##     GSPunishment.Kind.VOICE_MUTE, "uid:1234", "mic spam", "admin:sarah", 3600
## )
## [/codeblock]

enum Kind {
	## Cannot connect at all.
	BAN = 0,
	## Removed from the server once. Has no duration; it is history, not a state.
	KICK = 1,
	## May not use voice.
	VOICE_MUTE = 2,
	## May not use text chat. Usually called a gag, and so it is here.
	GAG = 3,
	## On record, enforcing nothing. What a moderator issues before they issue anything
	## else, and what makes the next decision defensible.
	WARN = 4,
}

## Stable id, so a revoke names one record rather than "the most recent mute".
@export var id: String = ""

@export var kind: Kind = Kind.WARN

## Who this is against.
##
## [b]An opaque key, and deliberately not a peer id.[/b] A peer id is reused within
## minutes and means nothing after a disconnect, so a punishment keyed on one is a
## punishment against whoever connects next. What goes here is whatever a deployment
## uses as a durable identity: GameSpice User's pseudonymous id, an account uid, or a device
## id for a guest. [GSModerationManager.key_for_peer] is where that mapping lives.
@export var subject: String = ""

## Shown to the player. The one field they actually read, so it is required.
@export var reason: String = ""

## Who issued it, as a label rather than as an id: "console", "admin:sarah", "vote".
@export var issuer: String = ""

## Unix seconds.
@export var issued_at: int = 0

## Unix seconds, or 0 for indefinite.
##
## [b]Zero means for ever, and that is worth being explicit about[/b] because the
## alternative reading, "expired at the epoch", is exactly the bug that lets everybody
## walk back in.
@export var expires_at: int = 0

## Which servers this applies to. Empty applies everywhere.
##
## A community running a surf server and a deathmatch server does not always want a mute
## on one to be a mute on the other.
@export var scope: String = ""

## Immunity level of whoever issued it, so a junior cannot revoke a senior's action.
@export var issuer_immunity: int = 0

## Set when the punishment has been lifted early. Kept rather than deleted, because the
## history is the point.
@export var revoked: bool = false
@export var revoked_by: String = ""
@export var revoked_at: int = 0
@export var revoke_reason: String = ""

## Free-form, for a link to a demo, a chat log excerpt, or a ticket number.
@export var evidence: Dictionary = {}


static func create(
	p_kind: Kind,
	p_subject: String,
	p_reason: String,
	p_issuer: String = "console",
	duration_sec: int = 0,
	p_scope: String = ""
) -> GSPunishment:
	var punishment := GSPunishment.new()
	punishment.kind = p_kind
	punishment.subject = p_subject
	punishment.reason = p_reason
	punishment.issuer = p_issuer
	punishment.issued_at = int(Time.get_unix_time_from_system())
	punishment.expires_at = (
		punishment.issued_at + duration_sec if duration_sec > 0 else 0
	)
	punishment.scope = p_scope
	punishment.id = GSHash.random_hex(8)
	return punishment


## Whether this is in force at [param now].
##
## Whether this record applies on a server running [param server_scope].
##
## What a player is told. Never names the issuer.
##
## The machine-readable token a record is stored under.
##
## [b]Separate from [method kind_name], and that separation is a bug this suite
## found.[/b] `to_dictionary` wrote `kind_name(VOICE_MUTE)`, which is the string a player
## reads: "voice muted", with a space. `kind_from_name` had no case for it, so it fell
## through to the default and every stored voice mute loaded back as a `WARN` — and a
## warning enforces nothing, so the mute silently stopped existing the moment the file
## was read again. Which is to say: the one thing the addon is for, persisting a mute
## across a reconnect, was the thing that did not work, and nothing errored.
##
static func from_dictionary(data: Dictionary) -> GSPunishment:
	return GSSimPunishment.decode(data) as GSPunishment


func describe() -> Dictionary:
	return to_dictionary()


func _to_string() -> String:
	return "GSPunishment(%s %s %s)" % [kind_name(kind), subject, id]
